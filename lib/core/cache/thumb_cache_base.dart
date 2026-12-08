import 'dart:typed_data';

/// On-disk cache for camera thumbnails.
///
/// The album grid re-reads its thumbnails from the camera over Wi-Fi whenever
/// Flutter's in-memory image cache evicts them, which is every few screens.
/// Caching the JPEG bytes by photo id makes a second visit (and scrolling back)
/// instant and keeps the camera's HTTP service free for album browsing.
abstract class ThumbCache {
  Future<Uint8List?> read(String key);

  Future<void> write(String key, Uint8List bytes);
}

/// Fallback used where no filesystem is available (web, tests without
/// platform plugins). Everything is a cache miss.
class NoopThumbCache implements ThumbCache {
  const NoopThumbCache();

  @override
  Future<Uint8List?> read(String key) async => null;

  @override
  Future<void> write(String key, Uint8List bytes) async {}
}
