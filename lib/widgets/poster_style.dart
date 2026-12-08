import 'package:flutter/material.dart';

import '../app/app_theme.dart';

export '../app/app_theme.dart' show kPosterSerifFamily, kPosterSerifFallback;

/// A filled index mark, not a frame around the photograph. The poster strip
/// uses brightness and this small white tab to identify its current frame.
class PosterSelectionMark extends StatelessWidget {
  const PosterSelectionMark({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 26,
      height: 5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.paper,
          borderRadius: BorderRadius.all(Radius.circular(3)),
          boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
        ),
      ),
    );
  }
}
