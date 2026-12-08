import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../dlna/models.dart';
import 'background_photo_downloader.dart';
import 'composite_photo_downloader.dart';
import 'ptp_photo_downloader.dart';
import 'gallery_saver.dart';
import 'photo_downloader_base.dart';

PhotoDownloader createPhotoDownloader() {
  final PhotoDownloader http;
  if (Platform.isIOS) {
    // iOS HTTP transfers continue in the background through URLSession; the
    // isolate downloader stays as a fallback for binaries without the native
    // channel (for example during a hot reload of an older build).
    http = IosBackgroundPhotoDownloader(fallback: IoPhotoDownloader());
  } else {
    http = IoPhotoDownloader();
  }
  // PTP sockets belong to the main isolate, so Nikon transfers are routed
  // around the HTTP worker by URL scheme.
  return CompositePhotoDownloader(http: http, ptp: PtpPhotoDownloader());
}

/// Downloads each photo in its own isolate (worker thread) into a private
/// staging file, then publishes it to the platform photo library. The download
/// queue decides how many of these workers run at the same time.
class IoPhotoDownloader implements PhotoDownloader {
  IoPhotoDownloader({
    Future<Directory> Function()? temporaryDirectoryProvider,
    GallerySaver? gallerySaver,
  }) : _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? getTemporaryDirectory,
       _gallerySaver = gallerySaver ?? createGallerySaver();

  final Future<Directory> Function() _temporaryDirectoryProvider;
  final GallerySaver _gallerySaver;

  static const String _albumName = 'Relay';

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
    final uri = Uri.tryParse(res.url);
    if (uri == null || !uri.hasScheme) {
      throw const FormatException('照片地址无效');
    }

    final safeName = sanitizePhotoFileName(fileName);
    final stagingDirectory = await _createStagingDirectory();
    final target = File(
      '${stagingDirectory.path}${Platform.pathSeparator}$safeName',
    );

    final progressPort = ReceivePort();
    final progressSendPort = progressPort.sendPort;
    final subscription = progressPort.listen((message) {
      if (message is! Map) return;
      if (message['type'] != 'progress') return;
      final received = message['received'];
      final total = message['total'];
      if (received is int) {
        onProgress?.call(received, total is int ? total : null);
      }
    });

    final donePort = ReceivePort();
    final done = Completer<Map<String, Object?>>();
    final doneSubscription = donePort.listen((message) {
      if (message is Map && !done.isCompleted) {
        done.complete(message.cast<String, Object?>());
      }
    });
    Isolate? isolate;

    final targetPath = target.path;
    final url = uri.toString();
    try {
      isolate = await Isolate.spawn(_downloadEntry, <String, Object?>{
        'url': url,
        'path': targetPath,
        'progressPort': progressSendPort,
        'donePort': donePort.sendPort,
      });

      final cancel = cancellation;
      if (cancel != null) {
        unawaited(
          cancel.whenCanceled.then((_) {
            if (!done.isCompleted) {
              done.complete(const <String, Object?>{'canceled': true});
            }
            isolate?.kill(priority: Isolate.immediate);
          }),
        );
      }

      final result = await done.future.timeout(const Duration(minutes: 5));
      if (result['canceled'] == true) {
        throw const DownloadCanceledException();
      }
      if (result['ok'] != true) {
        final message = result['message'];
        throw PhotoDownloadException(message is String ? message : '下载失败，请重试。');
      }
      if (cancellation?.isCanceled ?? false) {
        throw const DownloadCanceledException();
      }

      final saved = await _gallerySaver.saveImage(
        sourcePath: target.path,
        fileName: safeName,
        album: _albumName,
      );
      final bytes = result['bytes'];
      return DownloadResult(
        path: saved.uri,
        displayPath: saved.displayPath,
        bytes: bytes is int ? bytes : 0,
        fileName: safeName,
        profile: profile,
      );
    } on PhotoDownloadException {
      rethrow;
    } on DownloadCanceledException {
      rethrow;
    } on GallerySaveException catch (error) {
      throw PhotoDownloadException(error.message);
    } on TimeoutException {
      throw const PhotoDownloadException('下载超时，请保持相机 Wi-Fi 连接后重试。');
    } on RemoteError catch (error) {
      throw PhotoDownloadException('下载失败：$error');
    } catch (_) {
      throw const PhotoDownloadException('下载失败，请重试。');
    } finally {
      isolate?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      progressPort.close();
      await doneSubscription.cancel();
      donePort.close();
      await _deleteStagingDirectory(stagingDirectory);
    }
  }

  /// Each download gets its own folder under the app cache so parallel
  /// transfers of the same camera filename never share a file.
  Future<Directory> _createStagingDirectory() async {
    final temporary = await _temporaryDirectoryProvider();
    final root = Directory(
      '${temporary.path}${Platform.pathSeparator}iem_photos',
    );
    await root.create(recursive: true);
    return root.createTemp('download_');
  }

  Future<void> _deleteStagingDirectory(Directory directory) async {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {
      // Best effort cleanup; the task already carries the failure.
    }
  }

  @override
  Future<void> dispose() async {}
}

