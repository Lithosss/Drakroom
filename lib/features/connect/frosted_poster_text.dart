import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'frosted_fill.dart';

/// Draws one line of poster text filled with the photo's own blurred colours.
///
/// Frosted style ([frosted] = true): each glyph is filled with a blurred,
/// auto-levelled slice of the photo via [ui.ImageShader]. When [pager] and the
/// neighbour photo providers are supplied, the shader shifts frame-by-frame
/// with the swipe and splits seamlessly along the live seam between adjacent
/// photos — giving real-time blurred colour blending with crisp glyph edges.
///
/// When [specularHighlight] is true, a restrained top-edge glass catchlight
/// (`BlendMode.screen`) is layered over the blurred fill without washing out
/// the underlying colours.
///
/// Performance fallback ([frosted] = false): plain white glyphs drawn with
/// [BlendMode.overlay].
class FrostedPosterText extends StatefulWidget {
  const FrostedPosterText({
    super.key,
    required this.text,
    required this.style,
    required this.provider,
    required this.posterSize,
    required this.origin,
    this.frosted = true,
    this.specularHighlight = false,
    this.overflow = TextOverflow.clip,
    this.sliceKey,
    this.imageFit = BoxFit.cover,
    this.pager,
    this.pageIndex = 0,
    this.prevProvider,
    this.prevSliceKey,
    this.nextProvider,
    this.nextSliceKey,
  });

  final String text;

  /// Typography for this line. Must not carry a [TextStyle.color]: the frosted
  /// variant paints the glyphs with a shader instead.
  final TextStyle style;

  /// The poster image. Its blurred slice becomes the glyph fill.
  final ImageProvider provider;

  /// Size of the poster box the image is laid out in.
  final Size posterSize;

  /// The viewer preserves the whole frame with contain; the poster crops with
  /// cover. The glyph shader must follow the same centred image transform.
  final BoxFit imageFit;

  /// Top-left of this text inside [posterSize], in logical pixels.
  final Offset origin;

  final bool frosted;

  /// Layers a subtle top-edge glass specular highlight on top of the blurred
  /// frosted fill.
  final bool specularHighlight;

  /// How a line too long for the poster ends. The date is short by design; the
  /// lens model can be long, so it passes [TextOverflow.ellipsis].
  final TextOverflow overflow;

  /// Identifies the composited fill shared by the lines of one photo. The date
  /// and the lens pass the same `objectId|profile`, so they reuse one slice
  /// instead of blurring the picture twice.
  final Object? sliceKey;

  /// Optional pager driving real-time horizontal sync of the blurred fill
  /// during swipes.
  final PageController? pager;
  final int pageIndex;
  final ImageProvider? prevProvider;
  final Object? prevSliceKey;
  final ImageProvider? nextProvider;
  final Object? nextSliceKey;

  @override
  State<FrostedPosterText> createState() => _FrostedPosterTextState();
}

class _SliceSlot {
  _SliceSlot(this._onChanged);

  final VoidCallback _onChanged;

  ImageProvider? _provider;
  Object? _key;
  ui.Image? image;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  int _generation = 0;

  void update({
    required bool enabled,
    required ImageProvider? provider,
    required Object? sliceKey,
  }) {
    if (!enabled || provider == null) {
      _detach();
      _provider = null;
      _key = null;
      image?.dispose();
      image = null;
      return;
    }
    final key = sliceKey ?? provider;
    if (_provider == provider && _key == key) return;
    _detach();
    _provider = provider;
    _key = key;

    // Synchronous cache hit prevents any 1-frame flash when crossing a page
    // boundary mid-swipe.
    final cached = FrostedFill.cached(key);
    if (cached != null) {
      image?.dispose();
      image = cached;
      return;
    }

    final stream = provider.resolve(ImageConfiguration.empty);
    _stream = stream;
    _listener = ImageStreamListener(
      (info, _) => _onImage(info, key),
      onError: (_, _) {},
    );
    stream.addListener(_listener!);
  }

