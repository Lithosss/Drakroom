import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'thumb_cache_base.dart';

/// Grid thumbnails are ~67–109 KB each and the viewer's large JPEG pass is
/// larger, but 200 MB still holds hundreds of photos, more than a phone
/// scrolls through in a session. Pruning keeps the directory from growing
/// with a full memory card.
const int _maxBytes = 200 * 1024 * 1024;
const int _pruneTargetBytes = 160 * 1024 * 1024;
const int _pruneEveryWrites = 300;

ThumbCache createThumbCache() => FileThumbCache();

class FileThumbCache implements ThumbCache {
  /// [directory] is for tests; the app uses the application-support directory.
  FileThumbCache({Directory? directory}) : _fixedDirectory = directory;

  final Directory? _fixedDirectory;
  Future<Directory?>? _opening;
  int _writes = 0;
  int _writeSeq = 0;
  bool _prunedOnce = false;

  @override
  Future<Uint8List?> read(String key) async {
    final directory = await _open();
    if (directory == null) return null;
    try {
      final file = File('${directory.path}/${_fileName(key)}');
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    final directory = await _open();
    if (directory == null) return;
    final file = File('${directory.path}/${_fileName(key)}');
    // Unique temp filename per write prevents concurrent writers for the same
    // key (e.g. the grid and the poster) from clobbering each other's
    // .tmp file and renaming truncated bytes into the cache.
    final temp = File('${file.path}.${++_writeSeq}.tmp');
    try {
      await temp.writeAsBytes(bytes);
      await temp.rename(file.path);
      _writes++;
      if (!_prunedOnce) {
        _prunedOnce = true;
        unawaited(_prune(directory));
      } else if (_writes % _pruneEveryWrites == 0) {
        unawaited(_prune(directory));
      }
    } catch (_) {
      unawaited(_deleteQuietly(temp));
      // A cache write must never break the image that is already decoding.
    }
  }

  /// Opens the cache directory once. Returns null when the platform has no
  /// application-support directory (tests, unsupported platforms), which turns
  /// the cache into a no-op instead of throwing.
  Future<Directory?> _open() => _opening ??= _openDirectory();

  Future<Directory?> _openDirectory() async {
    try {
      final fixed = _fixedDirectory;
      if (fixed != null) {
        if (!await fixed.exists()) await fixed.create(recursive: true);
        return fixed;
      }
      // The cache directory is not backed up and the OS may purge it, which is
      // exactly the contract for derived image data.
      final support = await getApplicationCacheDirectory();
      final directory = Directory('${support.path}/thumbnails');
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      return directory;
    } catch (_) {
      return null;
    }
  }

  Future<void> _prune(Directory directory) async {
    try {
      final entries = <({File file, DateTime modified, int size})>[];
      var total = 0;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        if (entity.path.endsWith('.tmp')) {
          // Recent files may still be getting written by another image load.
          if (DateTime.now().difference(stat.modified) >
              const Duration(hours: 1)) {
            unawaited(_deleteQuietly(entity));
          }
          continue;
        }
        total += stat.size;
        entries.add((file: entity, modified: stat.modified, size: stat.size));
      }
      if (total <= _maxBytes) return;
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (total <= _pruneTargetBytes) break;
        if (await _deleteQuietly(entry.file)) total -= entry.size;
      }
    } catch (_) {
      // Pruning is opportunistic.
    }
  }

  static Future<bool> _deleteQuietly(File file) async {
    try {
      await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Reads never touch the mtime, so pruning is oldest-written-first rather
  /// than true LRU; that is enough to bound the directory.
  static String _fileName(String key) {
    var fnv = 0x811c9dc5;
    var djb = 5381;
    for (final unit in key.codeUnits) {
      fnv = ((fnv ^ unit) * 0x01000193) & 0xFFFFFFFF;
      djb = ((djb * 33) ^ unit) & 0xFFFFFFFF;
    }
    return '${fnv.toRadixString(16).padLeft(8, '0')}'
        '${djb.toRadixString(16).padLeft(8, '0')}.jpg';
  }
}