/// Starts a worker without capturing the caller's context (which may hold a
/// UI callback or other unsendable objects). The isolate handle stays on the
/// main side so pause/cancel can kill an in-flight transfer immediately.
Future<void> _downloadEntry(Map<String, Object?> payload) async {
  final donePort = payload['donePort']! as SendPort;
  final result = await _downloadInWorker(payload);
  Isolate.exit(donePort, result);
}

/// Runs in a fresh isolate. Messages are maps so nothing unsendable crosses
/// the isolate boundary.
Future<Map<String, Object?>> _downloadInWorker(
  Map<String, Object?> payload,
) async {
  final progress = payload['progressPort']! as SendPort;
  final uri = Uri.parse(payload['url']! as String);
  final file = File(payload['path']! as String);
  final client = http.Client();
  RandomAccessFile? handle;

  Future<void> cleanup() async {
    try {
      await handle?.close();
    } catch (_) {}
    handle = null;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  try {
    final request = http.Request('GET', uri);
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      return {'ok': false, 'message': '下载失败（HTTP ${response.statusCode}）'};
    }

    final total = response.contentLength;
    var received = 0;
    var lastSent = DateTime.fromMillisecondsSinceEpoch(0);
    handle = await file.open(mode: FileMode.writeOnly);

    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      await handle!.writeFrom(chunk);
      received += chunk.length;
      final now = DateTime.now();
      if (now.difference(lastSent) >= const Duration(milliseconds: 80)) {
        lastSent = now;
        progress.send({
          'type': 'progress',
          'received': received,
          'total': total,
        });
      }
    }

    await handle!.flush();
    await handle!.close();
    handle = null;
    progress.send({'type': 'progress', 'received': received, 'total': total});
    return {'ok': true, 'bytes': received};
  } on TimeoutException {
    await cleanup();
    return {'ok': false, 'message': '下载超时，请保持相机 Wi-Fi 连接后重试。'};
  } on SocketException {
    await cleanup();
    return {'ok': false, 'message': '下载中断，请确认相机 Wi-Fi 仍然连接。'};
  } on http.ClientException {
    await cleanup();
    return {'ok': false, 'message': '下载中断，请确认相机 Wi-Fi 仍然连接。'};
  } on FileSystemException {
    await cleanup();
    return {'ok': false, 'message': '无法写入照片临时文件，请检查本机存储空间。'};
  } on FormatException {
    await cleanup();
    return {'ok': false, 'message': '照片地址无效，无法下载。'};
  } catch (_) {
    await cleanup();
    return {'ok': false, 'message': '下载失败，请重试。'};
  } finally {
    client.close();
  }
}
