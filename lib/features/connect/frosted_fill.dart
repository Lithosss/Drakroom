import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Builds the frosted slice that fills the poster date.
///
/// A plain "blur, then mix 40% white" recipe only works on a bright photo: on
/// a night shot the slice is dark, the milk barely lifts it, and the date
/// lands as flat grey that carries none of the picture's colour. So the slice
/// is auto-levelled: measure its mean, then scale it until the glyph fill sits
/// at [targetMean]. The hue survives the gain, so the date still reads as
/// "made of this photo" — it just cannot go dark any more.
class FrostedFill {
  FrostedFill._();

  /// Mean luminance the glyph fill is levelled to, 0..1.
  static const double targetMean = 0.66;

  /// How much of the levelled slice is replaced by white at the end.
  static const double milk = 0.24;

  static const double _maxWidth = 480;

  /// Luminance of the slice before levelling, 0..1.
  static Future<double> meanOf(ui.Image image) async {
    final scratch = await _downscale(image, 4);
    try {
      final data = await scratch.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return 0;
      final bytes = data.buffer.asUint8List();
      var total = 0.0;
      for (var i = 0; i < 16; i++) {
        total +=
            0.2126 * bytes[i * 4] +
            0.7152 * bytes[i * 4 + 1] +
            0.0722 * bytes[i * 4 + 2];
      }
      return total / 16 / 255;
    } finally {
      scratch.dispose();
    }
  }

  /// Blurs, levels and milks the photo into the glyph fill.
  ///
  /// Nothing here uses a colour filter. A paint carrying both a colour filter
  /// and an image filter is not dependable across backends — on the device the
  /// levelling was dropped and the date stayed exactly as dark as before — so
  /// the gain is applied by drawing the blurred slice onto itself with
  /// [BlendMode.plus]. Additive blending is plain raster work and behaves the
  /// same everywhere.
  static Future<ui.Image> compose(ui.Image source) async {
    final mean = await meanOf(source);
    final gain = (targetMean / math.max(mean, 0.04)).clamp(1.0, 8.0);
    final ratio = math.min(1.0, _maxWidth / source.width);
    final width = (source.width * ratio).round();
    final height = (source.height * ratio).round();

    final blurred = await _render(
      width,
      height,
      (canvas) => canvas.drawImage(
        source,
        Offset.zero,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: 26,
            sigmaY: 26,
            tileMode: TileMode.clamp,
          ),
      ),
      scale: ratio,
    );

    try {
      final whole = gain.floor().clamp(1, 8);
      final part = gain - whole;
      return await _render(width, height, (canvas) {
        final plus = Paint()..blendMode = BlendMode.plus;
        for (var i = 0; i < whole; i++) {
          canvas.drawImage(blurred, Offset.zero, plus);
        }
        if (part > 0.02) {
          canvas.drawImage(
            blurred,
            Offset.zero,
            Paint()
              ..blendMode = BlendMode.plus
              ..color = Colors.white.withValues(alpha: part),
          );
        }
        canvas.drawRect(
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          Paint()..color = Colors.white.withValues(alpha: milk),
        );
      });
    } finally {
      blurred.dispose();
    }
  }

  /// Small LRU cache of composited slices (current + prev + next + spare) so
  /// real-time swipe transitions across neighbour photos never re-blur or flash.
  static const int _maxCacheEntries = 4;
  static final Map<Object, ui.Image> _cache = {};
  static final Map<Object, Future<ui.Image>> _inFlight = {};

  /// Returns a clone of an already-composited slice synchronously, or null if
  /// not yet cached.
  static ui.Image? cached(Object key) {
    final hit = _cache.remove(key);
    if (hit == null) return null;
    _cache[key] = hit;
    return hit.clone();
  }

  /// Composes [source] once per [key] and hands every caller a clone.
  static Future<ui.Image> composeShared(Object key, ui.Image source) {
    final hit = cached(key);
    if (hit != null) return Future.value(hit);
    final pending = _inFlight[key];
    if (pending != null) return pending.then((image) => image.clone());
    final future = compose(source);
    _inFlight[key] = future;
    future.then(
      (image) {
        _inFlight.remove(key);
        _cache.remove(key)?.dispose();
        _cache[key] = image;
        while (_cache.length > _maxCacheEntries) {
          final oldestKey = _cache.keys.first;
          _cache.remove(oldestKey)?.dispose();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _inFlight.remove(key);
      },
    );
    return future.then((image) => image.clone());
  }

  /// Runs [draw] onto a fresh picture of [width] x [height]. [scale] maps the
  /// drawing's own coordinates into that picture.
  static Future<ui.Image> _render(
    int width,
    int height,
    void Function(Canvas canvas) draw, {
    double scale = 1,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(scale, scale);
    draw(canvas);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  static Future<ui.Image> _downscale(ui.Image image, int size) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    return picture.toImage(size, size).whenComplete(picture.dispose);
  }
}