  Future<void> _onImage(ImageInfo info, Object key) async {
    final generation = ++_generation;
    final source = info.image.clone();
    try {
      final slice = await FrostedFill.composeShared(key, source);
      if (generation != _generation) {
        slice.dispose();
        return;
      }
      image?.dispose();
      image = slice;
      _onChanged();
    } catch (_) {
      // Keep fallback paint on error.
    } finally {
      source.dispose();
    }
  }

  void _detach() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _listener = null;
    _stream = null;
    _generation++;
  }

  void dispose() {
    _detach();
    image?.dispose();
    image = null;
  }
}

class _FrostedPosterTextState extends State<FrostedPosterText> {
  late final _SliceSlot _current = _SliceSlot(_refresh);
  late final _SliceSlot _prev = _SliceSlot(_refresh);
  late final _SliceSlot _next = _SliceSlot(_refresh);

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _syncSlots();
  }

  @override
  void didUpdateWidget(covariant FrostedPosterText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSlots();
  }

  void _syncSlots() {
    _current.update(
      enabled: widget.frosted,
      provider: widget.provider,
      sliceKey: widget.sliceKey,
    );
    _prev.update(
      enabled: widget.frosted && widget.pager != null,
      provider: widget.prevProvider,
      sliceKey: widget.prevSliceKey,
    );
    _next.update(
      enabled: widget.frosted && widget.pager != null,
      provider: widget.nextProvider,
      sliceKey: widget.nextSliceKey,
    );
  }

  @override
  void dispose() {
    _current.dispose();
    _prev.dispose();
    _next.dispose();
    super.dispose();
  }

  /// Maps the poster's blurred image pixels onto this text's local
  /// coordinates, optionally shifted horizontally by [shiftX] during a swipe.
  Matrix4 _sliceMatrix(ui.Image slice, {double shiftX = 0}) {
    final imageWidth = slice.width.toDouble();
    final imageHeight = slice.height.toDouble();
    final poster = widget.posterSize;
    final scale = widget.imageFit == BoxFit.contain
        ? math.min(poster.width / imageWidth, poster.height / imageHeight)
        : math.max(poster.width / imageWidth, poster.height / imageHeight);
    final dx = (poster.width - imageWidth * scale) / 2 + shiftX;
    final dy = (poster.height - imageHeight * scale) / 2;
    return Matrix4.identity()
      ..translateByDouble(dx - widget.origin.dx, dy - widget.origin.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  TextStyle _resolveBaseStyle() {
    final textTheme = DefaultTextStyle.of(context).style;
    return textTheme.merge(widget.style);
  }

  Widget _glyphWithSlice(TextStyle base, ui.Image slice, {double shiftX = 0}) {
    final paint = Paint()
      ..isAntiAlias = true
      ..shader = ui.ImageShader(
        slice,
        TileMode.clamp,
        TileMode.clamp,
        _sliceMatrix(slice, shiftX: shiftX).storage,
        filterQuality: FilterQuality.medium,
      );
    return Text(
      widget.text,
      maxLines: 1,
      softWrap: false,
      overflow: widget.overflow,
      textScaler: TextScaler.noScaling,
      style: _withoutColor(base, foreground: paint),
    );
  }

  Widget _specularPass(TextStyle base) {
    final fontSize = base.fontSize ?? 24.0;
    final glyphHeight = fontSize * (base.height ?? 1.1);
    final highlightPaint = Paint()
      ..isAntiAlias = true
      ..blendMode = BlendMode.screen
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, glyphHeight),
        const [Color(0x66FFFFFF), Color(0x14FFFFFF), Color(0x00FFFFFF)],
        const [0.0, 0.28, 0.62],
      );
    return ExcludeSemantics(
      child: Text(
        widget.text,
        maxLines: 1,
        softWrap: false,
        overflow: widget.overflow,
        textScaler: TextScaler.noScaling,
        style: _withoutColor(base, foreground: highlightPaint),
      ),
    );
  }

  Widget _wrapSpecular(TextStyle base, Widget fill) {
    if (!widget.specularHighlight) return fill;
    return Stack(
      alignment: Alignment.topLeft,
      children: [fill, _specularPass(base)],
    );
  }

  Widget _buildSwipingFill(TextStyle base, ui.Image currentSlice) {
    final pager = widget.pager!;
    final page = pager.hasClients && pager.position.haveDimensions
        ? (pager.page ?? widget.pageIndex.toDouble())
        : widget.pageIndex.toDouble();
    final delta = (page - widget.pageIndex).clamp(-1.0, 1.0);
    if (delta.abs() < 0.001) {
      return _wrapSpecular(base, _glyphWithSlice(base, currentSlice));
    }

    final width = widget.posterSize.width;
    final ui.Image leftSlice;
    final double leftShiftX;
    final ui.Image rightSlice;
    final double rightShiftX;
    final double seamX;

    if (delta > 0) {
      leftSlice = currentSlice;
      leftShiftX = -delta * width;
      rightSlice = _next.image ?? currentSlice;
      rightShiftX = (1 - delta) * width;
      seamX = (1 - delta) * width;
    } else {
      leftSlice = _prev.image ?? currentSlice;
      leftShiftX = (-1 - delta) * width;
      rightSlice = currentSlice;
      rightShiftX = -delta * width;
      seamX = -delta * width;
    }

    final localSeamX = seamX - widget.origin.dx;
    final fill = Stack(
      alignment: Alignment.topLeft,
      children: [
        ClipRect(
          clipper: _HorizontalClipper(endX: localSeamX),
          child: _glyphWithSlice(base, leftSlice, shiftX: leftShiftX),
        ),
        ExcludeSemantics(
          child: ClipRect(
            clipper: _HorizontalClipper(startX: localSeamX),
            child: _glyphWithSlice(base, rightSlice, shiftX: rightShiftX),
          ),
        ),
      ],
    );
    return _wrapSpecular(base, fill);
  }

  @override
  Widget build(BuildContext context) {
    final base = _resolveBaseStyle();
    final slice = _current.image;
    if (!widget.frosted || slice == null) {
      final paint = Paint()
        ..color = Colors.white
        ..isAntiAlias = true;
      if (!widget.frosted) paint.blendMode = BlendMode.overlay;
      return Text(
        widget.text,
        maxLines: 1,
        softWrap: false,
        overflow: widget.overflow,
        // The line is pinned to a fixed origin inside the poster so the
        // frosted shader can be aligned; scaling it would move the fill.
        textScaler: TextScaler.noScaling,
        style: _withoutColor(base, foreground: paint),
      );
    }

    final pager = widget.pager;
    if (pager == null) {
      return _wrapSpecular(base, _glyphWithSlice(base, slice));
    }
    return AnimatedBuilder(
      animation: pager,
      builder: (context, _) => _buildSwipingFill(base, slice),
    );
  }

  /// [TextStyle] rejects a colour next to a foreground paint, so the shader
  /// style is rebuilt field by field from the resolved text style.
  ///
  /// Every typographic field has to be listed here: rebuilding the style drops
  /// whatever is left out, and the loss is silent. `fontVariations` in
  /// particular is how a variable face gets its weight on Android, so losing
  /// it would pin the poster to the font's default instance.
  TextStyle _withoutColor(
    TextStyle base, {
    required Paint foreground,
    List<Shadow>? shadows,
  }) {
    return TextStyle(
      inherit: base.inherit,
      fontFamily: base.fontFamily,
      fontFamilyFallback: base.fontFamilyFallback,
      fontStyle: base.fontStyle,
      fontSize: base.fontSize,
      fontWeight: base.fontWeight,
      fontFeatures: base.fontFeatures,
      fontVariations: base.fontVariations,
      letterSpacing: base.letterSpacing,
      wordSpacing: base.wordSpacing,
      height: base.height,
      leadingDistribution: base.leadingDistribution,
      locale: base.locale,
      shadows: shadows ?? base.shadows,
      foreground: foreground,
    );
  }
}

class _HorizontalClipper extends CustomClipper<Rect> {
  const _HorizontalClipper({this.startX, this.endX});

  final double? startX;
  final double? endX;

  @override
  Rect getClip(Size size) {
    final left = (startX ?? 0).clamp(0.0, size.width);
    final right = (endX ?? size.width).clamp(left, size.width);
    return Rect.fromLTRB(left, 0, right, size.height);
  }

  @override
  bool shouldReclip(_HorizontalClipper oldClipper) =>
      oldClipper.startX != startX || oldClipper.endX != endX;
}
