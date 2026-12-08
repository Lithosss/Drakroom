import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Full-bleed on phones; a centered phone-like frame on wide screens so the
/// layout keeps the poster proportions.
class AppSurface extends StatelessWidget {
  const AppSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth > 560;
        if (!wide) {
          return ColoredBox(color: AppColors.canvas, child: child);
        }

        final availableHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight - 48
            : 900.0;
        final height = math.min(availableHeight, 900.0);

        return ColoredBox(
          color: AppColors.pageBackdrop,
          child: Center(
            child: Container(
              width: 430,
              height: height,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: AppColors.canvas,
                borderRadius: BorderRadius.circular(30),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x99000000),
                    blurRadius: 60,
                    offset: Offset(0, 18),
                  ),
                ],
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
