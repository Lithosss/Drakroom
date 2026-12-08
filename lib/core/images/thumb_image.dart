import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../cache/thumb_cache.dart';
import 'thumb_bytes.dart';

export 'thumb_bytes.dart';

/// An [ImageProvider] that reads a camera JPEG through the on-disk
/// [thumbCache] first and only then from the camera.
///
/// The grid and poster use it for `JPEG_SM`; the viewer also uses it for the
/// larger `JPEG_LRG` first pass. The cache key is the photo's DLNA object id
/// plus the resource profile, so a Sony URL whose token changes between
/// sessions still hits the same file.
class ThumbImage extends ImageProvider<ThumbImage> {
  const ThumbImage({
    required this.url,
    required this.cacheKey,
    this.scale = 1.0,
  });

  final String url;
  final String cacheKey;
  final double scale;

  @override
  Future<ThumbImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<ThumbImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(ThumbImage key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(
      _loadAsync(key, decode),
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<ThumbImage>('Image key', key),
      ],
    )..debugLabel = key.url;
  }

  Future<ImageInfo> _loadAsync(
    ThumbImage key,
    ImageDecoderCallback decode,
  ) async {
    try {
      if (key.url.startsWith('asset://')) {
        final data = await rootBundle.load(key.url.substring('asset://'.length));
        return await _decodeFrame(data.buffer.asUint8List(), key.scale, decode);
      }
      final cached = await thumbCache.read(key.cacheKey);
      if (cached != null && cached.isNotEmpty) {
        try {
          return await _decodeFrame(cached, key.scale, decode);
        } catch (_) {
          // Corrupted on-disk cache entry: fall through to re-download and
          // overwrite it with verified bytes.
        }
      }
      final downloaded = await loadThumbBytes(
        cacheKey: key.cacheKey,
        url: key.url,
      );
      if (downloaded.isEmpty) {
        throw StateError('缩略图为空：${key.url}');
      }
      // A codec can open a JPEG header even when its pixels are unreadable.
      // Persist the bytes only after the first frame has actually decoded.
      final frame = await _decodeFrame(downloaded, key.scale, decode);
      unawaited(thumbCache.write(key.cacheKey, downloaded));
      return frame;
    } catch (_) {
      // Give the image cache a chance to drop the failed key before the error
      // reaches the errorBuilder.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  static Future<ImageInfo> _decodeFrame(
    Uint8List bytes,
    double scale,
    ImageDecoderCallback decode,
  ) async {
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    try {
      return ImageInfo(image: (await codec.getNextFrame()).image, scale: scale);
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is ThumbImage &&
        other.url == url &&
        other.cacheKey == cacheKey &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(url, cacheKey, scale);

  @override
  String toString() => '${objectRuntimeType(this, 'ThumbImage')}("$url")';
}

/// Maximum decode width for the album grid and the home strip.
///
/// A 172dp tile at 3x needs ~516px and the camera's `JPEG_SM` resource is
/// 640px wide, so 560 keeps the tile sharp while cutting the decoded bitmap
/// (and the image cache) roughly in half compared with decoding at 640.
const int kThumbDecodeWidth = 560;

/// Decode width for the full-bleed poster. A 560px thumbnail stretched over a
/// 412x915 frame is a 2.4x upscale, which reads as mush; the poster asks for a
/// larger decode of the *same* cached bytes, so nothing extra is downloaded.
const int kPosterDecodeWidth = 1280;

/// The poster's copy of the thumbnail pipeline: same URL, same on-disk cache
/// entry, larger decode.
ImageProvider<Object> posterImageFor({
  required String id,
  required String profile,
  required String url,
}) {
  return ResizeImage(
    ThumbImage(url: url, cacheKey: '$id|$profile'),
    width: kPosterDecodeWidth,
    policy: ResizeImagePolicy.fit,
  );
}

/// Builds the provider for one camera thumbnail.
///
/// The key is `objectId|profile`, so preview sizes reuse the same disk entry.
ImageProvider<Object> thumbImageFor({
  required String id,
  required String profile,
  required String url,
  int decodeWidth = kThumbDecodeWidth,
}) {
  return ResizeImage(
    ThumbImage(url: url, cacheKey: '$id|$profile'),
    width: decodeWidth,
    policy: ResizeImagePolicy.fit,
  );
}
