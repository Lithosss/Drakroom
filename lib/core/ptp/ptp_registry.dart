import 'dart:typed_data';

/// The subset of a PTP/IP session that the image and download layers need.
///
/// Keeping this separate from [PtpIpClient] avoids importing the socket stack
/// from image widgets and lets tests provide a tiny fake source.
abstract interface class PtpMediaSource {
  Future<Uint8List> fetchThumbnail(int handle);

  Future<Uint8List> fetchObjectBytes(int handle, {int? maxBytes});

  /// Writes one object to [filePath].
  ///
  /// [startOffset] resumes a `.part` file: the camera is asked only for the
  /// bytes after that offset. When [startOffset] is non-zero the file must
  /// already hold at least that many bytes.
  Future<void> downloadObject(
    int handle,
    String filePath, {
    int? size,
    int startOffset = 0,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCanceled,
  });
}

/// A media source whose transport can be rebuilt after a stall.
///
/// A camera that stops answering leaves unread packets on the socket, so the
/// only way to continue a large pull is a fresh connection. The download layer
/// asks for one and resumes from its `.part` file.
abstract interface class PtpSessionControl {
  Future<bool> recover();
}

/// Process-wide handle to the currently connected PTP/IP camera.
///
/// This app supports one live camera session at a time, which mirrors the
/// controller's single [CameraClient]. A second activation replaces the first;
/// closing the first source cannot clear the second.
class PtpRegistry {
  static PtpMediaSource? _active;

  static PtpMediaSource? get active => _active;

  static void activate(PtpMediaSource source) {
    _active = source;
  }

  static void deactivate(PtpMediaSource source) {
    if (identical(_active, source)) _active = null;
  }

  static int handleFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'ptp' || uri.pathSegments.isEmpty) {
      throw FormatException('无效的尼康图片地址：$url');
    }
    final handle = int.tryParse(uri.pathSegments.last);
    if (handle == null || handle <= 0) {
      throw FormatException('无效的尼康对象句柄：$url');
    }
    return handle;
  }

  static Future<Uint8List> fetchThumbUrl(String url) {
    final source = _active;
    if (source == null) {
      throw StateError('尼康相机未连接，无法读取缩略图');
    }
    return source.fetchThumbnail(handleFromUrl(url));
  }

  static Future<Uint8List> fetchObjectUrl(String url, {int? maxBytes}) {
    final source = _active;
    if (source == null) {
      throw StateError('尼康相机未连接，无法读取原图');
    }
    return source.fetchObjectBytes(handleFromUrl(url), maxBytes: maxBytes);
  }
}
