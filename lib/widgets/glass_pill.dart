import 'package:flutter/material.dart';

import '../app/app_theme.dart';
import 'depth_surface.dart';
import 'motion_widgets.dart';

/// Shared glass surface and press feedback for import and header controls.
class GlassPill extends StatelessWidget {
  const GlassPill({
    super.key,
    required this.child,
    this.onTap,
    this.semanticLabel,
    this.frost = false,
    this.light = false,
    this.overContent = true,
    this.height = AppSizes.transferPillHeight,
    this.padding = const EdgeInsets.fromLTRB(10, 0, 16, 0),
  });

  static const labelStyle = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    color: AppColors.ink,
    fontFeatures: AppText.tabular,
  );

  /// ink2: the minimum on a translucent surface.
  static const countStyle = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w500,
    color: AppColors.ink2,
    fontFeatures: AppText.tabular,
  );

  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final double height;
  final bool frost;

  /// Light on-photo glass (the poster); implies its own frost.
  final bool light;
  final bool overContent;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(height / 2);
    final body = Container(
      height: height,
      constraints: BoxConstraints(minWidth: height),
      padding: padding,
      child: Center(widthFactor: 1, child: child),
    );
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: semanticLabel,
      excludeSemantics: semanticLabel != null,
      onTap: onTap,
      child: Pressable(
        onTap: onTap,
        scale: 0.96,
        radius: height / 2,
        // Always the translucent glass tint; the
        // backdrop filter only runs where content passes underneath.
        child: DepthSurface.glass(
          radius: radius,
          frost: light || frost && overContent,
          light: light,
          child: body,
        ),
      ),
    );
  }
}
