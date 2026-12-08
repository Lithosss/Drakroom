import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../dlna/models.dart';
import '../ptp/ptp_ip.dart';
import '../ptp/ptp_registry.dart';
import 'gallery_saver.dart';
import 'photo_downloader_base.dart';

/// Downloads a JPEG or NEF from the connected Nikon PTP/IP session.
///
/// PTP sockets cannot be shared with the isolate-based HTTP downloader, so this
/// implementation stays on the main isolate and lets the session serialize its
/// own transactions. JPEG goes to the system photo library; NEF/NRW stays in
/// the app's `Nikon` document folder because photo libraries do not index RAW.
///
/// A transfer keeps a `.part` file under the cache directory:
///
/// * pausing, cancelling, or losing the camera link leaves the finished prefix
///   behind, and the next attempt resumes from it with a partial read;
/// * a transport failure asks the session to rebuild its socket once and then
///   continues from the same prefix. A NEF over the camera's Wi-Fi has minutes
///   of transfer to lose otherwise.
class PtpPhotoDownloader implements PhotoDownloader {
  PtpPhotoDownloader({
    GallerySaver? gallerySaver,
    Future<Directory> Function()? temporaryDirectoryProvider,
    Future<Directory> Function()? documentsDirectoryProvider,
  }) : _gallerySaver = gallerySaver ?? createGallerySaver(),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _documentsDirectoryProvider =
           documentsDirectoryProvider ?? getApplicationDocumentsDirectory;

  final GallerySaver _gallerySaver;
  final Future<Directory> Function() _temporaryDirectoryProvider;
  final Future<Directory> Function() _documentsDirectoryProvider;

  /// Resume files older than this are removed when a new download starts.
  static const Duration _resumeMaxAge = Duration(days: 3);

  @override
  Future<DownloadResult> download(
    DlnaRes res, {
    required String fileName,
    required String profile,
    DownloadTicket? ticket,
    void Function(int received, int? total)? onProgress,
    DownloadCancellation? cancellation,
  }) async {
    if (cancellation?.isCanceled ?? false) {
      throw const DownloadCanceledException();
    }
    final source = PtpRegistry.active;
    if (source == null) {
      throw const PhotoDownloadException('尼康相机未连接，请重新连接后重试。');
    }
    if (res.url.startsWith('ptp://thumb/')) {
      // The album resolves imports to `ptp://object/...`; a thumbnail reaching
      // here means a caller bypassed that mapping, and treating it as an object
      // would save a truncated file.
      throw const PhotoDownloadException('尼康缩略图不能作为照片导入，请选择原图。');
    }
    final handle = PtpRegistry.handleFromUrl(res.url);
    final safeName = sanitizePhotoFileName(fileName);
    final temporaryDirectory = await _temporaryDirectoryProvider();
    final resumeDirectory = await _resumeDirectory(temporaryDirectory);
    final part = File(
      '${resumeDirectory.path}${Platform.pathSeparator}'
      '${_resumePrefix(handle, safeName, res.size)}.part',
    );

    var startOffset = await _usableOffset(part, res.size);
    // A complete prefix whose publish failed (gallery error, app killed) is
    // published directly instead of re-downloading the whole object.
    final readyToPublish =
        res.size != null && startOffset > 0 && startOffset == res.size;
    final control = source is PtpSessionControl
        ? source as PtpSessionControl
        : null;

    try {
      if (!readyToPublish) {
        var attempt = 0;
        while (true) {
          attempt++;
          try {
            await source.downloadObject(
              handle,
              part.path,
              size: res.size,
              startOffset: startOffset,
              onProgress: onProgress,
              isCanceled: () => cancellation?.isCanceled ?? false,
            );
            break;
          } on PtpIpCanceledException {
            // Paused or cancelled: the prefix stays for a later resume.
            rethrow;
          } on PtpIpException catch (error) {
            // Only a lost transport is worth a reconnect. A rejected operation
            // or an invalid handle needs the caller to see the real error.
            final canRecover =
                error is PtpIpConnectionException &&
                control != null &&
                attempt < 2 &&
                !(cancellation?.isCanceled ?? false);
            if (!canRecover || !await control.recover()) rethrow;
            startOffset = await _usableOffset(part, res.size);
          }
        }
      }

      if (cancellation?.isCanceled ?? false) {
        throw const DownloadCanceledException();
      }
      final bytes = await part.length();
      final result = await _publish(
        part,
        safeName: safeName,
        profile: profile,
        bytes: bytes,
      );
      if (await part.exists()) await part.delete();
      return result;
    } on PtpIpCanceledException {
      throw const DownloadCanceledException();
    } on PtpIpException catch (error) {
      throw PhotoDownloadException(error.message);
    } on GallerySaveException catch (error) {
      throw PhotoDownloadException(error.message);
    }
  }

