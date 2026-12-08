/// A photo that has been published to the platform photo library.
class SavedPhoto {
  const SavedPhoto({required this.uri, required this.displayPath});

  /// Opaque platform locator (Android content URI, iOS Photos identifier,
  /// desktop file URI).
  final String uri;

  /// Human-readable location shown in the download list.
  final String displayPath;
}

/// A user-facing gallery failure raised by a [GallerySaver] implementation.
class GallerySaveException implements Exception {
  const GallerySaveException(this.message, {this.permissionDenied = false});

  final String message;

  /// True when the platform refused access and the user must grant it in the
  /// system settings.
  final bool permissionDenied;

  @override
  String toString() => message;
}

/// Publishes downloaded files to the current platform's photo library:
/// MediaStore on Android, Photos on iOS, and `~/Pictures` on macOS.
abstract class GallerySaver {
  Future<SavedPhoto> saveImage({
    required String sourcePath,
    required String fileName,
    String album = 'Relay',
  });
}

/// Used by platforms without a writable system photo library.
class UnsupportedGallerySaver implements GallerySaver {
  const UnsupportedGallerySaver();

  @override
  Future<SavedPhoto> saveImage({
    required String sourcePath,
    required String fileName,
    String album = 'Relay',
  }) {
    throw UnsupportedError('当前平台暂不支持保存照片');
  }
}
