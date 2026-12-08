import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Samples the colour a photo ends on, so the sheet under the poster can start
/// from the picture's own tone instead of neutral black.
///
/// The photo keeps its composition in the top two thirds; the bottom third is
/// a gradient field. Fading the photo *into that field colour* (rather than
/// into black) is what hides the seam: the last rows of the image and the
/// first rows of the field are then exactly the same colour, so the boundary
/// stops being an edge and reads as the picture continuing out of focus.
class PosterTint {
  PosterTint._();

  /// The field starts this dark, which is also how dark the bottom of the
  /// photo is faded. Both ends must agree or the seam reappears.
  static const double dim = 0.62;

  static final Map<String, Color> _cache = {};
  static final Map<String, Future<Color?>> _inflight = {};

  /// Cached sample, if this photo has been measured already.
  static Color? peek(String key) => _cache[key];

  /// Average colour of the photo's bottom tenth.
  static Future<Color?> resolve(String key, ImageProvider provider) {
    final cached = _cache[key];
    if (cached != null) return Future.value(cached);
    final running = _inflight[key];
    if (running != null) return running;
    final future = _measure(provider)
        .then((color) {
          _inflight.remove(key);
          if (color != null) _cache[key] = color;
          return color;
        })
        .catchError((Object _) {
          _inflight.remove(key);
          return null;
        });
    _inflight[key] = future;
    return future;
  }

  /// The colour the sheet actually uses: the sample, dimmed enough for white
  /// text to sit on it.
  static Color fieldColor(Color sample) =>
      Color.lerp(sample, Colors.black, dim)!;

  static Future<Color?> _measure(ImageProvider provider) {
    final completer = Completer<Color?>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, synchronousCall) async {
        stream.removeListener(listener);
        try {
          completer.complete(await _averageBottom(info.image));
        } catch (_) {
          completer.complete(null);
        } finally {
          info.dispose();
        }
      },
      onError: (Object error, StackTrace? stackTrace) {
        stream.removeListener(listener);
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  /// Draws the bottom strip into a 4x4 scratch image and averages it: a true
  /// downsample rather than one filtered sample, so a single bright pixel
  /// cannot decide the whole field.
  static Future<Color?> _averageBottom(ui.Image image) async {
    const size = 4;
    final width = image.width.toDouble();
    final height = image.height.toDouble();
    final source = Rect.fromLTWH(0, height * 0.9, width, height * 0.1);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      source,
      Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    final scratch = await picture.toImage(size, size);
    picture.dispose();
    final data = await scratch.toByteData(format: ui.ImageByteFormat.rawRgba);
    scratch.dispose();
    if (data == null) return null;
    final bytes = data.buffer.asUint8List();
    var r = 0;
    var g = 0;
    var b = 0;
    const pixels = size * size;
    for (var i = 0; i < pixels; i++) {
      r += bytes[i * 4];
      g += bytes[i * 4 + 1];
      b += bytes[i * 4 + 2];
    }
    return Color.fromARGB(255, r ~/ pixels, g ~/ pixels, b ~/ pixels);
  }
}
