import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../ptp/ptp_registry.dart';

/// Loads a full JPEG from the connected PTP/IP camera into the image cache.
///
/// RAW files are never routed here: [AlbumPhoto] falls back to the camera's
/// embedded JPEG thumbnail because Flutter cannot decode NEF/ARW bytes.
class PtpObjectImage extends ImageProvider<PtpObjectImage> {
  const PtpObjectImage({
    required this.url,
    required this.cacheKey,
    this.scale = 1.0,
    this.maxBytes = 32 * 1024 * 1024,
  });

  final String url;
  final String cacheKey;
  final double scale;
  final int maxBytes;

  @override
  Future<PtpObjectImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<PtpObjectImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    PtpObjectImage key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<PtpObjectImage>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    PtpObjectImage key,
    ImageDecoderCallback decode,
  ) async {
    try {
      final bytes = await PtpRegistry.fetchObjectUrl(
        key.url,
        maxBytes: key.maxBytes,
      );
      if (bytes.isEmpty) throw StateError('尼康原图为空：${key.url}');
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (error) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) {
    return other is PtpObjectImage &&
        other.url == url &&
        other.cacheKey == cacheKey &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(url, cacheKey, scale);

  @override
  String toString() => '${objectRuntimeType(this, 'PtpObjectImage')}("$url")';
}
