import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'poster_blur_pyramid.dart';

/// Loads and caches the compiled GLSL fragment program that renders the
/// poster's focus-pull swipe (a depth-of-field blur field peaking on the seam,
/// mixed in linear light) in a single GPU pass with no offscreen `saveLayer`.
class PosterSwipeShader {
  PosterSwipeShader._();

  static const String assetKey = 'shaders/poster_swipe_blur.frag';

  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram?>? _loading;

  /// Synchronously returns the cached program if already compiled.
  static ui.FragmentProgram? get program => _program;

  /// Preloads the shader once. Safe to call repeatedly; returns `null` in
  /// environments where shader assets are unavailable (e.g. headless widget
  /// tests), allowing the caller to fall back cleanly.
  static Future<ui.FragmentProgram?> ensureLoaded() {
    if (_program != null) return Future.value(_program);
    return _loading ??= ui.FragmentProgram.fromAsset(assetKey)
        .then<ui.FragmentProgram?>((p) {
          _program = p;
          return p;
        })
        .catchError((Object _) => null)
        .whenComplete(() => _loading = null);
  }
}

/// Everything about one frame of the swipe that the shader needs besides the
/// two images. All lengths are logical pixels; see `_PosterPager` for how
/// each one is derived from the pager position.
@immutable
class PosterSwipeFrame {
  const PosterSwipeFrame({
    required this.frac,
    required this.blurA,
    required this.blurB,
    required this.seamBlur,
    required this.scaleA,
    required this.scaleB,
    required this.offsetA,
    required this.offsetB,
    required this.seamCenter,
    required this.feather,
    required this.band,
    required this.wobble,
    required this.glow,
  });

  final double frac;

  /// Whole-image defocus of the outgoing / incoming photo.
  final double blurA;
  final double blurB;

  /// Extra blur at the seam itself, already scaled by the swipe envelope.
  final double seamBlur;
  final double scaleA;
  final double scaleB;
  final double offsetA;
  final double offsetB;
  final double seamCenter;

  /// Width of the cross-fade band.
  final double feather;

  /// Half-width of the seam blur peak; wider than [feather] so the
  /// cross-fade only ever happens on already-blurred pixels.
  final double band;

  /// How far the boundary may bend, already scaled by the envelope.
  final double wobble;

  /// Envelope for the seam's saturation hold and halation.
  final double glow;

  @override
  bool operator ==(Object other) =>
      other is PosterSwipeFrame &&
      other.frac == frac &&
      other.blurA == blurA &&
      other.blurB == blurB &&
      other.seamBlur == seamBlur &&
      other.scaleA == scaleA &&
      other.scaleB == scaleB &&
      other.offsetA == offsetA &&
      other.offsetB == offsetB &&
      other.seamCenter == seamCenter &&
      other.feather == feather &&
      other.band == band &&
      other.wobble == wobble &&
      other.glow == glow;

  @override
  int get hashCode => Object.hash(
    frac,
    blurA,
    blurB,
    seamBlur,
    scaleA,
    scaleB,
    offsetA,
    offsetB,
    seamCenter,
    feather,
    band,
    wobble,
    glow,
  );
}

/// Heights of the frosted top and tail bands in logical pixels.
typedef PosterEdgeFrost = ({double top, double tail});

/// Resolves the poster textures and their pre-blurred images. No stage reads
/// the scene behind the poster, so a thumbnail scroll can't trigger a new
/// backdrop blur. In a swipe, this resolves the two adjacent photos and
/// paints the single-pass GLSL transition when both textures and the compiled
/// shader are ready; otherwise renders [fallback] so initial frames and widget
/// tests remain seamless. Until a pyramid is built the shader blurs with its
/// own disk kernel instead.
class PosterSwipeShaderStage extends StatefulWidget {
  const PosterSwipeShaderStage({
    super.key,
    required this.providerA,
    required this.providerB,
    required this.pyramidKeyA,
    required this.pyramidKeyB,
    required PosterSwipeFrame this.frame,
    required this.frost,
    required this.fallback,
  });

