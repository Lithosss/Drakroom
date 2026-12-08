import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Native-pixel zoom, using the contain-fitted image and physical screen pixels.
double previewNativeScale(Size image, Size viewport, double pixelRatio) {
  if (image.isEmpty || viewport.isEmpty || pixelRatio <= 0) return 1;
  final fit = math.min(
    viewport.width / image.width,
    viewport.height / image.height,
  );
  return math.max(1, 1 / (fit * pixelRatio));
}

Rect _previewRect(Size viewport, double? aspect) {
  if (aspect == null || aspect <= 0 || viewport.isEmpty) {
    return Offset.zero & viewport;
  }
  final width = math.min(viewport.width, viewport.height * aspect);
  final height = width / aspect;
  return Rect.fromCenter(
    center: viewport.center(Offset.zero),
    width: width,
    height: height,
  );
}

(double, double) _bounds(
  double viewport,
  double start,
  double length,
  double scale,
) {
  if (length * scale <= viewport) {
    final centered = (viewport - length * scale) / 2 - start * scale;
    return (centered, centered);
  }
  return (viewport - (start + length) * scale, -start * scale);
}

/// Constrain the photograph, not just InteractiveViewer's letterboxed child.
/// An axis smaller than the screen stays centered; a larger one cannot pan
/// past its edge and expose additional empty space.
Matrix4 previewZoomTransform(
  Size viewport,
  Offset translation,
  double scale, {
  double? aspect,
}) {
  final frame = _previewRect(viewport, aspect);
  final (minX, maxX) = _bounds(viewport.width, frame.left, frame.width, scale);
  final (minY, maxY) = _bounds(viewport.height, frame.top, frame.height, scale);
  return Matrix4.identity()
    ..translateByDouble(
      translation.dx.clamp(minX, maxX).toDouble(),
      translation.dy.clamp(minY, maxY).toDouble(),
      0,
      1,
    )
    ..scaleByDouble(scale, scale, 1, 1);
}

/// Zoom around a screen point without moving the scene point underneath it.
Matrix4 previewZoomAt(
  Matrix4 current,
  Size viewport,
  Offset point,
  double scale, {
  double? aspect,
}) {
  final oldScale = current.getMaxScaleOnAxis();
  final old = current.getTranslation();
  final ratio = scale / oldScale;
  return previewZoomTransform(
    viewport,
    Offset(
      point.dx - (point.dx - old.x) * ratio,
      point.dy - (point.dy - old.y) * ratio,
    ),
    scale,
    aspect: aspect,
  );
}

/// -1: outward drag at the right edge (next), +1: left edge (previous).
int previewOutwardEdge(
  Matrix4 transform,
  Size viewport,
  double deltaX, {
  double? aspect,
}) {
  final scale = transform.getMaxScaleOnAxis();
  final frame = _previewRect(viewport, aspect);
  final (minX, maxX) = _bounds(viewport.width, frame.left, frame.width, scale);
  final x = transform.getTranslation().x;
  if (deltaX > 0 && x >= maxX - 1) return 1;
  if (deltaX < 0 && x <= minX + 1) return -1;
  return 0;
}
