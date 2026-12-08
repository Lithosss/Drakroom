import '../../app/app_glyphs.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../app/app_theme.dart';
import '../../app/motion.dart';
import '../../app/routes.dart';
import '../../core/exif/exif.dart';
import '../../core/exif/exif_summary.dart';
import '../../core/images/photo_image.dart';
import '../../core/images/thumb_image.dart';
import '../../state/album_photo.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../connect/frosted_poster_text.dart';
import '../connect/poster_tint.dart';
import 'download_flow.dart';
import 'preview_geometry.dart';
import '../../state/download_task.dart';

part 'preview_sheets.dart';

/// Height of the row holding the close button, the counter and the download.
const double _kBarHeight = 64;

/// How far the top scrim keeps fading below the bar. The scrim is a plain
/// dark ramp now (no blur): it only has to keep the buttons readable.
const double _kBarFade = 16;

/// A drag this long (or a fling) dismisses the viewer.
const double _kDismissDistance = 110;

/// Drag distance over which the backdrop and the chrome fade out.
const double _kDismissTravel = 320;

/// A page has to rest this long before its original is requested, so swiping
/// through ten photos does not start ten multi-megabyte transfers on the
/// camera's small HTTP server.
const Duration _kSettleDelay = Duration(milliseconds: 280);

const double _kDoubleTapScale = 2.5;

/// A 24MP frame reaches 1:1 on a phone at roughly 5x.
const double _kMaxScale = 6;

/// Typography split, kept on purpose and matching the poster: the date and
/// the lens under it are the display lines and use the poster's serif, with
/// the same frosted, photo-derived fill; every readout, counter and status
/// chip is the sans, so function text never competes with them. The date is
/// the album heading's size (34), not the poster's 58, because the photo,
/// not the caption, owns this screen; the lens keeps the poster's
/// date-to-lens proportion at roughly half the date.
const double _kDateSize = 26;
const double _kDateHeight = _kDateSize * 1.08;
const double _kLensSize = 15;
const double _kLensHeight = _kLensSize * 1.18;
const double _kDateLensGap = 3;
const double _kInfoSize = 12;
const double _kInfoGap = 4;
const double _kFilmstripHeight = 44;
const double _kFilmstripGap = 10;
const double _kActionBarHeight = 48;
const double _kDockBottom = 12;
const double _kCaptionDockGap = 10;

double _bottomDockHeight(int count) =>
    _kActionBarHeight +
    (count > 1 ? _kFilmstripHeight + _kFilmstripGap : 0) +
    _kDockBottom;

/// Gradient lead above the caption's first line.
const double _kCaptionLead = 26;

/// The caption's scrim fades in over this many logical pixels of overlap
/// between the photograph and the caption text.
const double _kScrimRamp = 56;

/// Aspect ratios within this fraction of each other are treated as the same
/// frame, so the thumbnail and the original share one rectangle.
const double _kAspectTolerance = 0.02;

const List<String> _kWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// Full-screen viewer for the camera's photographs.
///
/// The photo fills the screen and the chrome floats on it. The cached
/// thumbnail is shown at once, then the camera's large JPEG fades in over it,
/// so opening a photo never starts on a black screen or waits for the
/// original. A zoom gesture asks for the original in the background and swaps
/// it in when it arrives. Swipe sideways for the neighbouring photos, drag
/// down to close, double-tap or pinch to zoom, tap to hide the chrome.
class PhotoPreviewPage extends StatefulWidget {
  const PhotoPreviewPage({
    super.key,
    required this.photos,
    required this.controller,
    this.initialIndex = 0,
    this.onBeforeClose,
    this.heroPrefix = 'album-photo',
  }) : assert(photos.length > 0);

  /// The run of photos the viewer pages through, in display order.
  final List<AlbumPhoto> photos;
  final int initialIndex;
  final CameraController controller;
  final Future<void> Function(String photoId)? onBeforeClose;

  /// Hero tag namespace of the page that opened the viewer, so the photo
  /// flies back to the exact frame it came from: `album-photo` for the grid,
  /// `poster-photo` for the connect tab's poster (both tabs stay mounted, so
  /// they cannot share one tag).
  final String heroPrefix;

  /// The viewer's route. It is not opaque: dragging the photo down reveals
  /// the page it was opened from, and the route fades instead of sliding.
  static Route<void> route({
    required BuildContext context,
    required CameraController controller,
    required List<AlbumPhoto> photos,
    int initialIndex = 0,
    Future<void> Function(String photoId)? onBeforeClose,
    String heroPrefix = 'album-photo',
  }) => PhotoFocusRoute(
    reduced: Motion.reduced(context),
    builder: (_) => ScaffoldMessenger(
      child: PhotoPreviewPage(
        controller: controller,
        photos: photos,
        initialIndex: initialIndex,
        onBeforeClose: onBeforeClose,
        heroPrefix: heroPrefix,
      ),
    ),
  );

  @override
  State<PhotoPreviewPage> createState() => _PhotoPreviewPageState();
}