  const PosterSwipeShaderStage.still({
    super.key,
    required ImageProvider<Object> provider,
    required String pyramidKey,
    required this.frost,
    required this.fallback,
  }) : providerA = provider,
       pyramidKeyA = pyramidKey,
       providerB = null,
       pyramidKeyB = null,
       frame = null;

  final ImageProvider<Object>? providerA;
  final ImageProvider<Object>? providerB;
  final String? pyramidKeyA;
  final String? pyramidKeyB;
  final PosterSwipeFrame? frame;
  final PosterEdgeFrost frost;
  final Widget fallback;

  @override
  State<PosterSwipeShaderStage> createState() => _PosterSwipeShaderStageState();
}

class _PosterSwipeShaderStageState extends State<PosterSwipeShaderStage> {
  ui.FragmentShader? _shader;
  late final _TextureSlot _slotA = _TextureSlot(_onTextureReady);
  late final _TextureSlot _slotB = _TextureSlot(_onTextureReady);
  late final _PyramidSlot _pyrA = _PyramidSlot(_onTextureReady);
  late final _PyramidSlot _pyrB = _PyramidSlot(_onTextureReady);

  void _onTextureReady() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _initShader();
    _syncSlots();
  }

  void _initShader() {
    final cached = PosterSwipeShader.program;
    if (cached != null) {
      _shader = cached.fragmentShader();
      return;
    }
    unawaited(
      PosterSwipeShader.ensureLoaded().then((program) {
        if (!mounted || program == null || _shader != null) return;
        setState(() {
          _shader = program.fragmentShader();
          _syncSlots();
        });
      }),
    );
  }

  @override
  void didUpdateWidget(covariant PosterSwipeShaderStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shader == null && PosterSwipeShader.program != null) {
      _shader = PosterSwipeShader.program!.fragmentShader();
    }
    _syncSlots();
  }

  void _syncSlots() {
    _slotA.update(widget.providerA);
    _slotB.update(widget.providerB);
    // Pyramids only matter once the shader can use them.
    if (_shader == null) return;
    _pyrA.update(widget.pyramidKeyA, widget.providerA);
    _pyrB.update(widget.pyramidKeyB, widget.providerB);
  }

  @override
  void dispose() {
    _slotA.dispose();
    _slotB.dispose();
    _pyrA.dispose();
    _pyrB.dispose();
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    final imgA = _slotA.image;
    final still = widget.frame == null;
    final imgB = still ? imgA : _slotB.image;
    if (shader == null ||
        imgA == null ||
        imgB == null ||
        (still && _pyrA.pyramid == null)) {
      return widget.fallback;
    }
    return CustomPaint(
      key: ValueKey(still ? 'poster-still-shader' : 'poster-swipe-shader'),
      painter: _PosterSwipeShaderPainter(
        shader: shader,
        imgA: imgA,
        imgB: imgB,
        pyrA: _pyrA.pyramid,
        pyrB: _pyrB.pyramid,
        frame: widget.frame,
        frost: widget.frost,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _TextureSlot {
  _TextureSlot(this._onChanged);

  final VoidCallback _onChanged;

  ImageProvider<Object>? _provider;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ui.Image? image;

  void update(ImageProvider<Object>? provider) {
    if (_provider == provider) return;
    _detach();
    _provider = provider;
    if (provider == null) {
      image?.dispose();
      image = null;
      return;
    }
    var syncResolved = false;
    final stream = provider.resolve(ImageConfiguration.empty);
    _stream = stream;
    _listener = ImageStreamListener((info, synchronousCall) {
      image?.dispose();
      image = info.image.clone();
      info.dispose();
      if (synchronousCall) {
        syncResolved = true;
      } else {
        _onChanged();
      }
    }, onError: (_, _) {});
    stream.addListener(_listener!);
    if (!syncResolved && image != null) {
      // Drop stale texture from the previous provider while the new one loads.
      image?.dispose();
      image = null;
    }
  }

  void _detach() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _listener = null;
    _stream = null;
  }

  void dispose() {
    _detach();
    image?.dispose();
    image = null;
  }
}

/// Holds this stage's own handle on a cached [PosterBlurPyramid], asking the
/// cache to build one when it has none yet.
class _PyramidSlot {
  _PyramidSlot(this._onChanged);

  final VoidCallback _onChanged;

  String? _key;
  bool _disposed = false;
  PosterBlurPyramid? pyramid;

  void update(String? key, ImageProvider<Object>? provider) {
    if (key == _key) return;
    pyramid?.dispose();
    pyramid = null;
    _key = key;
    if (key == null || provider == null) return;
    pyramid = PosterBlurPyramids.take(key);
    if (pyramid != null) return;
    unawaited(
      PosterBlurPyramids.warm(key, provider).then((_) {
        if (_disposed || _key != key || pyramid != null) return;
        pyramid = PosterBlurPyramids.take(key);
        if (pyramid != null) _onChanged();
      }),
    );
  }

  void dispose() {
    _disposed = true;
    pyramid?.dispose();
    pyramid = null;
  }
}

class _PosterSwipeShaderPainter extends CustomPainter {
  const _PosterSwipeShaderPainter({
    required this.shader,
    required this.imgA,
    required this.imgB,
    required this.pyrA,
    required this.pyrB,
    required this.frame,
    required this.frost,
  });

  final ui.FragmentShader shader;
  final ui.Image imgA;
  final ui.Image imgB;
  final PosterBlurPyramid? pyrA;
  final PosterBlurPyramid? pyrB;
  final PosterSwipeFrame? frame;
  final PosterEdgeFrost frost;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame;
    final a = pyrA;
    final b = pyrB;
    // Uniform slots match shaders/poster_swipe_blur.frag declaration order.
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, imgA.width.toDouble())
      ..setFloat(3, imgA.height.toDouble())
      ..setFloat(4, imgB.width.toDouble())
      ..setFloat(5, imgB.height.toDouble())
      ..setFloat(6, f?.frac ?? 0)
      ..setFloat(7, f?.blurA ?? 0)
      ..setFloat(8, f?.blurB ?? 0)
      ..setFloat(9, f?.seamBlur ?? 0)
      ..setFloat(10, f?.scaleA ?? 1)
      ..setFloat(11, f?.scaleB ?? 1)
      ..setFloat(12, f?.offsetA ?? 0)
      ..setFloat(13, f?.offsetB ?? 0)
      ..setFloat(14, f?.seamCenter ?? 0)
      ..setFloat(15, f?.feather ?? 1)
      ..setFloat(16, f?.band ?? 1)
      ..setFloat(17, f?.wobble ?? 0)
      ..setFloat(18, f?.glow ?? 0)
      ..setFloat(19, a?.tileWidth ?? 1)
      ..setFloat(20, a?.tileHeight ?? 1)
      ..setFloat(21, a == null ? 0 : 1)
      ..setFloat(22, b?.tileWidth ?? 1)
      ..setFloat(23, b?.tileHeight ?? 1)
      ..setFloat(24, b == null ? 0 : 1)
      ..setFloat(25, f == null ? 1 : 0)
      ..setFloat(26, frost.top)
      ..setFloat(27, frost.tail)
      ..setImageSampler(0, imgA, filterQuality: FilterQuality.low)
      ..setImageSampler(1, imgB, filterQuality: FilterQuality.low)
      // Every sampler must be bound; a missing pyramid gets a stand-in the
      // shader never reads (its availability flag is 0).
      ..setImageSampler(2, a?.atlas ?? imgA, filterQuality: FilterQuality.low)
      ..setImageSampler(3, b?.atlas ?? imgB, filterQuality: FilterQuality.low);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_PosterSwipeShaderPainter oldDelegate) =>
      !identical(oldDelegate.imgA, imgA) ||
      !identical(oldDelegate.imgB, imgB) ||
      !identical(oldDelegate.pyrA, pyrA) ||
      !identical(oldDelegate.pyrB, pyrB) ||
      oldDelegate.frame != frame ||
      oldDelegate.frost != frost;
}
