import 'package:flutter/painting.dart';

import '../../state/album_photo.dart';
import 'ptp_object_image.dart';
import 'raw_format.dart';
import 'thumb_image.dart';

/// The camera original, or the embedded preview when the original cannot be
/// decoded (RAW over PTP, or a photo without any original resource).
///
/// DLNA cameras expose the original as an HTTP URL. PTP/IP cameras expose the
/// original as a handle; JPEG can be fetched, but RAW cannot be decoded by
/// Flutter, so RAW previews fall back to the camera's embedded JPEG thumbnail.
ImageProvider<Object>? photoOriginalImage(AlbumPhoto photo) {
  final preview = photo.preview;
  final original = photo.original;
  if (original == null) {
    return preview == null
        ? null
        : thumbImageFor(
            id: photo.id,
            profile: preview.profile,
            url: preview.url,
          );
  }
  if (isRawFilename(photo.filename) ||
      (original.url.startsWith('ptp://') &&
          (original.size ?? 0) > 24 * 1024 * 1024)) {
    return preview == null
        ? null
        : thumbImageFor(
            id: photo.id,
            profile: preview.profile,
            url: preview.url,
          );
  }
  if (original.url.startsWith('asset://')) {
    return AssetImage(original.url.substring('asset://'.length));
  }
  if (original.url.startsWith('ptp://')) {
    return PtpObjectImage(url: original.url, cacheKey: '${photo.id}|ORG');
  }
  return NetworkImage(original.url);
}

/// A viewing-quality image, and whether it is already the best the camera has.
class ViewerImage {
  const ViewerImage({required this.provider, required this.isOriginal});

  final ImageProvider<Object> provider;

  /// True when no larger viewing resource exists, so zooming should not ask
  /// the camera for another copy of the same photo.
  final bool isOriginal;
}

/// The viewer's first pass: the camera's large JPEG when it exposes one.
///
/// Sony cameras list a converted `JPEG_LRG` next to the original. It is much
/// smaller than `ORG` and already sharp on a phone, so the viewer can show it
/// immediately and leave the original for the gesture that actually needs it.
/// The bytes go through the same on-disk thumbnail cache under a distinct
/// profile, so opening the same photo again does not touch the camera.
ViewerImage? photoViewerImage(AlbumPhoto photo) {
  for (final profile in const ['JPEG_LRG', 'JPEG_MED']) {
    final res = photo.object.resFor(profile);
    // PTP's only resources are the original and its embedded thumbnail.
    if (res == null || res.url.startsWith('ptp://')) continue;
    return ViewerImage(
      provider: ThumbImage(url: res.url, cacheKey: '${photo.id}|$profile'),
      isOriginal: false,
    );
  }
  final original = photoOriginalImage(photo);
  return original == null
      ? null
      : ViewerImage(provider: original, isOriginal: true);
}