class _PhotoPreviewPageState extends State<PhotoPreviewPage>
    with TickerProviderStateMixin {
  /// A snapshot: the album replaces its list while it keeps loading, and the
  /// viewer must not have pages move under the reader's finger.
  late final List<AlbumPhoto> _photos = List.unmodifiable(widget.photos);
  late int _index = widget.initialIndex.clamp(0, _photos.length - 1).toInt();
  late final PageController _pager = PageController(initialPage: _index);

  /// The page allowed to load its original; trails [_index] by
  /// [_kSettleDelay].
  late int _settledIndex = _index;
  Timer? _settleTimer;

  /// Photos whose transfer was seen running while the viewer was open, so
  /// the success toast (§4.2 Viewer) fires only for a download finished here.
  final Set<String> _watching = {};

  void _onDownloadsChanged() {
    if (!mounted) return;
    final id = _photos[_index].id;
    final task = widget.controller.taskFor(id);
    if (task == null) return;
    if (task.status.isActive) {
      _watching.add(id);
    } else if (task.status == DownloadStatus.completed &&
        _watching.remove(id)) {
      showAppSnack(context, '已下载并保存到系统相册', type: AppSnackType.success);
    }
  }

  bool _chrome = true;
  bool _chromeBeforeZoom = true;
  bool _zoomed = false;
  bool _closing = false;
  bool _allowPop = false;
  bool _overlayOpen = false;
  SystemUiMode? _uiMode;
  final Map<int, GlobalKey<_PreviewPhotoState>> _pageKeys = {};
  bool get _chromeVisible => _chrome;
  _PreviewPhotoState? get _current => _pageKeys[_index]?.currentState;

  void _syncSystemUi() {
    if (!mounted || _closing) return;
    final mode = !_chromeVisible && !_overlayOpen
        ? SystemUiMode.immersiveSticky
        : SystemUiMode.edgeToEdge;
    if (_uiMode == mode) return;
    _uiMode = mode;
    unawaited(SystemChrome.setEnabledSystemUIMode(mode));
  }

  void _onZoomChanged(bool zoomed) {
    if (zoomed == _zoomed) return;
    setState(() {
      if (zoomed) {
        _chromeBeforeZoom = _chrome;
        _chrome = false;
      } else {
        _chrome = _chromeBeforeZoom;
      }
      _zoomed = zoomed;
    });
    _syncSystemUi();
  }

  void _goTo(int index) {
    if (_closing ||
        !_pager.hasClients ||
        index < 0 ||
        index >= _photos.length ||
        index == _index) {
      return;
    }
    _current?._resetZoom();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pager.jumpToPage(index);
    } else {
      unawaited(
        _pager.animateToPage(
          index,
          duration: Motion.base,
          curve: Motion.settle,
        ),
      );
    }
  }

  Future<void> _showOverlay(Future<void> Function() show) async {
    if (_overlayOpen || _closing) return;
    _overlayOpen = true;
    _syncSystemUi();
    try {
      await show();
    } finally {
      _overlayOpen = false;
      if (mounted) _syncSystemUi();
    }
  }

  void _showInfo() => unawaited(
    _showOverlay(() async {
      await _current?._showInfo();
    }),
  );
  void _showPicker() => unawaited(
    _showOverlay(() async {
      final selected = await showAppSheet<int>(
        context,
        child: _PhotoPicker(photos: _photos, index: _index),
      );
      if (mounted && selected != null) _goTo(selected);
    }),
  );

  void _toggleSelect() {
    final photo = _photos[_index];
    HapticFeedback.selectionClick();
    widget.controller.togglePhotoSelection(photo);
  }

  void _download() => unawaited(
    _showOverlay(() async {
      if (widget.controller.selectedCount > 0) {
        await startPhotoDownloadFlow(
          context,
          widget.controller,
          widget.controller.selectedPhotos,
        );
        return;
      }
      final photo = _photos[_index];
      final task = widget.controller.taskFor(photo.id);
      if (photo.importResFor(widget.controller.settings) == null) {
        showAppSnack(context, '这张照片没有可用的下载地址，请刷新相册后重试。');
      } else if (task?.status.isActive == true) {
        showAppSnack(context, '这张照片正在下载，请在下载页查看进度。');
      } else if (task?.status == DownloadStatus.completed ||
          widget.controller.downloadFor(photo.id) != null) {
        showAppSnack(context, '这张照片已下载并保存到系统相册。');
      } else {
        await startPhotoDownloadFlow(context, widget.controller, [photo]);
      }
    }),
  );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _close();
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _goTo(_index - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _goTo(_index + 1);
    } else if (key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.numpadAdd) {
      _current?._stepZoom(1.25);
    } else if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      _current?._stepZoom(0.8);
    } else if (key == LogicalKeyboardKey.digit0) {
      _current?._resetZoom();
    } else if (key == LogicalKeyboardKey.keyI ||
        key == LogicalKeyboardKey.arrowUp) {
      _showInfo();
    } else if (key == LogicalKeyboardKey.keyG) {
      _showPicker();
    } else if (key == LogicalKeyboardKey.space) {
      _toggleChrome();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Each page keeps its own field colour, so a swipe can blend the two
  /// neighbours' tones instead of snapping to the new page's. [_tintFrom] is
  /// where a page's colour was when its latest sample arrived; [_tintTo] is
  /// where it is heading; [_tintFade] runs between the two.
  final Map<int, Color> _tintFrom = {};
  final Map<int, Color> _tintTo = {};
  late final AnimationController _tintFade = AnimationController(
    vsync: this,
    duration: Motion.move,
  );

  /// Real displayed aspect (width / height) of each page's picture, reported
  /// by the page once its thumbnail has decoded. DLNA's resolution string is
  /// not used: it may be the sensor's, before EXIF rotation.
  final Map<int, double> _aspects = {};

  /// The pager's fractional page, so the background can blend while swiping.
  late final ValueNotifier<double> _position = ValueNotifier<double>(
    _index.toDouble(),
  );

  /// The colour page [i] is showing right now, mid-fade included.
  Color _tintOf(int i) {
    final to = _tintTo[i];
    if (to == null) return AppColors.canvas;
    final from = _tintFrom[i] ?? to;
    if (from == to) return to;
    final t = Motion.swap.transform(_tintFade.value);
    return Color.lerp(from, to, t)!;
  }

  /// The background colour for a pager position, blending the two pages the
  /// swipe is between.
  Color _fieldAt(double position) {
    final lower = position.floor().clamp(0, _photos.length - 1).toInt();
    final upper = position.ceil().clamp(0, _photos.length - 1).toInt();
    final a = _tintOf(lower);
    if (lower == upper) return a;
    return Color.lerp(a, _tintOf(upper), position - lower)!;
  }

  @override
  void initState() {
    super.initState();
    _syncTint();
    widget.controller.addListener(_onDownloadsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSystemUi());
  }

  /// Reuse the poster's cached edge sample. No original-image request is
  /// needed to let the letterbox and caption continue the photograph's tone.
  /// The neighbours are sampled too, so their colour is ready before the
  /// swipe reaches them.
  void _syncTint() {
    for (final i in {
      _index,
      if (_index > 0) _index - 1,
      if (_index < _photos.length - 1) _index + 1,
    }) {
      _resolveTint(i);
    }
  }

  void _resolveTint(int i) {
    final photo = _photos[i];
    final preview = photo.preview;
    if (preview == null) {
      _tintTo.putIfAbsent(i, () => AppColors.canvas);
      return;
    }
    final key = '${photo.id}|${preview.profile}';
    final cached = PosterTint.peek(key);
    if (cached != null) {
      // Already measured: no fade, the colour is simply right.
      final color = PosterTint.fieldColor(cached);
      _tintTo[i] = color;
      _tintFrom[i] = color;
      return;
    }
    _tintTo.putIfAbsent(i, () => AppColors.canvas);
    _tintFrom.putIfAbsent(i, () => AppColors.canvas);
    PosterTint.resolve(
      key,
      thumbImageFor(id: photo.id, profile: preview.profile, url: preview.url),
    ).then((sample) {
      if (!mounted || sample == null) return;
      _retarget(i, PosterTint.fieldColor(sample));
    });
  }

  /// Starts a fade of page [i] to [color]. Every page freezes at the colour it
  /// shows now first, because they all share one controller.
  void _retarget(int i, Color color) {
    if (_tintTo[i] == color) return;
    for (final k in _tintTo.keys.toList()) {
      _tintFrom[k] = _tintOf(k);
    }
    _tintTo[i] = color;
    if (MediaQuery.disableAnimationsOf(context)) {
      _tintFrom[i] = color;
      setState(() {});
      return;
    }
    _tintFade.forward(from: 0);
    setState(() {});
  }

  void _onAspect(int i, double aspect) {
    final known = _aspects[i];
    if (known != null && (known - aspect).abs() < 0.001) return;
    setState(() => _aspects[i] = aspect);
  }

  /// Fingers currently on the photo. A second one means a pinch, which must
  /// never read as a dismiss drag.
  int _pointers = 0;
  double _dragDy = 0;
  double _dragDx = 0;
  late final AnimationController _snapY = AnimationController.unbounded(
    vsync: this,
  )..addListener(() => _setDrag(y: _snapY.value));
  late final AnimationController _snapX = AnimationController.unbounded(
    vsync: this,
  )..addListener(() => _setDrag(x: _snapX.value));

  @override
  void dispose() {
    widget.controller.removeListener(_onDownloadsChanged);
    _settleTimer?.cancel();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    _snapX.dispose();
    _snapY.dispose();
    _tintFade.dispose();
    _position.dispose();
    _pager.dispose();
    super.dispose();
  }

  void _setDrag({double? x, double? y}) {
    setState(() {
      _dragDx = x ?? _dragDx;
      _dragDy = y ?? _dragDy;
    });
    if (y != null) {
      final route = ModalRoute.of(context);
      if (route is PhotoFocusRoute) {
        route.drag.value = (_dragDy / _kDismissTravel).clamp(0.0, 1.0);
      }
    }
  }

  void _onPageChanged(int index) {
    setState(() {
      _index = index;
      if (_zoomed) {
        _zoomed = false;
        _chrome = _chromeBeforeZoom;
      }
      _syncTint();
    });
    _settleTimer?.cancel();
    _syncSystemUi();
    _settleTimer = Timer(_kSettleDelay, () {
      if (!mounted) return;
      setState(() => _settledIndex = index);
    });
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    _syncSystemUi();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    try {
      await widget.onBeforeClose?.call(_photos[_index].id);
    } catch (_) {
      /* A stale grid must not trap the reader. */
    }
    if (!mounted) return;
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    // The grid callback already waits for the destination's layout. Do not
    // wait for a platform-channel response before permitting navigation.
    _allowPop = true;
    Navigator.of(context).pop();
  }

  void _onDragStart(DragStartDetails details) {
    _snapX.stop();
    _snapY.stop();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_pointers > 1) return;
    _setDrag(y: _dragDy + details.delta.dy);
  }

  void _onDragEnd(DragEndDetails details) {
    if (_dragDy < -60) {
      _settleDrag();
      _showInfo();
      return;
    }
    final velocity = details.primaryVelocity ?? 0;
    if (_dragDy > _kDismissDistance || (velocity > 900 && _dragDy > 24)) {
      _close();
      return;
    }
    _settleDrag(velocity);
  }

  void _settleDrag([double velocity = 0]) {
    if (_dragDy == 0 && _dragDx == 0) return;
    if (Motion.reduced(context)) {
      _setDrag(x: 0, y: 0);
      return;
    }
    _snapY.animateWith(
      SpringSimulation(
        Motion.releaseSpring,
        _dragDy,
        0,
        velocity,
        snapToEnd: true,
      ),
    );
    _snapX.animateWith(
      SpringSimulation(Motion.releaseSpring, _dragDx, 0, 0, snapToEnd: true),
    );
  }

  /// The dismiss drag is offered only to one finger on an unzoomed photo.
  /// Dropping the callbacks removes the recogniser, so a second finger takes
  /// it out of the arena and the pinch cannot lose to it.
  bool get _dragEnabled => !_zoomed && _pointers < 2;

  void _onPointerDown(PointerDownEvent event) {
    final wasEnabled = _dragEnabled;
    _pointers += 1;
    if (_pointers > 1) _settleDrag();
    if (wasEnabled != _dragEnabled) setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_dragEnabled && _dragDy > 0) setState(() => _dragDx += event.delta.dx);
  }

  void _onPointerEnd(PointerEvent event) {
    final wasEnabled = _dragEnabled;
    _pointers = math.max(0, _pointers - 1);
    if (wasEnabled != _dragEnabled) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final drag = (_dragDy.abs() / _kDismissTravel).clamp(0.0, 1.0);
    final photoRadius = AppRadius.sm * drag;
    // The chrome leaves well before the photo does.
    final dragFade = (1 - drag * 2.5).clamp(0.0, 1.0);
    final photo = _photos[_index];
    final fade = media.disableAnimations ? Duration.zero : Motion.fast;

    final body = Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerEnd,
          onPointerCancel: _onPointerEnd,
          child: GestureDetector(
            // A zoomed photo pans and two fingers pinch: the drag
            // callbacks go away so the recogniser leaves the arena.
            onVerticalDragStart: _dragEnabled ? _onDragStart : null,
            onVerticalDragUpdate: _dragEnabled ? _onDragUpdate : null,
            onVerticalDragEnd: _dragEnabled ? _onDragEnd : null,
            onVerticalDragCancel: _dragEnabled ? _settleDrag : null,
            child: Transform.translate(
              offset: Offset(_dragDx, math.max(0, _dragDy)),
              child: Transform.scale(
                scale: 1 - drag * 0.12,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (note) {
                    final metrics = note.metrics;
                    if (note.depth == 0 && metrics is PageMetrics) {
                      _position.value = metrics.page ?? _index.toDouble();
                    }
                    return false;
                  },
                  child: PageView.builder(
                    key: const ValueKey('photo-preview-pages'),
                    controller: _pager,
                    physics: _zoomed || _pointers >= 2
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    itemCount: _photos.length,
                    onPageChanged: _onPageChanged,
                    itemBuilder: (context, i) => _PreviewPhoto(
                      key: _pageKeys.putIfAbsent(
                        i,
                        () => GlobalKey<_PreviewPhotoState>(
                          debugLabel: 'preview-photo-${_photos[i].id}',
                        ),
                      ),
                      entrance: i == widget.initialIndex,
                      photo: _photos[i],
                      controller: widget.controller,
                      heroPrefix: widget.heroPrefix,
                      position: i + 1,
                      total: _photos.length,
                      loadOriginal: i == _settledIndex,
                      active: i == _index,
                      photoRadius: photoRadius,
                      chromeVisible: _chromeVisible,
                      chromeFade: dragFade,
                      fadeDuration: fade,
                      tintListenable: _tintFade,
                      fieldColor: () => _tintOf(i),
                      onTap: _toggleChrome,
                      onClose: _close,
                      onPrevious: i > 0 ? () => _goTo(i - 1) : null,
                      onNext: i < _photos.length - 1
                          ? () => _goTo(i + 1)
                          : null,
                      onInfo: _showInfo,
                      onPicker: _showPicker,
                      onAspect: (aspect) => _onAspect(i, aspect),
                      onZoomChanged: (zoomed) {
                        if (i != _index || zoomed == _zoomed) return;
                        _onZoomChanged(zoomed);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: IgnorePointer(
            ignoring: !_chromeVisible || _dragDy != 0,
            child: Opacity(
              opacity: dragFade,
              child: AnimatedOpacity(
                opacity: _chromeVisible ? 1 : 0,
                duration: fade,
                // The chrome arrives after the photo has flown in (§5.4):
                // the bar 160 ms into the open, dropping from 8 dp above.
                child: Rise(
                  delay: const Duration(milliseconds: 160),
                  offset: const Offset(0, -8),
                  child: _TopBar(
                    index: _index,
                    count: _photos.length,
                    scrim: !_zoomed,
                    onClose: _close,
                    onInfo: _showInfo,
                    onPicker: _showPicker,
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            ignoring: !_chromeVisible || _dragDy != 0,
            child: Opacity(
              opacity: dragFade,
              child: AnimatedOpacity(
                opacity: _chromeVisible ? 1 : 0,
                duration: fade,
                child: Rise(
                  delay: const Duration(milliseconds: 180),
                  offset: const Offset(0, 10),
                  child: ListenableBuilder(
                    listenable: widget.controller,
                    builder: (context, _) => _BottomDock(
                      photos: _photos,
                      index: _index,
                      controller: widget.controller,
                      canDownload:
                          photo.importResFor(widget.controller.settings) !=
                          null,
                      downloadStatus: widget.controller
                          .taskFor(photo.id)
                          ?.status,
                      downloadProgress: widget.controller
                          .taskFor(photo.id)
                          ?.progress,
                      downloaded:
                          widget.controller.downloadFor(photo.id) != null,
                      onSelectPage: _goTo,
                      onToggleSelect: _toggleSelect,
                      onDownload: _download,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    // The background and the system bar follow the pager's fractional
    // position, so a swipe blends the two pages' tones instead of snapping.
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: AnimatedBuilder(
          animation: Listenable.merge([_position, _tintFade]),
          child: body,
          builder: (context, child) {
            final field = _fieldAt(_position.value);
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: field,
                systemNavigationBarIconBrightness: Brightness.light,
              ),
              child: Scaffold(
                key: const ValueKey('photo-preview'),
                backgroundColor: field.withValues(alpha: 1 - drag * 0.85),
                body: child,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Minimal top bar over the photo: close, counter (tap for quick grid), info.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.index,
    required this.count,
    required this.scrim,
    required this.onClose,
    required this.onInfo,
    required this.onPicker,
  });

  final int index;
  final int count;

  /// Whether the dark ramp is drawn under the bar. A zoomed photo is being
  /// inspected, so the ramp steps aside and only the buttons' own discs stay.
  final bool scrim;
  final VoidCallback onClose;
  final VoidCallback onInfo;
  final VoidCallback onPicker;

  // A borderless translucent disc, like the poster's on-photo actions. It
  // carries the contrast by itself, which is why the bar needs no blur.
  static const Color _buttonFill = AppColors.glass;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final fade = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Motion.fast;
    return SizedBox(
      height: top + _kBarHeight + _kBarFade,
      child: Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: scrim ? 1 : 0,
              duration: fade,
              child: const _TopScrim(),
            ),
          ),
          Positioned(
            top: top,
            left: AppSizes.pageHorizontalPadding,
            right: AppSizes.pageHorizontalPadding,
            height: _kBarHeight,
            child: Row(
              children: [
                CircleIconButton(
                  icon: AppGlyph.close,
                  tooltip: '关闭预览',
                  onPressed: onClose,
                  size: AppSizes.headerActionSize,
                  foregroundColor: AppColors.ink,
                  backgroundColor: _buttonFill,
                ),
                Expanded(
                  child: count > 1
                      ? Center(
                          child: GestureDetector(
                            onTap: onPicker,
                            onLongPress: onPicker,
                            child: Semantics(
                              button: true,
                              onTap: onPicker,
                              label: '快速选择照片',
                              child: _Counter(index: index, count: count),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                CircleIconButton(
                  icon: AppGlyph.info,
                  tooltip: '照片信息',
                  onPressed: onInfo,
                  size: AppSizes.headerActionSize,
                  foregroundColor: AppColors.ink,
                  backgroundColor: _buttonFill,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _DownloadGlyphState { idle, running, done, failed }

/// The viewer's download glyph. The ring follows the transfer's own
/// progress, while each status crossfades at a fixed size.
class _DownloadGlyph extends StatelessWidget {
  const _DownloadGlyph({
    required this.state,
    required this.progress,
    required this.idleColor,
  });

  final _DownloadGlyphState state;
  final double? progress;
  final Color idleColor;

  @override
  Widget build(BuildContext context) {
    final Widget child = switch (state) {
      _DownloadGlyphState.idle => GlyphIcon(
        AppGlyph.download,
        key: const ValueKey('idle'),
        size: 20,
        color: idleColor,
      ),
      _DownloadGlyphState.running => ProgressRing(
        key: const ValueKey('running'),
        value: progress,
        size: 20,
        stroke: 2,
      ),
      _DownloadGlyphState.done => const GlyphIcon(
        AppGlyph.check,
        key: ValueKey('done'),
        size: 20,
        color: AppColors.live,
      ),
      _DownloadGlyphState.failed => const GlyphIcon(
        AppGlyph.retry,
        key: ValueKey('failed'),
        size: 20,
        color: AppColors.danger,
      ),
    };
    final reduced = Motion.reduced(context);
    return SizedBox.square(
      dimension: 20,
      child: AnimatedSwitcher(
        duration: Motion.of(context, Motion.base),
        switchInCurve: Motion.swap,
        switchOutCurve: Motion.swap,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: reduced
              ? child
              : ScaleTransition(
                  scale: Tween(begin: 0.82, end: 1.0).animate(animation),
                  child: child,
                ),
        ),
        child: child,
      ),
    );
  }
}

/// "3 / 24" sitting on the bar itself, without a pill: no fill means it does
/// not read as a third button next to close and download. The bar's scrim
/// carries most of the contrast, and a soft drop shadow keeps the digits
/// readable when the photo behind them is bright. The current position is
/// bright, the total quiet.
class _Counter extends StatelessWidget {
  const _Counter({required this.index, required this.count});

  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      excludeSemantics: true,
      label: '第 ${index + 1} 张，共 $count 张',
      child: Container(
        key: const ValueKey('photo-preview-counter'),
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '${index + 1}',
                style: const TextStyle(color: AppColors.ink),
              ),
              const TextSpan(
                text: ' / ',
                style: TextStyle(color: Color(0x80FFFFFF)),
              ),
              TextSpan(
                text: '$count',
                style: const TextStyle(color: Color(0xB3FFFFFF)),
              ),
            ],
          ),
          maxLines: 1,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.2,
            letterSpacing: 0.3,
            fontFeatures: [FontFeature.tabularFigures()],
            // No fill behind the digits, so they carry their own edge.
            shadows: [Shadow(color: Color(0x73000000), blurRadius: 10)],
          ),
        ),
      ),
    );
  }
}

/// A plain dark ramp under the bar. The blur it used to carry made the top of
/// every portrait photo permanently soft; the buttons' own discs already
/// supply the contrast, so this only has to settle bright skies.
class _TopScrim extends StatelessWidget {
  const _TopScrim();

  @override
  Widget build(BuildContext context) {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x66000000),
            Color(0x38000000),
            Color(0x12000000),
            Color(0x00000000),
          ],
          stops: [0, 0.45, 0.8, 1],
        ),
      ),
    );
  }
}

/// State of the current viewing image, fast pass or original upgrade.
enum _ImagePhase {
  /// Waiting for the page to settle before asking the camera.
  waiting,
  loading,
  loaded,
  failed,

  /// The camera listed no viewable resource for this photo.
  unavailable,
}

/// One page of the viewer: the zoomable photo and its caption.
class _PreviewPhoto extends StatefulWidget {
  const _PreviewPhoto({
    super.key,
    required this.photo,
    required this.controller,
    required this.heroPrefix,
    required this.position,
    required this.total,
    required this.loadOriginal,
    required this.active,
    required this.photoRadius,
    required this.chromeVisible,
    required this.chromeFade,
    required this.fadeDuration,
    required this.tintListenable,
    required this.fieldColor,
    required this.onTap,
    required this.onAspect,
    required this.onZoomChanged,
    required this.onClose,
    required this.onPrevious,
    required this.onNext,
    required this.onInfo,
    required this.onPicker,
    this.entrance = false,
  });

  final AlbumPhoto photo;
  final CameraController controller;
  final String heroPrefix;
  final int position;
  final int total;

  /// Whether this page may start its viewing pass. Turning it off later does
  /// not cancel a transfer that already started.
  final bool loadOriginal;

  /// The page the reader is on. Its neighbours are built too, but only this
  /// one pays for the caption's blur.
  final bool active;

  /// Radius applied to the fitted photo while the viewer is being dragged.
  final double photoRadius;

  final bool chromeVisible;

  /// Extra fade applied while the viewer is being dragged away.
  final double chromeFade;
  final Duration fadeDuration;

  /// Ticks while this page's field colour is fading to a fresh sample.
  final Listenable tintListenable;
  final Color Function() fieldColor;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onInfo;
  final VoidCallback onPicker;

  /// The page the viewer opened on: its caption plays the chrome entrance.
  final bool entrance;

  /// The displayed picture's width / height, once known.
  final ValueChanged<double> onAspect;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_PreviewPhoto> createState() => _PreviewPhotoState();
}

class _PreviewPhotoState extends State<_PreviewPhoto>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoom = AnimationController(
    vsync: this,
    duration: Motion.base,
  )..addListener(_tickZoom);
  Animation<Matrix4>? _zoomTween;
  static const Duration _kDoubleTapWindow = Duration(milliseconds: 220);
  Offset _doubleTapAt = Offset.zero;
  Offset _pointerDownAt = Offset.zero;
  Duration? _lastTap;
  Duration _eventTime = Duration.zero;
  Timer? _singleTapTimer;
  Size _viewport = Size.zero;
  final Set<int> _touches = {};
  double _edgeTravel = 0;
  int _edgeDirection = 0;
  bool _pinched = false;

  void _cancelSingleTap() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
  }

  void _tapUp(TapUpDetails details) {
    final now = _eventTime;
    final elapsed = _lastTap == null ? null : now - _lastTap!;
    if (elapsed != null &&
        elapsed >= const Duration(milliseconds: 40) &&
        elapsed <= const Duration(milliseconds: 300) &&
        (details.localPosition - _doubleTapAt).distance <= 40) {
      _cancelSingleTap();
      _lastTap = null;
      _doubleTapAt = details.localPosition;
      _onDoubleTap();
    } else {
      _lastTap = now;
      _doubleTapAt = details.localPosition;
      _cancelSingleTap();
      _singleTapTimer = Timer(_kDoubleTapWindow, () {
        _singleTapTimer = null;
        if (mounted) widget.onTap();
      });
    }
  }

  double get _nativeScale {
    final image = _image?.image;
    if (image == null) return _kDoubleTapScale;
    return previewNativeScale(
      Size(image.width.toDouble(), image.height.toDouble()),
      _viewport,
      MediaQuery.devicePixelRatioOf(context),
    );
  }

  double get _maximumScale => math.max(_kMaxScale, _nativeScale);
  void _animateTransform(Matrix4 target) {
    _zoom.stop();
    if (MediaQuery.disableAnimationsOf(context)) {
      _transform.value = target;
      return;
    }
    _zoomTween = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).animate(CurvedAnimation(parent: _zoom, curve: Motion.settle));
    _zoom.forward(from: 0);
  }

  void _resetZoom() => _animateTransform(Matrix4.identity());

  void _stepZoom(double factor, [Offset? point]) {
    if (_viewport.isEmpty) return;
    final currentScale = _transform.value.getMaxScaleOnAxis();
    final scale = (currentScale * factor).clamp(1.0, _maximumScale);
    if (scale > currentScale + 0.01) _requestOriginal();
    _animateTransform(
      previewZoomAt(
        _transform.value,
        _viewport,
        point ?? _viewport.center(Offset.zero),
        scale,
        aspect: _frameAspect,
      ),
    );
  }

  void _pointerDown(PointerDownEvent event) {
    _eventTime = event.timeStamp;
    _touches.add(event.pointer);
    if (_touches.length == 1) {
      _pointerDownAt = event.position;
      _edgeTravel = 0;
      _edgeDirection = 0;
      _pinched = false;
    }
    if (_touches.length > 1) {
      _pinched = true;
      _edgeTravel = 0;
      _lastTap = null;
      _cancelSingleTap();
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if ((event.position - _pointerDownAt).distance > 12) {
      _lastTap = null;
      _cancelSingleTap();
    }
    if (!_zoomed || !widget.active || _touches.length != 1 || _pinched) return;
    if (event.delta.dx.abs() <= event.delta.dy.abs() * 1.8) {
      _edgeTravel = 0;
      return;
    }
    final edge = previewOutwardEdge(
      _transform.value,
      _viewport,
      event.delta.dx,
      aspect: _frameAspect,
    );
    if (edge == 0) {
      _edgeTravel = 0;
      _edgeDirection = 0;
      return;
    }
    if (edge != _edgeDirection) _edgeTravel = 0;
    _edgeDirection = edge;
    _edgeTravel += event.delta.dx.abs();
  }

  void _pointerEnd(PointerEvent event) {
    _eventTime = event.timeStamp;
    _touches.remove(event.pointer);
    if (event is PointerUpEvent &&
        _touches.isEmpty &&
        !_pinched &&
        _edgeTravel >= 110) {
      (_edgeDirection < 0 ? widget.onNext : widget.onPrevious)?.call();
    }
    if (_touches.isEmpty) _edgeTravel = 0;
  }

  void _pointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !widget.active) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      final scroll = event as PointerScrollEvent;
      if (scroll.scrollDelta.dy < 0) _requestOriginal();
      _stepZoom(math.exp(-scroll.scrollDelta.dy / 300), scroll.localPosition);
    });
  }

  Future<void> _showInfo() async {
    await showAppSheet<void>(
      context,
      child: _PhotoInfo(photo: widget.photo, controller: widget.controller),
    );
  }

  bool _zoomed = false;

  ImageStream? _stream;
  ImageStreamListener? _listener;

  /// The sharpest picture decoded so far. The first pass is a large JPEG
  /// (`JPEG_LRG` on Sony) and a zoom gesture may replace it with the original.
  ImageInfo? _image;
  _ImagePhase _phase = _ImagePhase.waiting;
  double? _progress;

  /// Whether the fast viewing pass has been started.
  bool _viewStarted = false;

  /// True when the camera exposed no medium JPEG and the first pass already
  /// had to use the original.
  bool _viewIsOriginal = false;

  /// The displayed image is the camera original, not the large preview.
  bool _showingOriginal = false;

  /// The current stream is the original (rather than the viewing pass).
  bool _loadingOriginal = false;

  /// The reader zoomed, so the original should follow the viewing pass.
  bool _originalRequested = false;
  bool _originalFailed = false;
  bool _originalUnavailable = false;

  /// The thumbnail could not be drawn either, so "showing the preview" would
  /// be a lie when the larger image fails too.
  bool _previewFailed = false;

  /// The thumbnail's and the displayed image's width / height. Both are laid
  /// out in ONE rectangle (see [_frameAspect]), so the cross-fade never jumps
  /// even if the thumbnail was cropped or rotated differently.
  double? _thumbAspect;
  double? _imageAspect;
  ImageStream? _thumbStream;
  ImageStreamListener? _thumbListener;

  /// The rectangle both pictures share: the displayed image's once it has
  /// decoded and truly differs from the thumbnail, otherwise the thumbnail's.
  double? get _frameAspect {
    final thumb = _thumbAspect;
    final image = _imageAspect;
    if (image == null) return thumb;
    if (thumb == null) return image;
    return (image - thumb).abs() / thumb > _kAspectTolerance ? image : thumb;
  }

  void _reportAspect() {
    final aspect = _frameAspect;
    if (aspect != null) widget.onAspect(aspect);
  }

  /// Reads the cached thumbnail's size without drawing it a second time.
  void _watchThumb() {
    final preview = widget.photo.preview;
    if (preview == null || _thumbStream != null) return;
    final stream = thumbImageFor(
      id: widget.photo.id,
      profile: preview.profile,
      url: preview.url,
    ).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, synchronousCall) {
      try {
        final height = info.image.height;
        if (height > 0 && mounted) {
          setState(() => _thumbAspect = info.image.width / height);
          if (synchronousCall) {
            // A warm cache calls back while the pager is building this child.
            // Reporting to the parent here would mark it dirty during layout.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _reportAspect();
            });
          } else {
            _reportAspect();
          }
        }
      } finally {
        info.dispose();
      }
    }, onError: (_, _) {});
    _thumbStream = stream;
    _thumbListener = listener;
    stream.addListener(listener);
  }

  String? get _metaKey {
    final preview = widget.photo.preview;
    return preview == null ? null : '${widget.photo.id}|${preview.profile}';
  }

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
    // The caption reads the EXIF of the preview the grid already cached, so
    // it costs no extra request to the camera.
    final preview = widget.photo.preview;
    final key = _metaKey;
    if (preview != null && key != null) {
      unawaited(widget.controller.photoMeta.ensure(key: key, url: preview.url));
    }
    _watchThumb();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncView();
  }

  @override
  void didUpdateWidget(covariant _PreviewPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncView();
  }

  @override
  void dispose() {
    _cancelSingleTap();
    final thumbListener = _thumbListener;
    if (thumbListener != null) _thumbStream?.removeListener(thumbListener);
    _detach();
    _image?.dispose();
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    _zoom.dispose();
    super.dispose();
  }

  /// Starts the fast viewing pass once this page is allowed to; idempotent.
  void _syncView() {
    if (_viewStarted ||
        _showingOriginal ||
        _loadingOriginal ||
        _originalRequested ||
        !widget.loadOriginal) {
      return;
    }
    _viewStarted = true;
    final choice = photoViewerImage(widget.photo);
    if (choice == null) {
      _phase = _ImagePhase.unavailable;
      return;
    }
    _viewIsOriginal = choice.isOriginal;
    _load(choice.provider, original: choice.isOriginal);
  }

  void _load(ImageProvider<Object> provider, {required bool original}) {
    // Keep the decode on this page's stream. Resolving via ImageProvider
    // would put it in the same LRU as the album's thumbnails, and the viewer
    // deliberately owns its image lifetime.
    _detach();
    final stream = ImageStream()
      ..setCompleter(
        // ignore: invalid_use_of_protected_member
        provider.loadImage(
          provider,
          PaintingBinding.instance.instantiateImageCodecWithSize,
        ),
      );
    final listener = ImageStreamListener(
      (info, _) => _onImage(info, original: original),
      onChunk: original ? _onImageChunk : null,
      onError: (_, _) => _onImageError(original: original),
      reportErrors: false,
    );
    _stream = stream;
    _listener = listener;
    _loadingOriginal = original;
    _phase = _ImagePhase.loading;
    _progress = null;
    stream.addListener(listener);
  }

  void _detach() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _listener = null;
    _stream = null;
    _loadingOriginal = false;
  }

  void _onImage(ImageInfo info, {required bool original}) {
    if (!mounted) {
      info.dispose();
      return;
    }
    // A late viewing pass must never replace the original that already won.
    if (!original && _showingOriginal) {
      info.dispose();
      return;
    }
    _stream = null;
    _listener = null;
    _loadingOriginal = false;
    final previous = _image;
    setState(() {
      _image = info;
      _phase = _ImagePhase.loaded;
      if (original || _viewIsOriginal) {
        _showingOriginal = true;
        _originalRequested = false;
        _originalFailed = false;
      }
      if (info.image.height > 0) {
        _imageAspect = info.image.width / info.image.height;
      }
    });
    _reportAspect();
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
    if (!original && !_showingOriginal && _originalRequested) {
      _startOriginal();
    }
  }

  void _onImageChunk(ImageChunkEvent event) {
    final total = event.expectedTotalBytes;
    if (!mounted || total == null || total <= 0) return;
    setState(() {
      _progress = (event.cumulativeBytesLoaded / total).clamp(0.0, 1.0);
    });
  }

  void _onImageError({required bool original}) {
    if (!mounted) return;
    _stream = null;
    _listener = null;
    _loadingOriginal = false;
    // A failed large JPEG falls back to the original; that is still much
    // better than leaving a soft thumbnail on screen. A zoom can also have
    // landed before the viewing pass did.
    final fallback =
        !original &&
        !_viewIsOriginal &&
        !_originalFailed &&
        !_originalUnavailable &&
        !widget.photo.isRaw &&
        widget.photo.object.resFor('ORG') != null;
    if (fallback) _originalRequested = true;
    setState(() {
      _phase = !original && _originalRequested
          ? _ImagePhase.loading
          : _ImagePhase.failed;
      if (original) {
        _originalFailed = true;
        _originalRequested = false;
      }
    });
    if (!original && _originalRequested) _startOriginal();
  }

  /// Starts the original once the reader actually zooms; idempotent.
  void _requestOriginal() {
    if (!mounted || !widget.active) return;
    if (_showingOriginal || _loadingOriginal || _viewIsOriginal) return;
    if (_originalRequested || _originalFailed || _originalUnavailable) return;
    if (widget.photo.isRaw || widget.photo.object.resFor('ORG') == null) {
      _originalUnavailable = true;
      return;
    }
    _originalRequested = true;
    if (_stream == null) _startOriginal();
  }

  void _startOriginal() {
    if (!mounted || _showingOriginal || _loadingOriginal) return;
    final provider = photoOriginalImage(widget.photo);
    if (provider == null) {
      setState(() => _originalUnavailable = true);
      return;
    }
    setState(() {
      _originalRequested = true;
      _load(provider, original: true);
    });
  }

  /// Called from the thumbnail's error builder, i.e. during build.
  void _notePreviewFailed() {
    if (_previewFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _previewFailed) return;
      setState(() => _previewFailed = true);
    });
  }

  void _retryImage() {
    if (_showingOriginal) return;
    final hasOriginal =
        !widget.photo.isRaw && widget.photo.object.resFor('ORG') != null;
    if (hasOriginal) {
      setState(() {
        _originalFailed = false;
        _originalUnavailable = false;
        _originalRequested = true;
        _phase = _ImagePhase.loading;
      });
      _startOriginal();
      return;
    }
    setState(() {
      _viewStarted = false;
      _viewIsOriginal = false;
      _originalFailed = false;
      _originalUnavailable = false;
      _originalRequested = false;
      _phase = _ImagePhase.waiting;
    });
    _syncView();
  }

  void _onTransformChanged() {
    if (!_viewport.isEmpty) {
      final translation = _transform.value.getTranslation();
      final clamped = previewZoomTransform(
        _viewport,
        Offset(translation.x, translation.y),
        _transform.value.getMaxScaleOnAxis(),
        aspect: _frameAspect,
      );
      final target = clamped.getTranslation();
      if ((target.x - translation.x).abs() > 0.01 ||
          (target.y - translation.y).abs() > 0.01) {
        _transform.value = clamped;
        return;
      }
    }
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged(zoomed);
    if (zoomed) _requestOriginal();
  }

  void _tickZoom() {
    final tween = _zoomTween;
    if (tween != null) _transform.value = tween.value;
  }

  /// Double-tap zooms into the tapped point, or back out to fit.
  void _onDoubleTap() {
    final currentScale = _transform.value.getMaxScaleOnAxis();
    final native = _nativeScale;
    final targetScale = currentScale < _kDoubleTapScale - 0.05
        ? _kDoubleTapScale
        : native > _kDoubleTapScale + 0.1 && currentScale < native - 0.05
        ? native
        : 1.0;
    if (targetScale > currentScale + 0.05) _requestOriginal();
    _animateTransform(
      previewZoomAt(
        _transform.value,
        _viewport,
        _doubleTapAt,
        targetScale,
        aspect: _frameAspect,
      ),
    );
  }

  void _onInteractionEnd(ScaleEndDetails details) {
    // A pinch that ends a hair above 1x would leave the page stuck between
    // "zoomed" and "pageable".
    if (_transform.value.getMaxScaleOnAxis() <= 1.01) {
      _transform.value = Matrix4.identity();
    }
  }

  @override
  Widget build(BuildContext context) {
    final photo = widget.photo;
    final preview = photo.preview;
    final image = _image;
    final hasPreview = preview != null && !_previewFailed;
    final nothingToShow =
        !hasPreview &&
        image == null &&
        (_phase == _ImagePhase.failed || _phase == _ImagePhase.unavailable);

    return Semantics(
      container: true,
      image: true,
      label: '照片 ${photo.filename}，第 ${widget.position} 张，共 ${widget.total} 张',
      customSemanticsActions: widget.active
          ? {
              if (widget.onPrevious != null)
                const CustomSemanticsAction(label: '上一张'): widget.onPrevious!,
              if (widget.onNext != null)
                const CustomSemanticsAction(label: '下一张'): widget.onNext!,
              const CustomSemanticsAction(label: '放大'): () => _stepZoom(1.25),
              const CustomSemanticsAction(label: '缩小'): () => _stepZoom(0.8),
              const CustomSemanticsAction(label: '适应屏幕'): _resetZoom,
              const CustomSemanticsAction(label: '关闭预览'): widget.onClose,
              const CustomSemanticsAction(label: '照片信息'): widget.onInfo,
              const CustomSemanticsAction(label: '快速选择照片'): widget.onPicker,
              const CustomSemanticsAction(label: '显示或隐藏工具栏'): widget.onTap,
            }
          : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              _viewport = constraints.biggest;
              return Listener(
                onPointerDown: _pointerDown,
                onPointerMove: _pointerMove,
                onPointerUp: _pointerEnd,
                onPointerCancel: _pointerEnd,
                onPointerSignal: _pointerSignal,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _tapUp,
                  onLongPress: widget.onPicker,
                  child: InteractiveViewer(
                    transformationController: _transform,
                    minScale: 1,
                    maxScale: _maximumScale,
                    panEnabled: _zoomed,
                    onInteractionStart: (details) {
                      _zoom.stop();
                      // A two-finger pinch is a zoom gesture from its first
                      // frame; start the original now instead of waiting for
                      // the scale to reach some arbitrary threshold.
                      if (details.pointerCount > 1) _requestOriginal();
                    },
                    onInteractionEnd: _onInteractionEnd,
                    child: SizedBox.expand(
                      child: Hero(
                        tag: '${widget.heroPrefix}-${photo.id}',
                        transitionOnUserGestures: true,
                        flightShuttleBuilder: photoHeroShuttle,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(
                            widget.photoRadius,
                          ),
                          child: _SharedFrame(
                            aspect: _frameAspect,
                            children: [
                              // The thumbnail is already decoded for the grid, so it is
                              // on screen in the first frame.
                              if (preview != null)
                                Image(
                                  image: thumbImageFor(
                                    id: photo.id,
                                    profile: preview.profile,
                                    url: preview.url,
                                  ),
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                  filterQuality: FilterQuality.medium,
                                  excludeFromSemantics: true,
                                  errorBuilder: (context, error, stackTrace) {
                                    _notePreviewFailed();
                                    return const SizedBox.expand();
                                  },
                                ),
                              AnimatedOpacity(
                                opacity: image == null ? 0 : 1,
                                duration: widget.fadeDuration * 1.5,
                                curve: Motion.settle,
                                child: image == null
                                    ? const SizedBox.expand()
                                    : RawImage(
                                        key: ValueKey(
                                          _showingOriginal
                                              ? 'photo-preview-original'
                                              : 'photo-preview-view',
                                        ),
                                        image: image.image,
                                        scale: image.scale,
                                        fit: BoxFit.fill,
                                        filterQuality: FilterQuality.medium,
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          if (nothingToShow)
            IgnorePointer(
              child: _CenterNotice(
                message: _phase == _ImagePhase.failed
                    ? '照片加载失败，请检查相机连接后重试。'
                    : '这张照片没有可预览的图片地址。',
              ),
            ),
          if (_phase == _ImagePhase.failed && nothingToShow && widget.active)
            Positioned(
              left: 0,
              right: 0,
              top: MediaQuery.sizeOf(context).height * 0.62,
              child: Center(
                child: TextButton.icon(
                  key: const ValueKey('photo-preview-retry'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.ink,
                    backgroundColor: AppColors.glass,
                    minimumSize: const Size(120, 48),
                  ),
                  onPressed: _retryImage,
                  icon: const GlyphIcon(AppGlyph.retry),
                  label: const Text('重新加载'),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !widget.chromeVisible || widget.chromeFade < 1,
              child: Opacity(
                opacity: widget.chromeFade,
                child: AnimatedOpacity(
                  opacity: widget.chromeVisible ? 1 : 0,
                  duration: widget.fadeDuration,
                  // Only the page the viewer opens on brings its caption in
                  // (+180 ms, §5.4); a swiped-to page is already in place.
                  child: Rise(
                    play: true,
                    delay: widget.entrance
                        ? const Duration(milliseconds: 180)
                        : Duration.zero,
                    duration: widget.entrance ? Motion.base : Duration.zero,
                    offset: widget.entrance ? const Offset(0, 10) : Offset.zero,
                    child: ListenableBuilder(
                      listenable: widget.controller.photoMeta,
                      builder: (context, _) {
                        final key = _metaKey;
                        // The field colour fades while a fresh sample
                        // arrives; only the caption listens to that.
                        return AnimatedBuilder(
                          animation: widget.tintListenable,
                          builder: (context, _) => _Caption(
                            photo: photo,
                            exif: key == null
                                ? null
                                : widget.controller.photoMeta.exifFor(key),
                            phase: _phase,
                            progress: _progress,
                            fullOriginal:
                                _showingOriginal ||
                                _loadingOriginal ||
                                _originalFailed,
                            hasPreview: hasPreview,
                            fieldColor: widget.fieldColor(),
                            frameAspect: _frameAspect,
                            zoomed: _zoomed,
                            active: widget.active,
                            bottomInset:
                                _bottomDockHeight(widget.total) +
                                _kCaptionDockGap,
                            onRetry: _retryImage,
                            onInfo: widget.onInfo,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lays its children out in ONE contain-fitted rectangle of [aspect].
///
/// The thumbnail and the original are stretched to fill that rectangle rather
/// than each being contain-fitted on its own, so when their shapes differ by
/// a hair (a cropped or unrotated thumbnail) the cross-fade does not jump.
/// Without a known aspect the children simply fill the page.
class _SharedFrame extends StatelessWidget {
  const _SharedFrame({required this.aspect, required this.children});

  final double? aspect;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final stack = Stack(fit: StackFit.expand, children: children);
    final ratio = aspect;
    if (ratio == null || ratio <= 0) return stack;
    return Center(
      child: AspectRatio(aspectRatio: ratio, child: stack),
    );
  }
}

/// One readout line of the caption.
class _InfoLine {
  const _InfoLine(this.key, this.text, this.color);

  final Key key;
  final String text;
  final Color color;
}

/// The poster's frosted lettering over the photo, kept to what is needed at a
/// glance: the date, the lens directly under it, and ONE camera readout line.
/// The lens is set in the date's serif and shares its frosted fill, as on the
/// poster, so when and with what read as one display block; the readouts
/// below stay in the sans. Body and file details open
/// with a tap on the caption, so the picture keeps the screen.
///
/// The scrim under the text (blur + field-coloured ramp) is only drawn where
/// the photograph actually reaches the text. On a letterboxed frame the text
/// already sits on the plain field colour and nothing is added.
class _Caption extends StatefulWidget {
  const _Caption({
    required this.photo,
    required this.exif,
    required this.phase,
    required this.progress,
    required this.fullOriginal,
    required this.hasPreview,
    required this.fieldColor,
    required this.frameAspect,
    required this.zoomed,
    required this.active,
    required this.bottomInset,
    required this.onRetry,
    required this.onInfo,
  });

  final AlbumPhoto photo;
  final PhotoExif? exif;
  final _ImagePhase phase;
  final double? progress;

  /// The badge is describing the original rather than the viewing pass.
  final bool fullOriginal;
  final bool hasPreview;
  final Color fieldColor;

  /// The picture's displayed width / height, or null while unknown.
  final double? frameAspect;

  /// A zoomed picture runs under the caption whatever its shape.
  final bool zoomed;

  /// Only the page on screen pays for the blur.
  final bool active;

  /// Space reserved below the caption for the filmstrip and action bar.
  final double bottomInset;
  final VoidCallback onRetry;
  final VoidCallback onInfo;

  @override
  State<_Caption> createState() => _CaptionState();
}

class _CaptionState extends State<_Caption> {
  /// 0 when the text sits clear of the photograph, 1 once the picture runs
  /// well under it. Unknown shapes count as overlapping: contrast first.
  double _overlap(Size screen, double textTop) {
    if (widget.zoomed) return 1;
    final aspect = widget.frameAspect;
    if (aspect == null) return 1;
    final shownHeight = math.min(screen.height, screen.width / aspect);
    final photoBottom = (screen.height + shownHeight) / 2;
    return ((photoBottom - (textTop - 16)) / _kScrimRamp).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final photo = widget.photo;
    final exif = widget.exif;
    final date = photo.bucketDate ?? exif?.takenAt;
    final clock = exif?.takenAt == null ? null : exifClockLabel(exif!.takenAt!);
    final settings = photoExifCameraLine(exif, includeTime: false);
    final lens = photoExifLensLine(exif);
    final body = exif?.cameraModel;
    final file = [
      photo.filename,
      if (photo.resolution != null) photo.resolutionLabel,
      if (photo.fullSize != null) photo.sizeLabel,
    ].join(' · ');
    final failed = widget.phase == _ImagePhase.failed && widget.hasPreview;
    final preview = widget.hasPreview ? photo.preview : null;
    final provider = preview == null
        ? null
        : thumbImageFor(
            id: photo.id,
            profile: preview.profile,
            url: preview.url,
          );
    final textScaler = media.textScaler.clamp(maxScaleFactor: 1.2);
    final lineHeight = textScaler.scale(_kInfoSize) * 1.3;

    // Every other line the photo has, most useful first. Collapsed shows the
    // first of these.
    final all = <_InfoLine>[
      if (failed)
        const _InfoLine(
          ValueKey('photo-preview-notice'),
          '图片加载失败，现在显示的是预览图',
          AppColors.warn,
        ),
      if (settings != null)
        _InfoLine(
          const ValueKey('photo-preview-camera'),
          settings,
          AppColors.ink2,
        ),
      if (body != null && body.isNotEmpty)
        _InfoLine(const ValueKey('photo-preview-body'), body, AppColors.ink3),
      _InfoLine(const ValueKey('photo-preview-file'), file, AppColors.ink3),
    ];
    final hidden = all.length - 1;
    final rows = <_InfoLine>[...all.take(1)];

    // The lens names the glass that took the frame, so it sits directly under
    // the date and is always shown when the camera recorded one.
    final lensBlock = lens == null ? 0.0 : _kDateLensGap + _kLensHeight;
    final contentHeight =
        _kDateHeight + lensBlock + rows.length * (_kInfoGap + lineHeight);
    final textTop =
        media.size.height -
        media.padding.bottom -
        widget.bottomInset -
        contentHeight;
    final origin = Offset(AppSizes.pageHorizontalPadding, textTop);
    final overlap = _overlap(media.size, textTop);

    // Second serif line under the date, laid out at its own size (no text
    // scaling) so the frosted fill lines up with the photo behind it, exactly
    // like the date. A long zoom name scales down instead of ending in "…".
    Widget? lensText() {
      if (lens == null) return null;
      const style = TextStyle(
        fontFamily: kPosterSerifFamily,
        fontFamilyFallback: kPosterSerifFallback,
        fontSize: _kLensSize,
        fontWeight: FontWeight.w400,
        height: 1.15,
        letterSpacing: 0.2,
      );
      final Widget text = provider == null
          ? Text(
              lens,
              key: const ValueKey('photo-preview-lens'),
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: style.copyWith(color: AppColors.ink),
            )
          : FrostedPosterText(
              key: const ValueKey('photo-preview-lens'),
              text: lens,
              style: style,
              provider: provider,
              posterSize: media.size,
              origin: origin + const Offset(0, _kDateHeight + _kDateLensGap),
              imageFit: BoxFit.contain,
              sliceKey: '${photo.id}|${preview!.profile}',
            );
      return Padding(
        padding: const EdgeInsets.only(top: _kDateLensGap),
        child: SizedBox(
          height: _kLensHeight,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topLeft,
            child: text,
          ),
        ),
      );
    }

    Widget dateText(String text) {
      const style = TextStyle(
        fontFamily: kPosterSerifFamily,
        fontFamilyFallback: kPosterSerifFallback,
        fontSize: _kDateSize,
        fontWeight: FontWeight.w400,
        height: 1.05,
        letterSpacing: 0.4,
      );
      if (provider == null || !DepthEffects.blur(context)) {
        return Text(
          text,
          key: const ValueKey('photo-preview-date'),
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: style.copyWith(color: AppColors.ink),
        );
      }
      return FrostedPosterText(
        key: const ValueKey('photo-preview-date'),
        text: text,
        style: style,
        provider: provider,
        posterSize: media.size,
        origin: origin - const Offset(2, 0),
        imageFit: BoxFit.contain,
        sliceKey: '${photo.id}|${preview!.profile}',
      );
    }

    final subtitle = date == null
        ? null
        : [_kWeekdays[date.weekday - 1], ?clock, '${date.year}'].join(' · ');

    final dateRow = SizedBox(
      height: _kDateHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: date == null
                ? const SizedBox.shrink()
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Flexible(
                        flex: 3,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          child: Transform.translate(
                            offset: const Offset(-2, 0),
                            child: dateText('${date.month}/${date.day}'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        flex: 2,
                        child: Text(
                          subtitle!,
                          key: const ValueKey('photo-preview-subtitle'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: _kInfoSize,
                            height: 1.3,
                            letterSpacing: 0.2,
                            fontFeatures: [FontFeature.tabularFigures()],
                            color: Color(0xB8FFFFFF),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: 12),
          _OriginalBadge(
            phase: widget.phase,
            progress: widget.progress,
            fullOriginal: widget.fullOriginal,
            onRetry: widget.onRetry,
          ),
        ],
      ),
    );

    Widget infoLine(_InfoLine line, {bool lead = false}) {
      final text = Text(
        line.text,
        key: line.key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: _kInfoSize,
          height: 1.3,
          letterSpacing: 0.2,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: line.color,
        ),
      );
      return SizedBox(
        height: lineHeight,
        child: lead && hidden > 0
            ? Row(
                children: [
                  Flexible(child: text),
                  const SizedBox(width: 4),
                  const GlyphIcon(
                    AppGlyph.chevron,
                    size: 14,
                    color: Color(0x80FFFFFF),
                  ),
                ],
              )
            : text,
      );
    }

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          const SizedBox(height: _kInfoGap),
          // The chevron closes the block: it marks where the hidden lines
          // start, so the serif lines above it keep a clean edge.
          infoLine(rows[i], lead: i == rows.length - 1),
        ],
      ],
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: overlap),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Motion.base,
        builder: (context, t, child) {
          final field = widget.fieldColor;
          return Stack(
            children: [
              if (widget.active && t > 0.02 && DepthEffects.blur(context))
                Positioned.fill(
                  child: IgnorePointer(
                    child: ClipRect(
                      child: ProgressiveBlur(
                        maxSigma: AppColors.blurSigma,
                        direction: ProgressiveBlurDirection.bottomToTop,
                        falloff: 1.4,
                      ),
                    ),
                  ),
                ),
              Container(
                key: const ValueKey('photo-preview-caption'),
                padding: EdgeInsets.fromLTRB(
                  AppSizes.pageHorizontalPadding,
                  _kCaptionLead,
                  AppSizes.pageHorizontalPadding,
                  media.padding.bottom + widget.bottomInset,
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      field.withValues(alpha: 0),
                      field.withValues(alpha: 0.30 * t),
                      field.withValues(alpha: 0.78 * t),
                      field.withValues(alpha: t),
                    ],
                    stops: const [0, 0.34, 0.72, 1],
                  ),
                ),
                child: child,
              ),
            ],
          );
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            dateRow,
            ?lensText(),
            hidden > 0
                ? Semantics(
                    button: true,
                    label: '查看照片信息',
                    excludeSemantics: true,
                    onTap: widget.onInfo,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onInfo,
                      child: info,
                    ),
                  )
                : info,
          ],
        ),
      ),
    );
  }
}

/// Says where the enlarged image stands, and then gets out of the way:
///
/// * Quiet while the page is still settling, and for the first 400ms of a
///   transfer, so swiping through a run never flashes a spinner.
/// * While bytes are on their way: a ring and the percentage.
/// * Once loaded: "大图" for the fast pass, "原图" for the zoom upgrade, for
///   a moment, then it fades. A loaded photo needs no permanent label; it
///   would only compete with the date.
/// * Failed: the retry button, which stays. No larger image at all:
///   "预览图", which also stays because it is the standing truth of the page.
class _OriginalBadge extends StatefulWidget {
  const _OriginalBadge({
    required this.phase,
    required this.progress,
    required this.fullOriginal,
    required this.onRetry,
  });

  final _ImagePhase phase;
  final double? progress;

  /// True while the badge is about the original, false for the fast pass.
  final bool fullOriginal;
  final VoidCallback onRetry;

  @override
  State<_OriginalBadge> createState() => _OriginalBadgeState();
}

class _OriginalBadgeState extends State<_OriginalBadge> {
  static const Duration _showAfter = Duration(milliseconds: 400);
  static const Duration _linger = Duration(milliseconds: 1200);

  Timer? _timer;
  bool _visible = false;

  /// Whether the chip has ever been drawn, so a never-shown badge costs no
  /// layout at all.
  bool _everShown = false;

  @override
  void initState() {
    super.initState();
    _apply(null);
  }

  @override
  void didUpdateWidget(covariant _OriginalBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase != widget.phase) _apply(oldWidget.phase);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _show() {
    _everShown = true;
    _visible = true;
  }

  void _apply(_ImagePhase? previous) {
    _timer?.cancel();
    switch (widget.phase) {
      case _ImagePhase.waiting:
        _visible = false;
      case _ImagePhase.loading:
        if (!_visible) {
          _timer = Timer(_showAfter, () {
            if (mounted) setState(_show);
          });
        }
      case _ImagePhase.loaded:
        if (_visible) {
          _timer = Timer(_linger, () {
            if (mounted) setState(() => _visible = false);
          });
        }
      case _ImagePhase.failed:
      case _ImagePhase.unavailable:
        _show();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_everShown) return const SizedBox.shrink();
    final progress = widget.progress;
    final String label;
    Widget? leading;
    var tone = const Color(0xD1FFFFFF);
    switch (widget.phase) {
      case _ImagePhase.waiting:
      case _ImagePhase.loading:
        final quality = widget.fullOriginal ? '原图' : '大图';
        label = progress == null
            ? '载入$quality'
            : '$quality ${(progress * 100).round()}%';
        leading = SizedBox(
          width: 11,
          height: 11,
          child: CircularProgressIndicator(
            strokeWidth: 1.6,
            // Indeterminate only while bytes are actually on their way.
            value: widget.phase == _ImagePhase.waiting ? 0 : progress,
            color: AppColors.ink,
            backgroundColor: AppColors.line2,
          ),
        );
      case _ImagePhase.loaded:
        label = widget.fullOriginal ? '原图' : '大图';
      case _ImagePhase.failed:
        label = '重新加载';
        tone = AppColors.warn;
        leading = GlyphIcon(AppGlyph.retry, size: 13, color: tone);
      case _ImagePhase.unavailable:
        label = '预览图';
    }

    final failed = widget.phase == _ImagePhase.failed;
    Widget chip = Container(
      key: const ValueKey('photo-preview-badge'),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: failed ? tone.withValues(alpha: 0.12) : AppColors.fill,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 6)],
          Text(
            label,
            maxLines: 1,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.2,
              letterSpacing: 0.2,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: tone,
            ),
          ),
        ],
      ),
    );
    chip = IgnorePointer(
      ignoring: !_visible,
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Motion.base,
        curve: Motion.settle,
        child: chip,
      ),
    );
    if (!failed) return chip;
    return Semantics(
      button: true,
      label: '重新加载图片',
      excludeSemantics: true,
      onTap: widget.onRetry,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onRetry,
        // The chip is 26dp tall; the padding brings the target to 44dp.
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: chip,
        ),
      ),
    );
  }
}

/// Shown only when there is neither a thumbnail nor an original to draw.
class _CenterNotice extends StatelessWidget {
  const _CenterNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlyphIcon(
              AppGlyph.imageOff,
              size: 40,
              color: Color(0x7AFFFFFF),
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                height: 1.6,
                color: AppColors.ink3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
