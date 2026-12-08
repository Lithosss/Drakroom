import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../app/app_theme.dart';

/// The layered surfaces of the Darkroom system.
///
/// * [DepthSurface.glass]: D1/D2. With [frost] it samples its backdrop through
///   one composed filter (blur, then saturation and darkening, §3.4) inside
///   the shell's `BackdropGroup`; without it, it is the same tint over a flat
///   field that has nothing to blur.
/// * [DepthSurface.modal]: D3/D4. Tint only, because the route below is
///   already defocused; solid when that defocus is unavailable.
class DepthSurface extends StatelessWidget {
  const DepthSurface({
    super.key,
    required this.radius,
    required this.fill,
    required this.child,
  }) : light = false,
       _kind = _Kind.plain;

  const DepthSurface.glass({
    super.key,
    required this.radius,
    required this.child,
    bool frost = true,
    this.light = false,
  }) : fill = light ? AppColors.glassLight : AppColors.glass,
       _kind = frost ? _Kind.frost : _Kind.plain;

  const DepthSurface.modal({
    super.key,
    required this.radius,
    required this.child,
  }) : fill = AppColors.modalFill,
       light = false,
       _kind = _Kind.modal;

  final BorderRadius radius;
  final Color fill;

  /// On-photo variant: a light wash instead of a dark tint.
  final bool light;
  final Widget child;
  final _Kind _kind;

  @override
  Widget build(BuildContext context) {
    final filtered = switch (_kind) {
      _Kind.frost => DepthEffects.frost(context),
      _Kind.modal => DepthEffects.blur(context),
      _Kind.plain => true,
    };
    final color = filtered
        ? fill
        : switch (_kind) {
            _Kind.frost =>
              light ? AppColors.glassLightSolid : AppColors.glassSolid,
            _Kind.modal => AppColors.modalFillSolid,
            _Kind.plain => fill,
          };
    // No top highlight and no Stack: the child
    // must receive the surface's own constraints, or content inside a fixed
    // 44 dp button shrinks to its glyph and sits against the left edge.
    Widget surface = ColoredBox(color: color, child: child);
    if (_kind == _Kind.frost && filtered) {
      surface = BackdropFilter.grouped(
        filter: ImageFilter.compose(
          outer: ColorFilter.matrix(
            light ? AppColors.materialMatrixLight : AppColors.materialMatrix,
          ),
          inner: ImageFilter.blur(
            sigmaX: AppColors.blurSigma,
            sigmaY: AppColors.blurSigma,
          ),
        ),
        child: surface,
      );
    }
    return ClipRRect(borderRadius: radius, child: surface);
  }
}

enum _Kind { plain, frost, modal }

/// A drop shadow painted only outside [radius]'s shape (§3.5). A glass
/// surface samples whatever is painted beneath it, so a shadow under its own
/// body would turn the glass murky.
class OuterShadow extends StatelessWidget {
  const OuterShadow({
    super.key,
    required this.radius,
    required this.child,
    this.color = const Color(0x66000000),
    this.blur = 28,
    this.offset = const Offset(0, 10),
  });

  final BorderRadius radius;
  final Color color;
  final double blur;
  final Offset offset;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _OuterShadowPainter(radius, color, blur, offset),
    child: child,
  );
}

class _OuterShadowPainter extends CustomPainter {
  _OuterShadowPainter(this.radius, this.color, this.blur, this.offset);

  final BorderRadius radius;
  final Color color;
  final double blur;
  final Offset offset;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = radius.toRRect(Offset.zero & size);
    final reach = blur * 2 + offset.distance;
    canvas
      ..save()
      ..clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect((Offset.zero & size).inflate(reach)),
          Path()..addRRect(shape),
        ),
      )
      ..drawRRect(
        shape.shift(offset),
        Paint()
          ..color = color
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_OuterShadowPainter old) =>
      old.radius != radius ||
      old.color != color ||
      old.blur != blur ||
      old.offset != offset;
}
