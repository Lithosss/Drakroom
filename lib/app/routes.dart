import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'app_theme.dart';
import 'motion.dart';

/// Measures the actual control at both ends of a focus pull. Its layout is
/// preserved while the control is hidden behind the transition.
class FocusOrigin extends StatefulWidget {
  const FocusOrigin({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  State<FocusOrigin> createState() => _FocusOriginState();
}

class _FocusOriginState extends State<FocusOrigin> {
  bool _covered = false;

  void cover(bool value) {
    if (mounted && value != _covered) setState(() => _covered = value);
  }

  Rect? rectIn(BuildContext ancestor) {
    if (!mounted || !context.mounted) return null;
    final box = context.findRenderObject();
    final viewport = ancestor.findRenderObject();
    if (box is! RenderBox ||
        viewport is! RenderBox ||
        !box.attached ||
        !viewport.attached ||
        !box.hasSize ||
        !viewport.hasSize) {
      return null;
    }
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      Offset.zero & box.size,
    );
    final visible = Offset.zero & viewport.size;
    // A scrolling origin can be laid out offscreen or under the pinned chrome.
    final top = MediaQuery.paddingOf(context).top;
    final clip = Rect.fromLTRB(0, top, visible.right, visible.bottom);
    if (rect.isEmpty || !clip.overlaps(rect)) return null;
    var clipped = false;
    context.visitAncestorElements((element) {
      if (element.widget is! Viewport &&
          element.widget is! ShrinkWrappingViewport) {
        return true;
      }
      final render = element.findRenderObject();
      if (render is RenderBox && render.hasSize) {
        final bounds = MatrixUtils.transformRect(
          render.getTransformTo(viewport),
          Offset.zero & render.size,
        );
        clipped = !bounds.overlaps(rect);
      }
      return false;
    });
    return clipped ? null : rect;
  }

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: _covered ? 0 : 1,
    child: IgnorePointer(
      ignoring: _covered,
      child: ExcludeSemantics(
        excluding: _covered,
        child: Builder(builder: widget.builder),
      ),
    ),
  );
}

/// Parent/child navigation uses the same animation for both focal planes.
/// Tabs and the viewer's shared-photo flight have their own spatial models.
class FocusPullRoute<T> extends PageRoute<T> {
  FocusPullRoute({
    required BuildContext context,
    required this.builder,
    this.originRadius = AppRadius.lg,
    super.settings,
  }) : reduced = Motion.reduced(context),
       _origin = context.findAncestorStateOfType<_FocusOriginState>();

  final WidgetBuilder builder;
  final double originRadius;
  final bool reduced;
  final _FocusOriginState? _origin;
  Rect? _source;
  bool _hasReturned = false;
  bool _direct = false;

  @override
  bool get maintainState => true;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration =>
      reduced ? Motion.reducedFade : Motion.enterShared;
  @override
  Duration get reverseTransitionDuration =>
      reduced ? Motion.reducedFade : Motion.move;

  void _measureOrigin() {
    final viewport = navigator?.context;
    _source = viewport == null ? null : _origin?.rectIn(viewport);
  }

  @override
  TickerFuture didPush() {
    _measureOrigin();
    _origin?.cover(!reduced);
    return super.didPush();
  }

  @override
  bool didPop(T? result) {
    if (!_direct) _measureOrigin();
    _hasReturned = true;
    final origin = _origin;
    if (origin != null) {
      // Restore at dismissal, before the next hit test on the parent.
      animation!.addStatusListener((status) {
        if (status == AnimationStatus.dismissed) origin.cover(false);
      });
    }
    return super.didPop(result);
  }

  @override
  void dispose() {
    final origin = _origin;
    // Navigator may dispose routes during the build that removes them.
    if (origin != null) {
      final binding = WidgetsBinding.instance;
      binding.addPostFrameCallback((_) => origin.cover(false));
      binding.ensureVisualUpdate();
    }
    super.dispose();
  }

  double _progress(Animation<double> animation) {
    final value = animation.value.clamp(0.0, 1.0);
    if (_direct || reduced) return value;
    return animation.status == AnimationStatus.reverse
        ? 1 - Motion.exit.transform(1 - value)
        : Motion.emph.transform(value);
  }

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      super.canTransitionTo(nextRoute) ||
      (nextRoute is ModalRoute && nextRoute.delegatedTransition != null);

  Widget _parentTransition(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondary,
    bool allowSnapshotting,
    Widget? child,
  ) => _DefocusLayer(
    animation: secondary,
    progress: () => _progress(secondary),
    sigma: 12,
    scale: 0.94,
    shade: 0.30,
    allowSnapshotting: allowSnapshotting,
    reduced: reduced,
    modal: false,
    child: child!,
  );