  /// Returns how many bytes of [part] can be trusted as this object's prefix.
  ///
  /// A leftover longer than the object cannot belong to it and is discarded. A
  /// leftover of exactly the object's size is a complete transfer whose publish
  /// step failed, so it is kept: the caller publishes it without asking the
  /// camera again.
  Future<int> _usableOffset(File part, int? total) async {
    if (!await part.exists()) return 0;
    final length = await part.length();
    if (length <= 0 || (total != null && length > total)) {
      try {
        await part.delete();
      } catch (_) {
        // The next transfer truncates it anyway.
      }
      return 0;
    }
    return length;
  }

  Future<Directory> _resumeDirectory(Directory temporary) async {
    final directory = Directory(
      '${temporary.path}${Platform.pathSeparator}ptp_resume',
    );
    await directory.create(recursive: true);
    try {
      final cutoff = DateTime.now().subtract(_resumeMaxAge);
      await for (final entity in directory.list()) {
        if (entity is! File) continue;
        try {
          if ((await entity.stat()).modified.isBefore(cutoff)) {
            await entity.delete();
          }
        } catch (_) {
          // A file that disappears concurrently needs no cleanup.
        }
      }
    } catch (_) {
      // Pruning is best effort; a read-only cache cannot block a download.
    }
    return directory;
  }

  /// Stable per-object key: handle and size identify one camera object, the
  /// file name keeps the cache readable and makes collisions obvious.
  static String _resumePrefix(int handle, String safeName, int? total) {
    final sanitized = safeName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return 'p$handle-${total ?? 0}-$sanitized';
  }

  Future<DownloadResult> _publish(
    File file, {
    required String safeName,
    required String profile,
    required int bytes,
  }) async {
    if (!_isGalleryImage(safeName)) {
      return _publishFile(
        file,
        safeName: safeName,
        profile: profile,
        bytes: bytes,
      );
    }
    final saved = await _gallerySaver.saveImage(
      sourcePath: file.path,
      fileName: safeName,
      album: 'Relay',
    );
    return DownloadResult(
      path: saved.uri,
      displayPath: saved.displayPath,
      bytes: bytes,
      fileName: safeName,
      profile: profile,
    );
  }

  Future<DownloadResult> _publishFile(
    File temporary, {
    required String safeName,
    required String profile,
    required int bytes,
  }) async {
    final documents = await _documentsDirectoryProvider();
    final directory = Directory(
      '${documents.path}${Platform.pathSeparator}Nikon',
    );
    await directory.create(recursive: true);
    final target = await _uniqueFile(directory, safeName);
    try {
      await temporary.rename(target.path);
    } on FileSystemException {
      await temporary.copy(target.path);
    }
    return DownloadResult(
      path: target.uri.toString(),
      displayPath: '应用文件/Nikon/${target.uri.pathSegments.last}',
      bytes: bytes,
      fileName: safeName,
      profile: profile,
    );
  }

  Future<File> _uniqueFile(Directory directory, String fileName) async {
    var candidate = File('${directory.path}${Platform.pathSeparator}$fileName');
    if (!await candidate.exists()) return candidate;
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final extension = dot > 0 ? fileName.substring(dot) : '';
    for (var index = 1; index < 1000; index++) {
      candidate = File(
        '${directory.path}${Platform.pathSeparator}$stem-$index$extension',
      );
      if (!await candidate.exists()) return candidate;
    }
    return candidate;
  }

  /// Photo libraries index JPEG/HEIF; RAW and TIFF stay in the app folder so
  /// the user can still export or hand them to a desktop editor.
  static bool _isGalleryImage(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.jpg') || lower.endsWith('.jpeg');
  }

  @override
  Future<void> dispose() async {}
}
