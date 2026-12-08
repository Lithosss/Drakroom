import 'package:flutter/foundation.dart';

import '../cache/thumb_cache.dart';
import '../images/thumb_bytes.dart';
import 'exif.dart';

/// Loads the bytes behind one preview: disk cache first, camera second.
typedef PhotoBytesLoader =
    Future<Uint8List?> Function(String cacheKey, String url);

/// Remembers the EXIF of each camera preview the poster shows.
///
/// The bytes are the same `JPEG_SM` preview the grid and poster already use, so
/// a photo that is on screen costs no extra request: [loadThumbBytes] shares
/// the in-flight download with the image pipeline. Photos whose cache is warm
/// are read straight from disk.
class PhotoMetaService extends ChangeNotifier {
  PhotoMetaService({ThumbCache? cache, PhotoBytesLoader? loader})
    : _cache = cache ?? thumbCache,
      _loader = loader ?? _loadFromCamera;

  static Future<Uint8List?> _loadFromCamera(String cacheKey, String url) {
    return loadThumbBytes(cacheKey: cacheKey, url: url);
  }

  final ThumbCache _cache;
  final PhotoBytesLoader _loader;

  /// A known key maps to its EXIF, or to null when the preview has none.
  final Map<String, PhotoExif?> _resolved = <String, PhotoExif?>{};
  final Map<String, Future<PhotoExif?>> _inFlight =
      <String, Future<PhotoExif?>>{};
  bool _disposed = false;

  bool isKnown(String key) => _resolved.containsKey(key);

  PhotoExif? exifFor(String key) => _resolved[key];

  /// Whether [key] has been read (with or without metadata).
  bool isResolved(String key) => _resolved.containsKey(key);

  /// Seeds pre-computed EXIF metadata (used by UI showcase / demo photos).
  void seedExif(String key, PhotoExif exif) {
    _resolved[key] = exif;
  }

  /// Resolves [key] once. Failures are cached as "no metadata" so a photo
  /// without EXIF is not re-downloaded on every rebuild.
  Future<PhotoExif?> ensure({required String key, required String url}) {
    if (_resolved.containsKey(key)) {
      return Future<PhotoExif?>.value(_resolved[key]);
    }
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final future = _resolve(key, url);
    _inFlight[key] = future;
    return future;
  }

  Future<PhotoExif?> _resolve(String key, String url) async {
    PhotoExif? exif;
    try {
      Uint8List? bytes;
      try {
        final cached = await _cache.read(key);
        if (cached != null && cached.isNotEmpty) bytes = cached;
      } catch (_) {
        // A cache miss because the platform has no cache directory is normal.
      }
      if (bytes == null) {
        try {
          // Only the image pipeline writes the cache: EXIF can still be
          // readable in a response whose image data is incomplete.
          bytes = await _loader(key, url);
        } catch (_) {
          // Offline or the camera dropped the request; fall back to the count.
        }
      }
      if (bytes != null) exif = readPhotoExif(bytes);
    } catch (_) {
      exif = null;
    }
    _inFlight.remove(key);
    _resolved[key] = exif;
    if (!_disposed) notifyListeners();
    return exif;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
