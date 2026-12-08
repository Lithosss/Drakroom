import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Gaussian sigmas, in pyramid texels, of the six pre-blurred levels. Must
/// match `levelSigma()` in shaders/poster_swipe_blur.frag.
const List<double> kPosterPyramidSigmas = [2, 4, 8, 14, 22, 34];

/// Short side of a pyramid tile in texels. At roughly one texel per logical
/// pixel of the poster, every level is blurred well past its own sampling.
const double kPosterPyramidShortSide = 420;

/// Atlas layout: 3 columns × 2 rows, level `i` at column `i % 3`, row `i ~/ 3`.
const int _kCols = 3;
const int _kRows = 2;

/// A pre-blurred copy of one poster photo at every [kPosterPyramidSigmas]
/// level, packed into a single atlas so the swipe shader can blur each pixel
/// by a different amount with two texture reads instead of a wide kernel.
class PosterBlurPyramid {
  PosterBlurPyramid._(this.atlas, this.tileWidth, this.tileHeight);

  final ui.Image atlas;
  final double tileWidth;
  final double tileHeight;

  /// An independent handle for a consumer that disposes it on its own.
  PosterBlurPyramid clone() =>
      PosterBlurPyramid._(atlas.clone(), tileWidth, tileHeight);

  void dispose() => atlas.dispose();
}

/// Builds pyramids in the background for the photos around the current page
/// and keeps the most recent few, so the first frame of a swipe already has
/// one. Before a pyramid exists the shader falls back to its disk blur.
abstract final class PosterBlurPyramids {
  static const int _capacity = 5;

  static final LinkedHashMap<String, PosterBlurPyramid> _ready =
      LinkedHashMap();
  static final Map<String, Future<void>> _building = {};

  /// A clone of the cached pyramid for [key], or null when not built yet.
  /// The caller owns and must dispose the returned value.
  static PosterBlurPyramid? take(String key) {
    final hit = _ready.remove(key);
    if (hit == null) return null;
    _ready[key] = hit; // most recently used
    return hit.clone();
  }

  /// Starts building the pyramid for [key] unless it is cached or in flight.
  static Future<void> warm(String key, ImageProvider<Object> provider) {
    if (_ready.containsKey(key)) return Future.value();
    return _building[key] ??= _resolve(provider)
        .then((image) async {
          if (image == null) return;
          try {
            final pyramid = await _build(image);
            _ready.remove(key)?.dispose();
            _ready[key] = pyramid;
            while (_ready.length > _capacity) {
              final oldest = _ready.keys.first;
              _ready.remove(oldest)!.dispose();
            }
          } finally {
            image.dispose();
          }
        })
        .catchError((Object _) {})
        .whenComplete(() => _building.remove(key));
  }

  @visibleForTesting
  static void debugClear() {
    for (final p in _ready.values) {
      p.dispose();
    }
    _ready.clear();
  }

  static Future<ui.Image?> _resolve(ImageProvider<Object> provider) {
    final completer = Completer<ui.Image?>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        if (!completer.isCompleted) completer.complete(info.image.clone());
        info.dispose();
      },
      onError: (_, _) {
        stream.removeListener(listener);
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  static Future<PosterBlurPyramid> _build(ui.Image image) {
    final iw = image.width.toDouble();
    final ih = image.height.toDouble();
    final k = kPosterPyramidShortSide / math.max(1.0, math.min(iw, ih));
    final tileW = (iw * k).roundToDouble();
    final tileH = (ih * k).roundToDouble();
    final src = Rect.fromLTWH(0, 0, iw, ih);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (var i = 0; i < kPosterPyramidSigmas.length; i++) {
      final sigma = kPosterPyramidSigmas[i];
      final tile = Rect.fromLTWH(
        (i % _kCols) * tileW,
        (i ~/ _kCols) * tileH,
        tileW,
        tileH,
      );
      canvas
        ..save()
        ..clipRect(tile)
        // Clamp so each tile's edges blur into itself, not the neighbour.
        ..saveLayer(
          tile,
          Paint()
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
        )
        ..drawImageRect(
          image,
          src,
          tile,
          Paint()..filterQuality = FilterQuality.medium,
        )
        ..restore()
        ..restore();
    }
    final picture = recorder.endRecording();
    return picture
        .toImage((tileW * _kCols).toInt(), (tileH * _kRows).toInt())
        .then((atlas) {
          picture.dispose();
          return PosterBlurPyramid._(atlas, tileW, tileH);
        });
  }
}