  @override
  DelegatedTransitionBuilder get delegatedTransition => _parentTransition;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final transition = reduced
        ? FadeTransition(opacity: animation, child: child)
        : LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final screen = Offset.zero & size;
              return AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (context, child) {
                  final t = _progress(animation);
                  final fallback = _hasReturned || _direct;
                  final origin =
                      _source ??
                      Rect.fromCenter(
                        center: screen.center,
                        width: size.width * (fallback ? .96 : .15),
                        height: size.height * (fallback ? .96 : .10),
                      );
                  final window = Rect.lerp(origin, screen, t)!;
                  final curve = fallback && _source == null
                      ? t
                      : (t / .35).clamp(0.0, 1.0);
                  final sigma = 12 * (1 - t);
                  return Opacity(
                    opacity: curve,
                    child: ClipPath(
                      clipBehavior: t >= 1 ? Clip.none : Clip.antiAlias,
                      clipper: _FocusWindow(window, originRadius * (1 - t)),
                      child: ImageFiltered(
                        enabled: t < 1 && DepthEffects.blur(context),
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: sigma,
                          sigmaY: sigma,
                        ),
                        child: Transform.scale(
                          scale: ui.lerpDouble(fallback ? .96 : .94, 1, t),
                          child: child,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          );
    return Theme.of(context).platform == TargetPlatform.iOS ||
            Theme.of(context).platform == TargetPlatform.macOS
        ? _EdgeSwipeBack(route: this, child: transition)
        : transition;
  }

  @override
  void handleStartBackGesture({double progress = 0}) {
    _measureOrigin();
    _direct = true;
    super.handleStartBackGesture(progress: progress);
  }

  @override
  void handleCancelBackGesture() => _finishGesture(pop: false);

  @override
  void handleCommitBackGesture() => _finishGesture(pop: true);

  void _finishGesture({required bool pop, double velocity = 0}) {
    final nav = navigator;
    final driver = controller;
    if (nav == null || driver == null) return;
    if (!isCurrent) {
      _direct = false;
      nav.didStopUserGesture();
      return;
    }
    if (pop) nav.pop();
    if (driver.value == (pop ? 0 : 1)) {
      _direct = false;
      nav.didStopUserGesture();
      return;
    }
    final simulation = SpringSimulation(
      Motion.releaseSpring,
      driver.value,
      pop ? 0 : 1,
      velocity,
      snapToEnd: true,
    );
    (pop ? driver.animateBackWith(simulation) : driver.animateWith(simulation))
        .whenCompleteOrCancel(() {
          _direct = false;
          if (nav.mounted) nav.didStopUserGesture();
        });
  }
}

class _FocusWindow extends CustomClipper<Path> {
  const _FocusWindow(this.rect, this.radius);
  final Rect rect;
  final double radius;
  @override
  Path getClip(Size size) =>
      Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
  @override
  bool shouldReclip(_FocusWindow oldClipper) =>
      rect != oldClipper.rect || radius != oldClipper.radius;
}

class _EdgeSwipeBack extends StatelessWidget {
  const _EdgeSwipeBack({required this.route, required this.child});

  final FocusPullRoute<dynamic> route;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Stack(
      fit: StackFit.expand,
      children: [
        child,
        PositionedDirectional(
          start: 0,
          top: 0,
          bottom: 0,
          width: 26,
          child: _EdgeDrag(route: route, width: constraints.maxWidth),
        ),
      ],
    ),
  );
}

class _EdgeDrag extends StatefulWidget {
  const _EdgeDrag({required this.route, required this.width});
  final FocusPullRoute<dynamic> route;
  final double width;
  @override
  State<_EdgeDrag> createState() => _EdgeDragState();
}

class _EdgeDragState extends State<_EdgeDrag> {
  bool _tracking = false;

