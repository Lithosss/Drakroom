import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'motion.dart';
import 'routes.dart';

/// Modal routes share the same scrim and delegate one defocus pass to the
/// page immediately underneath. Keep the previous page's defocus unchanged
/// when a confirmation is opened from a sheet.
mixin _ModalDepth<T> on PopupRoute<T> {
  bool get reduced;
  bool get stacked;

  @override
  bool get allowSnapshotting => true;

  late final DelegatedTransitionBuilder _depth = modalDefocus(
    stacked: stacked,
    reduced: reduced,
  );

  @override
  DelegatedTransitionBuilder get delegatedTransition => _depth;

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      nextRoute is ModalRoute && nextRoute.delegatedTransition != null;

  @override
  Color get barrierColor => stacked ? Colors.transparent : AppColors.scrim;
}

class DarkroomSheetRoute<T> extends ModalBottomSheetRoute<T>
    with _ModalDepth<T> {
  DarkroomSheetRoute({
    required super.builder,
    required super.capturedThemes,
    required this.reduced,
    required this.stacked,
  }) : super(
         isScrollControlled: true,
         useSafeArea: true,
         barrierLabel: '关闭',
         backgroundColor: Colors.transparent,
         elevation: 0,
         showDragHandle: false,
         sheetAnimationStyle: AnimationStyle(
           duration: reduced ? Motion.reducedFade : Motion.enterMove,
           reverseDuration: reduced ? Motion.reducedFade : Motion.sheetExit,
           curve: Motion.emph,
           reverseCurve: Motion.exit,
         ),
       );

  @override
  final bool reduced;
  @override
  final bool stacked;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    if (!reduced) {
      return super.buildPage(context, animation, secondaryAnimation);
    }
    final content = SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          type: MaterialType.transparency,
          child: Builder(builder: builder),
        ),
      ),
    );
    return FadeTransition(
      opacity: animation,
      child: capturedThemes?.wrap(content) ?? content,
    );
  }
}

class DarkroomDialogRoute<T> extends RawDialogRoute<T> with _ModalDepth<T> {
  DarkroomDialogRoute({
    required WidgetBuilder builder,
    required this.reduced,
    required this.stacked,
    required this.origin,
  }) : super(
         pageBuilder: (context, _, _) => builder(context),
         barrierLabel: '关闭',
         transitionDuration: reduced ? Motion.reducedFade : Motion.enter,
       );

  final Rect? origin;
  @override
  final bool reduced;
  @override
  final bool stacked;

  @override
  Duration get reverseTransitionDuration =>
      reduced ? Motion.reducedFade : Motion.sheetExit;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reduced) return FadeTransition(opacity: animation, child: child);
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final value = animation.value.clamp(0.0, 1.0);
        final t = animation.status == AnimationStatus.reverse
            ? 1 - Motion.exit.transform(1 - value)
            : Motion.settle.transform(value);
        final center = MediaQuery.sizeOf(context).center(Offset.zero);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: ((origin?.center ?? center) - center) * (1 - t),
            child: Transform.scale(scale: .94 + .06 * t, child: child),
          ),
        );
      },
    );
  }
}
