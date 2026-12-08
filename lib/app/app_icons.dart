import 'package:flutter/material.dart';

import 'app_glyphs.dart';
import 'app_theme.dart';

enum CameraGlyphVariant { detail, compact, navigation }

/// Hand-drawn camera/album marks matching the line-art icon set.
class CameraGlyph extends StatelessWidget {
  const CameraGlyph({
    super.key,
    this.size = 66,
    this.color = AppColors.ink,
    this.variant = CameraGlyphVariant.detail,
    this.strokeWidth,
  });

  final double size;
  final Color color;
  final CameraGlyphVariant variant;
  final double? strokeWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _CameraGlyphPainter(
          color: color,
          variant: variant,
          strokeWidth:
              strokeWidth ?? (variant == CameraGlyphVariant.detail ? 1.7 : 1.8),
        ),
      ),
    );
  }
}

class _CameraGlyphPainter extends CustomPainter {
  _CameraGlyphPainter({
    required this.color,
    required this.variant,
    required this.strokeWidth,
  });

  final Color color;
  final CameraGlyphVariant variant;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final viewBox = variant == CameraGlyphVariant.detail ? 64.0 : 24.0;
    canvas.save();
    canvas.scale(size.width / viewBox, size.height / viewBox);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final body = Path();
    if (variant == CameraGlyphVariant.detail) {
      body
        ..moveTo(7, 19)
        ..lineTo(19, 19)
        ..lineTo(24, 12)
        ..lineTo(41, 12)
        ..lineTo(46, 19)
        ..lineTo(57, 19)
        ..lineTo(57, 52)
        ..lineTo(7, 52)
        ..close();
      canvas.drawPath(body, paint);
      canvas.drawCircle(const Offset(32, 35), 11, paint);
      canvas.drawLine(const Offset(48, 25), const Offset(51, 25), paint);
    } else {
      if (variant == CameraGlyphVariant.compact) {
        body
          ..moveTo(3, 7)
          ..lineTo(7, 7)
          ..lineTo(8.5, 5)
          ..lineTo(15.5, 5)
          ..lineTo(17, 7)
          ..lineTo(21, 7)
          ..lineTo(21, 20)
          ..lineTo(3, 20)
          ..close();
        canvas.drawPath(body, paint);
        canvas.drawCircle(const Offset(12, 13), 4, paint);
      } else {
        body
          ..moveTo(3, 7)
          ..lineTo(7, 7)
          ..lineTo(9, 4)
          ..lineTo(15, 4)
          ..lineTo(17, 7)
          ..lineTo(21, 7)
          ..lineTo(21, 20)
          ..lineTo(3, 20)
          ..close();
        canvas.drawPath(body, paint);
        canvas.drawCircle(const Offset(12, 13), 4, paint);
      }
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CameraGlyphPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.variant != variant ||
      oldDelegate.strokeWidth != strokeWidth;
}

class AlbumGlyph extends StatelessWidget {
  const AlbumGlyph({
    super.key,
    this.size = 23,
    this.color = AppColors.ink,
    this.strokeWidth = 1.8,
  });

  final double size;
  final Color color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _AlbumGlyphPainter(color: color, strokeWidth: strokeWidth),
      ),
    );
  }
}

class _AlbumGlyphPainter extends CustomPainter {
  _AlbumGlyphPainter({required this.color, required this.strokeWidth});

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(3, 4, 18, 16),
        const Radius.circular(2),
      ),
      paint,
    );
    canvas.drawCircle(const Offset(8.5, 9), 1.5, paint);
    final mountain = Path()
      ..moveTo(21, 15)
      ..lineTo(16, 10)
      ..lineTo(5, 20);
    canvas.drawPath(mountain, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AlbumGlyphPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}

class SettingsGlyph extends StatelessWidget {
  const SettingsGlyph({super.key, this.size = 23, this.color = AppColors.ink});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return GlyphIcon(AppGlyph.settings, size: size, color: color);
  }
}