  void _end([double velocity = 0, bool cancelled = false]) {
    if (!_tracking) return;
    _tracking = false;
    final route = widget.route;
    route._finishGesture(
      pop:
          !cancelled && ((route.animation?.value ?? 1) < .65 || velocity > 900),
      velocity: -velocity / widget.width,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sign = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    return GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (_) {
        final route = widget.route;
        _tracking = route.popGestureEnabled && route.isCurrent;
        if (_tracking) route.handleStartBackGesture(progress: 1);
      },
      onHorizontalDragUpdate: (details) {
        if (!_tracking) return;
        final route = widget.route;
        final value =
            route.animation!.value - details.delta.dx * sign / widget.width;
        route.handleUpdateBackGestureProgress(progress: value.clamp(0.0, 1.0));
      },
      onHorizontalDragCancel: () => _end(0, true),
      onHorizontalDragEnd: (details) =>
          _end((details.primaryVelocity ?? 0) * sign),
    );
  }
}

/// The viewer keeps its photograph Hero; only its surrounding canvas uses
/// the focus pull. Drag progress blends into the route without restarting it.
class PhotoFocusRoute extends PageRouteBuilder<void> {
  PhotoFocusRoute({required bool reduced, required WidgetBuilder builder})
    : _reduced = reduced,
      super(
        opaque: false,
        transitionDuration: reduced ? Motion.reducedFade : Motion.enterShared,
        reverseTransitionDuration: reduced ? Motion.reducedFade : Motion.move,
        pageBuilder: (context, _, _) => builder(context),
        transitionsBuilder: (context, animation, _, child) => FadeTransition(
          opacity: animation.drive(
            CurveTween(curve: reduced ? Motion.linear : Motion.settle),
          ),
          child: child,
        ),
      );

  final bool _reduced;
  final drag = ValueNotifier<double>(0);

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      super.canTransitionTo(nextRoute) ||
      (nextRoute is ModalRoute && nextRoute.delegatedTransition != null);

  @override
  DelegatedTransitionBuilder get delegatedTransition => _parentTransition;

  Widget _parentTransition(
    BuildContext context,
    Animation<double> _,
    Animation<double> secondary,
    bool allowSnapshotting,
    Widget? child,
  ) => _DefocusLayer(
    animation: Listenable.merge([secondary, drag]),
    progress: () =>
        Motion.settle.transform(secondary.value.clamp(0.0, 1.0)) *
        (1 - drag.value),
    sigma: 12,
    scale: .94,
    shade: .30,
    allowSnapshotting: allowSnapshotting,
    reduced: _reduced,
    modal: false,
    child: child!,
  );

  @override
  void dispose() {
    drag.dispose();
    super.dispose();
  }
}

/// Snapshot only during a route pull; a modal may keep its noninteractive
/// parent frozen until it closes. The filter never samples a live scrolling
/// subtree, and there is no second blur on the modal surface.
class _DefocusLayer extends StatefulWidget {
  const _DefocusLayer({
    required this.animation,
    required this.progress,
    required this.sigma,
    required this.scale,
    required this.shade,
    required this.allowSnapshotting,
    required this.reduced,
    required this.modal,
    required this.child,
  });

  final Listenable animation;
  final double Function() progress;
  final double sigma;
  final double scale;
  final double shade;
  final bool allowSnapshotting;
  final bool reduced;
  final bool modal;
  final Widget child;

  @override
  State<_DefocusLayer> createState() => _DefocusLayerState();
}

class _DefocusLayerState extends State<_DefocusLayer> {
  final _snapshot = SnapshotController();

  @override
  void dispose() {
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.animation,
    child: widget.child,
    builder: (context, child) {
      final t = widget.progress();
      final shade = AppColors.scrimInk.withValues(alpha: widget.shade * t);
      final blur =
          !widget.reduced &&
          DepthEffects.blur(context) &&
          widget.allowSnapshotting &&
          t > 0 &&
          (widget.modal || t < 1);
      _snapshot.allowSnapshotting = blur;
      final sigma = widget.sigma * t;
      Widget layer = SnapshotWidget(
        controller: _snapshot,
        mode: SnapshotMode.permissive,
        autoresize: true,
        child: child,
      );
      if (!widget.reduced) {
        layer = Transform.scale(
          scale: ui.lerpDouble(1, widget.scale, t),
          child: ImageFiltered(
            enabled: blur,
            imageFilter: ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
            child: layer,
          ),
        );
      }
      return ColorFiltered(
        colorFilter: ColorFilter.mode(shade, BlendMode.srcATop),
        child: layer,
      );
    },
  );
}

DelegatedTransitionBuilder modalDefocus({
  required bool stacked,
  required bool reduced,
}) =>
    (context, _, secondary, allowSnapshotting, child) => _DefocusLayer(
      animation: secondary,
      progress: () {
        final value = secondary.value.clamp(0.0, 1.0);
        if (reduced) return value;
        return secondary.status == AnimationStatus.reverse
            ? 1 - Motion.exit.transform(1 - value)
            : Motion.settle.transform(value);
      },
      sigma: stacked ? 8 : 16,
      scale: stacked ? .96 : (DepthEffects.blur(context) ? 1 : .98),
      // The dismissible barrier supplies the 40% dim, even where the
      // underlying route cannot accept a delegated transition.
      shade: 0,
      allowSnapshotting: allowSnapshotting,
      reduced: reduced,
      modal: true,
      child: child!,
    );
