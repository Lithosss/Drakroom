import '../../app/app_glyphs.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';

import '../../app/app_theme.dart';
import '../../app/motion.dart';
import '../../core/dlna/models.dart';
import '../../core/exif/exif_summary.dart';
import '../../core/images/thumb_image.dart';
import '../../state/album_photo.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/glass_pill.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/poster_style.dart';
import '../../widgets/poster_title_slot.dart';
import '../album/download_flow.dart';
import '../album/photo_preview_page.dart';
import 'frosted_poster_text.dart';
import 'poster_blur_pyramid.dart';
import 'poster_swipe_shader.dart';
import 'poster_tint.dart';

/// How much of the window the poster owns. Two thirds makes the page read as
/// "one photo" first and "a list" second.
const double kPosterRatio = 2 / 3;

// Show six photos initially, then grow the strip on demand.
const int _kRecentBatch = 6;
const double _kRecentGap = 8;

/// Poster meta shares the page gutter with every other row, so the date, the
/// import pill and the header actions sit on one line.
const double _kMetaSide = AppSizes.pageHorizontalPadding;

/// The photo keeps running this far below the two-thirds line before it
/// dissolves. Without a tail the picture stops on a visible "detail ends
/// here" edge even when the colours match.
const double kPosterTail = 90;

// ── Poster swipe: focus pull ───────────────────────────────────────────────
//
// Blur is a spatial field, not a per-image amount: each photo gets a light
// whole-image defocus, plus a depth-of-field peak that rides on the seam. The
// cross-fade band is narrower than that peak, so a sharp pixel is never half
// transparent, and the shader mixes the two photos in linear light so their
// colours bleed together instead of averaging to grey. With `p` the progress
// between two pages (0 → 1 swiping left, 1 → 0 swiping right):
//
//   σ(x) = σ_t(p) + kPosterSwipeSeamBlurSigma · env(p) · exp(−((x − s) / band)²)
//          + σ_velocity + σ_overscroll

/// Whole-image defocus at its strongest. Kept light so the parts of the frame
/// away from the seam still read as photographs mid-swipe.
const double kPosterSwipeTemporalBlurSigma = 6;

/// Extra blur at the centre of the seam, at mid-swipe.
const double kPosterSwipeSeamBlurSigma = 26;

/// Width of the cross-fade band, as a fraction of the viewport width.
const double kPosterSwipeFeatherRatio = 0.34;

/// Half-width (1/e) of the seam blur peak, as a fraction of the viewport. It
/// must stay wider than half the feather so the cross-fade sits inside the
/// blur.
const double kPosterSwipeBlurBandRatio = 0.30;

/// How far the boundary may bend mid-swipe, as a fraction of the viewport.
const double kPosterSwipeWobbleRatio = 0.04;

/// Parallax travel (fraction of viewport width) during a swipe.
const double kPosterSwipeParallaxRatio = 0.30;

/// Lens-breathing scale boost on the photo that is out of focus.
const double kPosterSwipeScaleBoost = 0.035;

/// Blur added per px/ms of finger speed, and its cap. A slow drag to peek at
/// the next photo stays legible; a flick gets a sense of motion.
const double kPosterSwipeVelocityBlurGain = 2.5;
const double kPosterSwipeMaxVelocityBlur = 5;

/// Blur added per page of overscroll at either end, and its cap.
const double kPosterSwipeOverscrollBlurGain = 16;
const double kPosterSwipeMaxOverscrollBlur = 4;

double _smooth(double t) {
  final c = t.clamp(0.0, 1.0);
  return c * c * (3.0 - 2.0 * c);
}

double _smoothBetween(double edge0, double edge1, double x) =>
    _smooth((x - edge0) / (edge1 - edge0));

/// Strength of everything that only exists mid-swipe (seam blur, boundary
/// bend, seam glow): zero at rest, one halfway between two pages.
@visibleForTesting
double posterSwipeEnvelope(double frac) {
  final s = math.sin(math.pi * frac.clamp(0.0, 1.0));
  return math.pow(math.max(0.0, s), 0.7).toDouble();
}

/// Whole-image defocus of the photo being left: builds over the first 70 % of
/// the swipe.
@visibleForTesting
double posterSwipeOutgoingBlur(double frac) =>
    kPosterSwipeTemporalBlurSigma * _smoothBetween(0.0, 0.7, frac);

/// Whole-image defocus of the photo being approached: resolves over the last
/// 70 % of the swipe. Mirror image of [posterSwipeOutgoingBlur].
@visibleForTesting
double posterSwipeIncomingBlur(double frac) =>
    kPosterSwipeTemporalBlurSigma * (1.0 - _smoothBetween(0.3, 1.0, frac));

/// Blur added for finger speed in px/ms.
@visibleForTesting
double posterSwipeVelocityBlur(double pxPerMs) => math.min(
  kPosterSwipeMaxVelocityBlur,
  pxPerMs.abs() * kPosterSwipeVelocityBlurGain,
);

/// Computes the horizontal seam centre between page `idxA` and `idxB` for
/// progress `frac` (`0..1`), padded by [featherWidth] so the incoming page is
/// completely invisible at `0` and completely opaque at `1`.
@visibleForTesting
double posterSwipeSeamCenter({
  required double viewportWidth,
  required double featherWidth,
  required double frac,
}) {
  return viewportWidth * (1.0 - frac) + featherWidth * (0.5 - frac);
}

/// How far above the seam the darkening starts. It has to reach back past the
/// date, which is the only text sitting on the sharp part of the photo.
const double _kFadeLeadIn = 340;

/// Large serif digits carry a left side bearing the small sans meta line does
/// not, so the date is nudged left to sit optically on the same edge.
const double _kDateOpticalTrim = 4;
const double _kMetaBottom = 34;
const double _kDateSize = 58;
const double _kDateLineHeight = _kDateSize * 1.02;

/// The lens sits directly under the date as a second serif line, sharing the
/// photo's frosted fill. 21pt keeps even a long zoom name on one line on a
/// 360dp phone.
const double _kDateLensGap = 6;
const double _kLensSize = 21;
const double _kLensLineHeight = _kLensSize * 1.15;

/// Camera details under the serif line: the clock time plus, when the lens
/// line already names the glass, ISO, aperture, shutter and focal length.
const double _kLensInfoGap = 8;
const double _kSubSize = 11;
const double _kSubLineHeight = _kSubSize * 1.3;

/// Reserved for the date, the lens line and the details. The date and the lens
/// are laid out at their own sizes (no text scaling) so the frosted shader can
/// be aligned to a constant origin; the details may scale up to 1.2, so the
/// block is sized for that case plus a point of slack.
const double _kDateBlockHeight =
    _kDateLineHeight +
    _kDateLensGap +
    _kLensLineHeight +
    _kLensInfoGap +
    _kSubLineHeight * 1.2 +
    1;

// The serif stack is shared with the album's date headings: see
// lib/widgets/poster_style.dart.

const TextStyle _kLensStyle = TextStyle(
  fontFamily: kPosterSerifFamily,
  fontFamilyFallback: kPosterSerifFallback,
  fontSize: _kLensSize,
  fontWeight: FontWeight.w400,
  height: 1.15,
  letterSpacing: 0.2,
);

/// Whether the poster date is filled with the photo's own blurred slice.
///
/// How long the poster's connection entrance takes from the moment it starts
/// until every line and strip tile has come to rest.
@visibleForTesting
const Duration kPosterEntranceSpan = _Entrance.span;

/// The connection entrance (§5.8 connected → poster), timed from the moment
/// the first photo starts to develop: the date, then the lens and readout,
/// then the import pill, then 最近拍摄 and its tiles one after another. Every
/// beat drifts in on [Motion.glide] (a soft landing with a ~2 % overshoot)
/// while its opacity eases in on [Motion.settle]; under reduced motion each
/// beat is a plain 150 ms fade.
abstract final class _Entrance {
  static const date = Duration(milliseconds: 260);
  static const lens = Duration(milliseconds: 360);
  static const pill = Duration(milliseconds: 440);
  static const heading = Duration(milliseconds: 500);
  static const _firstTile = 580;
  static const _tileStep = 60;
  static const tiles = 6;
  static const lineDuration = Duration(milliseconds: 520);
  static const _tileMs = 560;
  static const tileDuration = Duration(milliseconds: _tileMs);

  static Duration tile(int i) =>
      Duration(milliseconds: _firstTile + _tileStep * i.clamp(0, tiles - 1));

  /// When the whole cascade has come to rest (with a little slack).
  static const span = Duration(
    milliseconds: _firstTile + _tileStep * (tiles - 1) + _tileMs + 100,
  );

  static Widget rise({
    required bool play,
    required Duration at,
    required Widget child,
    Offset offset = const Offset(0, 14),
    double scale = 1,
    Duration duration = lineDuration,
    bool instant = false,
  }) => Rise(
    play: play,
    delay: at,
    duration: duration,
    offset: offset,
    scale: scale,
    curve: Motion.glide,
    instant: instant,
    child: child,
  );
}

/// Production style. Set to false to fall back to the cheap variant (white
/// glyphs, no offscreen composite) — e.g. from a startup check that flags a
/// low-end GPU. Both paths are wired, so the switch is one assignment.
bool posterDateFrosted = !DepthEffects.lowPower;

/// Builds the poster's image provider. Tests swap it for a provider whose
/// load they control, to exercise the entrance at any loading speed.
@visibleForTesting
ImageProvider<Object> Function({
  required String id,
  required String profile,
  required String url,
})
posterImageResolver = posterImageFor;

/// How long the poster's details wait for the opening photo before they
/// enter on their own. A camera on a weak link can take seconds to hand over
/// the first frame; the date and the import action should not wait that long.
/// The photo still develops in whenever it lands.
const Duration kPosterRevealPatience = Duration(milliseconds: 1200);

/// The connect tab once a camera is connected and its album has landed: a
/// full-bleed poster carousel over a strip of the newest frames.
class PosterPage extends StatefulWidget {
  const PosterPage({super.key, required this.controller, this.onBrowseAll});

  final CameraController controller;
  final VoidCallback? onBrowseAll;

  @override
  State<PosterPage> createState() => _PosterPageState();
}

class _PosterPageState extends State<PosterPage> {
  final PageController _pager = PageController();
  final ScrollController _strip = ScrollController();
  int _index = 0;
  int _recentVisibleLimit = _kRecentBatch;
  List<AlbumPhoto> _indexedRecent = const [];
  List<AlbumPhoto> _visibleRecent = const [];
  bool _userScrollingStrip = false;
  bool _stripMovedTowardEnd = false;
  bool _recentLoadScheduled = false;
  bool _initialFillScheduled = false;
  bool _loadingRecent = false;
  double _thumbSide = 120;

  /// Colour sampled from the photos' bottom edges, dimmed. The sheet under
  /// the poster starts from it so the photo fades in without a seam. One
  /// value drives both the field and the fade (§5.3), and it follows the
  /// pager every frame: while the finger drags, the colour lerps between the
  /// two neighbours' samples instead of waiting for the page to settle.
  final ValueNotifier<Color> _tint = ValueNotifier(AppColors.canvas);

  /// The opening photo's entrance (§5.4) is keyed to the image, not to this
  /// page mounting. The poster decodes at [kPosterDecodeWidth], a separate
  /// cache entry from the strip's thumbnails, so its first frame always lands
  /// some time after mount: a few milliseconds from the disk cache, seconds
  /// over the camera's Wi-Fi. An animation started at mount would finish on
  /// an empty slot and the photo would then pop in unanimated.
  ///
  /// [_revealStarted]: the photo began developing (or will never load), so
  /// the details may follow. [_revealDone]: the develop finished; it never
  /// replays for a rebuild, a page swipe or a cached image.
  bool _revealStarted = false;
  bool _revealDone = false;

  /// The page the poster opened on. Only this frame develops in; swiping to
  /// another page is navigation, not an arrival.
  late final int _revealIndex = _index;
  Timer? _revealPatience;

  void _markRevealStarted() {
    _revealPatience?.cancel();
    _revealPatience = null;
    if (_revealStarted || !mounted) return;
    setState(() => _revealStarted = true);
    // Strip tiles first built after this (by scrolling) appear at rest.
    _entranceTimer = Timer(_Entrance.span, () {
      if (mounted) setState(() => _entranceDone = true);
    });
  }

  /// Whether the connection entrance has finished playing.
  bool _entranceDone = false;
  Timer? _entranceTimer;

  void _markRevealed() {
    _markRevealStarted();
    if (_revealDone || !mounted) return;
    setState(() => _revealDone = true);
  }

  final Map<String, Color> _tints = {};
  final Set<String> _resolving = {};

  List<AlbumPhoto> get _photos {
    final controller = widget.controller;
    final recent = controller.recentPhotos;
    final count = math.min(recent.length, _recentVisibleLimit);
    // The pager reads this on each drag frame; reuse the list until it changes.
    if (!identical(recent, _indexedRecent) || _visibleRecent.length != count) {
      _indexedRecent = recent;
      _visibleRecent = recent.take(count).toList(growable: false);
    }
    return _visibleRecent;
  }

  void _scheduleInitialRecentFill() {
    final controller = widget.controller;
    if (_initialFillScheduled ||
        controller.recentPhotos.length >= _kRecentBatch ||
        !controller.albumHasMore ||
        controller.loadingMoreBuckets) {
      return;
    }
    _initialFillScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialFillScheduled = false;
      if (mounted) unawaited(controller.loadRecentPhotoIndex(_kRecentBatch));
    });
  }

  bool _onRecentScroll(ScrollNotification notice) {
    if (notice.depth != 0 || notice.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notice is ScrollStartNotification) {
      // Pointer-wheel scrolling also sends a start, but has no drag details.
      _userScrollingStrip =
          notice.dragDetails != null ||
          _strip.position.userScrollDirection != ScrollDirection.idle;
      _stripMovedTowardEnd = false;
    } else if (_userScrollingStrip && notice is ScrollUpdateNotification) {
      if ((notice.scrollDelta ?? 0) > 0) _stripMovedTowardEnd = true;
    } else if (notice is ScrollEndNotification) {
      if (_userScrollingStrip &&
          _stripMovedTowardEnd &&
          notice.metrics.extentAfter <= 1 &&
          !_recentLoadScheduled) {
        _recentLoadScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _recentLoadScheduled = false;
          if (mounted) unawaited(_loadNextRecentBatch());
        });
      }
      _userScrollingStrip = false;
    }
    return false;
  }

  Future<void> _loadNextRecentBatch() async {
    if (_loadingRecent) return;
    final controller = widget.controller;
    final count = _photos.length;
    final indexed = controller.recentPhotos.length;
    if (count >= indexed && !controller.albumHasMore) return;

    final target = count + _kRecentBatch;
    final needsIndex = indexed < target && controller.albumHasMore;
    setState(() {
      _recentVisibleLimit = target;
      _loadingRecent = needsIndex;
    });
    if (!needsIndex) return;
    try {
      await controller.loadRecentPhotoIndex(target);
    } finally {
      if (mounted) setState(() => _loadingRecent = false);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _scheduleInitialRecentFill();
    _pager.addListener(_applyTint);
    _revealPatience = Timer(kPosterRevealPatience, _markRevealStarted);
    unawaited(PosterSwipeShader.ensureLoaded());
    _syncTint();
    WidgetsBinding.instance.addPostFrameCallback((_) => _precacheNeighbours());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _pager.removeListener(_applyTint);
    _revealPatience?.cancel();
    _entranceTimer?.cancel();
    _tint.dispose();
    _pager.dispose();
    _strip.dispose();
    super.dispose();
  }

  /// The album can grow or shrink under us; keep the page index inside.
  void _onControllerChanged() {
    _scheduleInitialRecentFill();
    final count = _photos.length;
    if (count == 0) return;
    if (_index >= count) {
      setState(() => _index = count - 1);
      _syncTint();
    }
  }

  void _selectPage(int index) {
    final count = _photos.length;
    if (count == 0) return;
    final target = index.clamp(0, count - 1).toInt();
    if (_pager.hasClients) {
      if (Motion.reduced(context)) {
        _pager.jumpToPage(target);
      } else {
        _pager.animateToPage(
          target,
          duration: Motion.move,
          curve: Motion.settle,
        );
      }
    }
    setState(() => _index = target);
    _keepThumbVisible(target);
    _syncTint();
  }

  /// Opens the viewer on [index], paging through the same batch the strip
  /// shows; closing flies the photo back into the poster frame.
  Future<void> _openViewer(int index) async {
    final photos = _photos;
    if (index < 0 || index >= photos.length) return;
    await Navigator.of(context).push(
      PhotoPreviewPage.route(
        context: context,
        controller: widget.controller,
        photos: photos,
        initialIndex: index,
        heroPrefix: 'poster-photo',
        onBeforeClose: (id) async {
          final i = _photos.indexWhere((photo) => photo.id == id);
          if (i >= 0 && i != _index) {
            if (_pager.hasClients) _pager.jumpToPage(i);
            _onPageChanged(i);
            await WidgetsBinding.instance.endOfFrame;
          }
        },
      ),
    );
  }

  void _onPageChanged(int index) {
    setState(() => _index = index);
    _keepThumbVisible(index);
    _syncTint();
    WidgetsBinding.instance.addPostFrameCallback((_) => _precacheNeighbours());
  }

  /// Pre-decodes adjacent poster frames on idle frames so the first drag frame
  /// hits [ImageCache] immediately without triggering a mid-gesture decode,
  /// and builds blur pyramids for them and the current frame so the swipe
  /// shader has its cheap per-pixel blur from the first frame.
  void _precacheNeighbours() {
    if (!mounted) return;
    final photos = _photos;
    if (photos.isEmpty) return;
    final i = _index.clamp(0, photos.length - 1).toInt();
    final reduced = Motion.reduced(context);
    for (final j in [i, i - 1, i + 1]) {
      if (j < 0 || j >= photos.length) continue;
      final preview = photos[j].preview;
      if (preview == null) continue;
      final provider = posterImageResolver(
        id: photos[j].id,
        profile: preview.profile,
        url: preview.url,
      );
      if (j != i) {
        unawaited(precacheImage(provider, context, onError: (_, _) {}));
      }
      if (PosterSwipeShader.program != null && (!reduced || j == i)) {
        unawaited(
          PosterBlurPyramids.warm(
            '${photos[j].id}|${preview.profile}',
            provider,
          ),
        );
      }
    }
  }

  /// Brings the selected tile into view without moving the strip if it is
  /// already visible.
  void _keepThumbVisible(int index) {
    if (!_strip.hasClients || !_strip.position.haveDimensions) return;
    final position = _strip.position;
    final start = _kMetaSide + index * (_thumbSide + _kRecentGap);
    final end = start + _thumbSide;
    final offset = position.pixels;
    final width = position.viewportDimension;
    final target =
        (start < offset + _kMetaSide
                ? start - _kMetaSide
                : end > offset + width - _kMetaSide
                ? end - width + _kMetaSide
                : offset)
            .clamp(0.0, position.maxScrollExtent)
            .toDouble();
    if (target == offset) return;
    if (Motion.reduced(context)) {
      _strip.jumpTo(target);
      return;
    }
    _strip.animateTo(target, duration: Motion.move, curve: Motion.settle);
  }

  /// Resolves the current page's tint and its neighbours', so a swipe in
  /// either direction already has both colours to lerp between.
  void _syncTint() {
    final photos = _photos;
    if (photos.isEmpty) return;
    final i = _index.clamp(0, photos.length - 1).toInt();
    final useThumbForTint = identical(posterImageResolver, posterImageFor);
    for (final j in [i, i - 1, i + 1]) {
      if (j < 0 || j >= photos.length) continue;
      final photo = photos[j];
      final preview = photo.preview;
      if (preview == null) continue;
      final key = '${photo.id}|${preview.profile}';
      if (_tints.containsKey(key) || !_resolving.add(key)) continue;
      final provider = useThumbForTint
          ? thumbImageFor(
              id: photo.id,
              profile: preview.profile,
              url: preview.url,
            )
          : posterImageResolver(
              id: photo.id,
              profile: preview.profile,
              url: preview.url,
            );
      PosterTint.resolve(key, provider).then((sample) {
        _resolving.remove(key);
        if (!mounted || sample == null) return;
        _tints[key] = PosterTint.fieldColor(sample);
        _applyTint();
      });
    }
    _applyTint();
  }

  Color? _tintAt(int i) {
    final photos = _photos;
    if (i < 0 || i >= photos.length) return null;
    final preview = photos[i].preview;
    if (preview == null) return null;
    return _tints['${photos[i].id}|${preview.profile}'];
  }

  void _applyTint() {
    final page = _pager.hasClients && _pager.position.haveDimensions
        ? (_pager.page ?? _index.toDouble())
        : _index.toDouble();
    final lower = page.floor();
    final t = page - lower;
    final a = _tintAt(lower) ?? _tintAt(_index);
    final b = _tintAt(lower + 1) ?? a;
    if (a == null) return;
    final next = Color.lerp(a, b, t)!;
    // Skip sub-perceptual mid-swipe tint deltas so the full-screen field and
    // bottom glass tab bar avoid redundant repaints.
    if (t > 0.001 && t < 0.999) {
      final cur = _tint.value;
      const eps = 2.0 / 255.0;
      if ((next.r - cur.r).abs() < eps &&
          (next.g - cur.g).abs() < eps &&
          (next.b - cur.b).abs() < eps) {
        return;
      }
    }
    _tint.value = next;
  }

  @override
  Widget build(BuildContext context) {
    final photos = _photos;
    final index = _index.clamp(0, math.max(0, photos.length - 1)).toInt();
    final navInset = AppSizes.bottomNavInset(context);

    // The photo keeps the top two thirds, where a camera frame actually
    // composes; the bottom third is a colour sheet sampled from the photo's
    // own last rows. The split is measured against the space this page gets.
    return LayoutBuilder(
      key: const ValueKey('poster-page'),
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final photoHeight = size.height * kPosterRatio;
        // Tall enough to carry the status bar and the title, short enough to
        // leave the photo mostly sharp below them.
        final band = math.min(size.height / 4, photoHeight * 0.45);
        final tail = math.min(kPosterTail, photoHeight * 0.2);

        return Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: ValueListenableBuilder<Color>(
                  valueListenable: _tint,
                  builder: (context, color, _) => _Field(
                    color: color,
                    // Stay flat under the whole tail: the fade ends on exactly
                    // this colour, so the hand-off has no step.
                    flatUntil: (photoHeight + tail) / math.max(1, size.height),
                  ),
                ),
              ),
            ),
            // The photo is taller than its composed area: the last [kPosterTail]
            // run under the heading and dissolve there.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: photoHeight + tail,
              child: RepaintBoundary(
                child: _PosterPager(
                  photos: photos,
                  pager: _pager,
                  currentIndex: index,
                  frost: (top: band, tail: tail + 60),
                  onPageChanged: _onPageChanged,
                  // Only the frame the poster opens on develops in; later
                  // pages are a swipe, not an arrival.
                  revealIndex: _revealIndex,
                  revealDone: _revealDone,
                  onRevealStarted: _markRevealStarted,
                  onRevealed: _markRevealed,
                  onOpen: _openViewer,
                ),
              ),
            ),
            // The picture ends by becoming the sheet's colour instead of
            // stopping on an edge. Stops are pinned to the date and the seam
            // so the text never lands in a weak part of the ramp.
            Positioned(
              top: photoHeight - _kFadeLeadIn,
              left: 0,
              right: 0,
              height: _kFadeLeadIn + tail,
              child: RepaintBoundary(
                child: IgnorePointer(
                  child: ValueListenableBuilder<Color>(
                    valueListenable: _tint,
                    builder: (context, color, _) => _PhotoFade(
                      color: color,
                      dateAt:
                          (_kFadeLeadIn - _kMetaBottom - _kDateBlockHeight) /
                          (_kFadeLeadIn + tail),
                      seamAt: _kFadeLeadIn / (_kFadeLeadIn + tail),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: band,
              child: const RepaintBoundary(
                child: IgnorePointer(child: _TopScrim()),
              ),
            ),
            // The header's title, filled with this photo's blurred colours.
            Positioned.fill(
              child: IgnorePointer(
                child: _PosterTitle(
                  photos: photos,
                  index: index,
                  pager: _pager,
                  posterSize: Size(size.width, photoHeight),
                ),
              ),
            ),
            Positioned(
              left: AppSizes.pageHorizontalPadding,
              right: AppSizes.pageHorizontalPadding,
              top: photoHeight - _kMetaBottom - _kDateBlockHeight,
              // Keep the meta layer free of drag Opacity saveLayers so the
              // live-blended serif glyphs react frame-by-frame to the photo
              // sliding underneath.
              child: RepaintBoundary(
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.2,
                  child: _PosterMeta(
                    controller: widget.controller,
                    photos: photos,
                    index: index,
                    pager: _pager,
                    posterSize: Size(size.width, photoHeight),
                    entrance: _revealStarted,
                  ),
                ),
              ),
            ),
            Positioned(
              top: photoHeight,
              left: 0,
              right: 0,
              bottom: 0,
              child: RepaintBoundary(
                child: _RecentSection(
                  controller: widget.controller,
                  photos: photos,
                  loading: _loadingRecent,
                  onScroll: _onRecentScroll,
                  index: index,
                  strip: _strip,
                  bottomInset: navInset,
                  onSelect: _selectPage,
                  onBrowseAll: widget.onBrowseAll,
                  onThumbSide: (side) => _thumbSide = side,
                  entrance: _revealStarted,
                  entranceDone: _entranceDone,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Fades the photo into the sheet colour above the seam, and all the way below
/// it. [dateAt] and [seamAt] are fractions of the band, so the ramp keeps the
/// same relationship to the text on every window height.
class _PhotoFade extends StatelessWidget {
  const _PhotoFade({
    required this.color,
    required this.dateAt,
    required this.seamAt,
  });

  final Color color;
  final double dateAt;
  final double seamAt;

  @override
  Widget build(BuildContext context) {
    final dateStop = dateAt.clamp(0.05, 0.85);
    final seamStop = math.max(seamAt, dateStop + 0.05).clamp(0.1, 0.95);
    return DecoratedBox(
      key: const ValueKey('poster-photo-fade'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0),
            color.withValues(alpha: 0.58),
            color.withValues(alpha: 0.76),
            color,
          ],
          stops: [0, dateStop, seamStop, 1],
        ),
      ),
    );
  }
}

/// The sheet under the photo. Its top colour is the photo's own last colour,
/// so the fade above it is invisible; it deepens towards the page bottom.
class _Field extends StatelessWidget {
  const _Field({required this.color, required this.flatUntil});

  final Color color;

  /// Fraction of the page where the sheet may start deepening. Above it the
  /// sheet holds the sampled colour, because the photo is still fading into
  /// that exact value.
  final double flatUntil;

  @override
  Widget build(BuildContext context) {
    final flat = flatUntil.clamp(0.0, 0.98);
    return DecoratedBox(
      key: const ValueKey('poster-field'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color, color, Color.lerp(color, Colors.black, 0.72)!],
          stops: [0, flat, 1],
        ),
      ),
    );
  }
}

/// The photo carousel itself, inside the top two thirds.
///
/// Uses a transparent [PageView] on top for native paging physics, taps and
/// accessibility, while rendering a continuous borderless transition stage
/// underneath: a focus pull. As the finger drags in either direction the
/// outgoing photo defocuses lightly, the incoming one comes into focus, and
/// the seam between them is a moving depth-of-field band — heavily blurred,
/// slightly bent, with the two photos' colours bleeding into each other.
class _PosterPager extends StatefulWidget {
  const _PosterPager({
    required this.photos,
    required this.pager,
    required this.currentIndex,
    required this.frost,
    required this.onPageChanged,
    required this.revealIndex,
    required this.revealDone,
    required this.onRevealStarted,
    required this.onRevealed,
    required this.onOpen,
  });

  final List<AlbumPhoto> photos;
  final PageController pager;
  final int currentIndex;
  final PosterEdgeFrost frost;
  final ValueChanged<int> onOpen;
  final ValueChanged<int> onPageChanged;
  final int revealIndex;
  final bool revealDone;
  final VoidCallback onRevealStarted;
  final VoidCallback onRevealed;

  @override
  State<_PosterPager> createState() => _PosterPagerState();
}

class _PosterPagerState extends State<_PosterPager>
    with SingleTickerProviderStateMixin {
  /// Smoothed horizontal speed of the photo, px/ms. Fed by scroll updates and
  /// decayed by [_decay], so holding the finger still lets the motion blur go.
  final ValueNotifier<double> _speed = ValueNotifier(0);
  late final Ticker _decay = createTicker(_onDecayTick);
  Duration _lastTick = Duration.zero;
  final Stopwatch _clock = Stopwatch();
  double _lastScrollMs = 0;

  /// Speed falls to 1/e in this long once updates stop.
  static const double _decayMs = 120;

  @override
  void dispose() {
    _decay.dispose();
    _speed.dispose();
    super.dispose();
  }

  void _feedSpeed(double pxPerMs) {
    _speed.value += (pxPerMs - _speed.value) * 0.3;
    if (!_decay.isActive) {
      _lastTick = Duration.zero;
      _decay.start();
    }
  }

  void _onDecayTick(Duration elapsed) {
    final dt = (elapsed - _lastTick).inMicroseconds / 1000.0;
    _lastTick = elapsed;
    final next = _speed.value * math.exp(-dt / _decayMs);
    if (next < 0.01) {
      _speed.value = 0;
      _decay.stop();
    } else {
      _speed.value = next;
    }
  }

  /// Speed is measured from scroll deltas over wall-clock time, so the drag
  /// and the settle after release are treated alike.
  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification) {
      _clock
        ..reset()
        ..start();
      _lastScrollMs = 0;
      return false;
    }
    if (n is! ScrollUpdateNotification) return false;
    final now = _clock.elapsedMicroseconds / 1000.0;
    final dt = now - _lastScrollMs;
    _lastScrollMs = now;
    // A gap this long means the finger paused; don't read it as slow motion.
    if (dt > 0 && dt < 100) _feedSpeed((n.scrollDelta ?? 0).abs() / dt);
    return false;
  }

  Widget _buildImage(int i, {required bool withHero, bool frost = false}) {
    final img = _PosterImage(
      photo: widget.photos[i],
      frost: frost ? widget.frost : null,
      reveal: !widget.revealDone && i == widget.revealIndex,
      onRevealStarted: widget.onRevealStarted,
      onRevealed: widget.onRevealed,
    );
    if (!withHero) return img;
    return Hero(
      tag: 'poster-photo-${widget.photos[i].id}',
      transitionOnUserGestures: true,
      flightShuttleBuilder: photoHeroShuttle,
      child: img,
    );
  }

  ImageProvider<Object>? _providerFor(int i) {
    final preview = widget.photos[i].preview;
    if (preview == null) return null;
    return posterImageResolver(
      id: widget.photos[i].id,
      profile: preview.profile,
      url: preview.url,
    );
  }

  String? _pyramidKeyFor(int i) {
    final preview = widget.photos[i].preview;
    return preview == null ? null : '${widget.photos[i].id}|${preview.profile}';
  }

  Widget _buildStage(double width) {
    final photos = widget.photos;
    final pager = widget.pager;
    final maxIdx = photos.length - 1;
    final rawPage = pager.hasClients && pager.position.haveDimensions
        ? (pager.page ?? widget.currentIndex.toDouble())
        : widget.currentIndex.toDouble();
    final clamped = rawPage.clamp(0.0, maxIdx.toDouble());
    final overscroll = rawPage - clamped;
    final idxA = clamped.floor().clamp(0, maxIdx);
    final idxB = math.min(idxA + 1, maxIdx);
    final frac = idxA == idxB ? 0.0 : (clamped - idxA);
    final rubberX = -overscroll * width * 0.28;
    final reduced = Motion.reduced(context);

    // At rest: paint only the active photo with its own frosted edges and
    // keep the Hero intact. Overscroll at either end still defocuses a
    // little, so the edge reads as "no further" rather than a dead stop.
    if (frac <= 0.0005 || frac >= 0.9995) {
      final activeIdx = frac >= 0.9995 ? idxB : idxA;
      final active = _buildImage(activeIdx, withHero: true, frost: true);
      if (rubberX.abs() < 0.05) return active;
      final overBlur = reduced
          ? 0.0
          : math.min(
              kPosterSwipeMaxOverscrollBlur,
              overscroll.abs() * kPosterSwipeOverscrollBlurGain,
            );
      return ClipRect(
        child: _BlurredPosterSlide(
          key: const ValueKey('poster-overscroll'),
          blurSigma: overBlur,
          scale: 1,
          offsetX: rubberX,
          child: active,
        ),
      );
    }

    // Reduced motion: no blur or movement, the next photo simply fades in.
    if (reduced) {
      return Stack(
        key: const ValueKey('poster-swipe-reduced'),
        fit: StackFit.expand,
        children: [
          _buildImage(idxA, withHero: false, frost: true),
          Opacity(
            opacity: frac,
            child: _buildImage(idxB, withHero: false, frost: true),
          ),
        ],
      );
    }

    final env = posterSwipeEnvelope(frac);
    final extraBlur =
        posterSwipeVelocityBlur(_speed.value) +
        math.min(
          kPosterSwipeMaxOverscrollBlur,
          overscroll.abs() * kPosterSwipeOverscrollBlurGain,
        );
    final blurA = posterSwipeOutgoingBlur(frac) + extraBlur;
    final blurB = posterSwipeIncomingBlur(frac) + extraBlur;
    final seamBlur = kPosterSwipeSeamBlurSigma * env;
    final scaleA = 1.0 + _smooth(frac) * kPosterSwipeScaleBoost;
    final scaleB = 1.0 + _smooth(1.0 - frac) * kPosterSwipeScaleBoost;
    final movePx = width * kPosterSwipeParallaxRatio;
    final offsetA = -frac * movePx + rubberX;
    final offsetB = (1.0 - frac) * movePx + rubberX;
    final feather = width * kPosterSwipeFeatherRatio;
    final seamCenter = posterSwipeSeamCenter(
      viewportWidth: width,
      featherWidth: feather,
      frac: frac,
    );

    final frame = PosterSwipeFrame(
      frac: frac,
      blurA: blurA,
      blurB: blurB,
      seamBlur: seamBlur,
      scaleA: scaleA,
      scaleB: scaleB,
      offsetA: offsetA,
      offsetB: offsetB,
      seamCenter: seamCenter,
      feather: feather,
      band: width * kPosterSwipeBlurBandRatio,
      wobble: width * kPosterSwipeWobbleRatio * env,
      glow: env,
    );

    // Widget fallback for the first frames before the shader or textures are
    // ready. ImageFilter can't vary blur per pixel, so both photos take
    // roughly what the seam band would give them; the cross-fade band is the
    // same as the shader's.
    final fallbackSeam = seamBlur * 0.6;
    final widgetFallback = ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _BlurredPosterSlide(
            key: const ValueKey('poster-swipe-a'),
            blurSigma: blurA + fallbackSeam,
            scale: scaleA,
            offsetX: offsetA,
            child: _buildImage(idxA, withHero: false),
          ),
          ShaderMask(
            key: const ValueKey('poster-seam-mask'),
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => ui.Gradient.linear(
              Offset(seamCenter - feather * 0.5, 0),
              Offset(seamCenter + feather * 0.5, 0),
              const [
                Color(0x00000000),
                Color(0x1A000000),
                Color(0x80000000),
                Color(0xE6000000),
                Color(0xFF000000),
              ],
              const [0.0, 0.25, 0.5, 0.75, 1.0],
              TileMode.clamp,
            ),
            child: _BlurredPosterSlide(
              key: const ValueKey('poster-swipe-b'),
              blurSigma: blurB + fallbackSeam,
              scale: scaleB,
              offsetX: offsetB,
              child: _buildImage(idxB, withHero: false),
            ),
          ),
        ],
      ),
    );

    return PosterSwipeShaderStage(
      key: const ValueKey('poster-swipe-stage'),
      providerA: _providerFor(idxA),
      providerB: _providerFor(idxB),
      pyramidKeyA: _pyramidKeyFor(idxA),
      pyramidKeyB: _pyramidKeyFor(idxB),
      frame: frame,
      frost: widget.frost,
      fallback: widgetFallback,
    );
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.photos;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(1.0, constraints.maxWidth);
        return Stack(
          fit: StackFit.expand,
          children: [
            if (photos.isNotEmpty)
              IgnorePointer(
                child: AnimatedBuilder(
                  animation: Listenable.merge([widget.pager, _speed]),
                  builder: (context, _) => _buildStage(width),
                ),
              ),
            NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: PageView.builder(
                key: const ValueKey('poster-pages'),
                controller: widget.pager,
                itemCount: photos.length,
                onPageChanged: widget.onPageChanged,
                // Tap the photo → viewer (§4.2 Poster). The frame flies as a
                // Hero from the settled visual layer above.
                itemBuilder: (context, i) => Semantics(
                  button: true,
                  label: '查看大图',
                  child: GestureDetector(
                    key: ValueKey('poster-open-$i'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.onOpen(i),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _BlurredPosterSlide extends StatelessWidget {
  const _BlurredPosterSlide({
    super.key,
    required this.blurSigma,
    required this.scale,
    required this.offsetX,
    required this.child,
  });

  final double blurSigma;
  final double scale;
  final double offsetX;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    Widget content = child;
    if (blurSigma > 0.05) {
      content = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(
          sigmaX: blurSigma,
          sigmaY: blurSigma,
          tileMode: TileMode.clamp,
        ),
        child: content,
      );
    }
    return Transform.translate(
      offset: Offset(offsetX, 0),
      child: Transform.scale(scale: scale, child: content),
    );
  }
}

/// Paints the shell header's title (see [posterTitleSlot]) in the frosted
/// fill, at exactly the place the header laid it out.
///
/// The header reports a global rect; turning it into this page's coordinates
/// needs every ancestor laid out, so it happens after the frame, never in
/// build (an ancestor mid-animation may not have a size yet).
class _PosterTitle extends StatefulWidget {
  const _PosterTitle({
    required this.photos,
    required this.index,
    required this.pager,
    required this.posterSize,
  });

  final List<AlbumPhoto> photos;
  final int index;
  final PageController pager;
  final Size posterSize;

  @override
  State<_PosterTitle> createState() => _PosterTitleState();
}

class _PosterTitleState extends State<_PosterTitle> {
  Offset? _origin;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    posterTitleSlot.addListener(_locate);
    _locate();
  }

  @override
  void dispose() {
    posterTitleSlot.removeListener(_locate);
    super.dispose();
  }

  void _locate() {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final slot = posterTitleSlot.value;
      final box = context.findRenderObject();
      Offset? origin;
      if (slot != null && box is RenderBox && box.attached && box.hasSize) {
        origin = box.globalToLocal(slot.rect.topLeft);
      }
      if (origin != _origin) setState(() => _origin = origin);
    });
  }

  static ImageProvider? _provider(AlbumPhoto? photo) {
    final preview = photo?.preview;
    if (photo == null || preview == null) return null;
    return posterImageFor(
      id: photo.id,
      profile: preview.profile,
      url: preview.url,
    );
  }

  static Object? _slice(AlbumPhoto? photo) {
    final preview = photo?.preview;
    return photo == null || preview == null
        ? null
        : '${photo.id}|${preview.profile}';
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.photos;
    final index = widget.index;
    final slot = posterTitleSlot.value;
    final origin = _origin;
    final photo = photos.isEmpty ? null : photos[index];
    final provider = _provider(photo);
    // Always a full-size box, so this layer has a size to convert against.
    if (slot == null || origin == null || provider == null) {
      return const SizedBox.expand();
    }
    final prev = index > 0 ? photos[index - 1] : null;
    final next = index + 1 < photos.length ? photos[index + 1] : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: origin.dx,
          top: origin.dy,
          width: slot.rect.width,
          child: FrostedPosterText(
            key: const ValueKey('poster-header-title'),
            text: slot.text,
            style: slot.style,
            overflow: TextOverflow.ellipsis,
            provider: provider,
            posterSize: widget.posterSize,
            origin: origin,
            frosted: posterDateFrosted && DepthEffects.blur(context),
            specularHighlight: false,
            sliceKey: _slice(photo),
            pager: widget.pager,
            pageIndex: index,
            prevProvider: _provider(prev),
            prevSliceKey: _slice(prev),
            nextProvider: _provider(next),
            nextSliceKey: _slice(next),
          ),
        ),
      ],
    );
  }
}

/// Darkens the frosted part of the photo behind the status bar and title.
class _TopScrim extends StatelessWidget {
  const _TopScrim();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    key: ValueKey('poster-top-frost'),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0x57000000),
          Color(0x42000000),
          Color(0x21000000),
          Color(0x0A000000),
          Color(0x00000000),
        ],
        stops: [0, 0.18, 0.46, 0.74, 1],
      ),
    ),
  );
}

class _PosterImage extends StatelessWidget {
  const _PosterImage({
    required this.photo,
    this.frost,
    this.reveal = false,
    this.onRevealStarted,
    this.onRevealed,
  });

  final AlbumPhoto photo;
  final PosterEdgeFrost? frost;

  /// Play the develop-in when this photo's first frame arrives.
  final bool reveal;
  final VoidCallback? onRevealStarted;
  final VoidCallback? onRevealed;

  @override
  Widget build(BuildContext context) {
    final preview = photo.preview;
    if (preview == null) {
      // Nothing will ever load: do not hold the entrance open for it.
      if (reveal) _skipReveal();
      return const ColoredBox(
        key: ValueKey('poster-image'),
        color: Color(0xFF141414),
        child: SizedBox.expand(),
      );
    }
    final provider = posterImageResolver(
      id: photo.id,
      profile: preview.profile,
      url: preview.url,
    );
    final frost = this.frost;
    return ColoredBox(
      key: const ValueKey('poster-image'),
      color: const Color(0xFF141414),
      // The develop scales the photo down from 1.05; keep the overshoot
      // inside this page instead of over its neighbour.
      child: ClipRect(
        child: Image(
          image: provider,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          // `frame` stays null until the first frame is decoded, then
          // carries its index. `wasSynchronouslyLoaded` is true when the
          // image was already decoded in memory. Either way the reveal gets
          // `loaded` only once there is a picture to develop.
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            final loaded = frame != null || wasSynchronouslyLoaded;
            final photoFrame = frost != null && loaded
                ? PosterSwipeShaderStage.still(
                    provider: provider,
                    pyramidKey: '${photo.id}|${preview.profile}',
                    frost: frost,
                    fallback: child,
                  )
                : child;
            if (!reveal) return photoFrame;
            return _PosterReveal(
              loaded: loaded,
              onStart: onRevealStarted,
              onDone: onRevealed,
              child: photoFrame,
            );
          },
          errorBuilder: (context, error, stackTrace) {
            if (reveal) _skipReveal();
            return const SizedBox.expand();
          },
        ),
      ),
    );
  }

  void _skipReveal() {
    final done = onRevealed;
    if (done == null) return;
    // Called from build: report after the frame, not during it.
    WidgetsBinding.instance.addPostFrameCallback((_) => done());
  }
}

/// The opening photo's entrance (§5.4 "connect → poster"): hidden until its
/// first frame is decoded, then over [Motion.develop] on the emphasised
/// curve it scales 1.05 → 1 while exposure and saturation come up like a
/// print in the developer tray; opacity reaches full in the first 30 %.
///
/// The controller only starts on [loaded], so the animation can never run
/// ahead of the image. It also waits while its tickers are muted (the
/// connect tab is behind another tab), so a photo that lands while the user
/// is elsewhere still develops when they come back instead of being skipped
/// in the background. Reduced motion keeps a 150 ms fade.
class _PosterReveal extends StatefulWidget {
  const _PosterReveal({
    required this.loaded,
    required this.child,
    this.onStart,
    this.onDone,
  });

  final bool loaded;
  final Widget child;
  final VoidCallback? onStart;
  final VoidCallback? onDone;

  @override
  State<_PosterReveal> createState() => _PosterRevealState();
}

class _PosterRevealState extends State<_PosterReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: Motion.develop,
  );

  /// The forward has been scheduled; never schedule twice.
  bool _scheduled = false;
  bool _tickerEnabled = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _controller.duration = Motion.reduced(context)
        ? Motion.reducedFade
        : Motion.develop;
    _maybeStart();
  }

  @override
  void didUpdateWidget(_PosterReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    _maybeStart();
  }

  void _maybeStart() {
    if (_scheduled || !widget.loaded || !_tickerEnabled) return;
    _scheduled = true;
    // Start after this frame: the decoded image is laid out and painted
    // hidden first, so the first visible frame is the animation's first
    // frame rather than a fully exposed flash.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onStart?.call();
      _controller.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted) widget.onDone?.call();
      });
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        // Same structure in every state, so the image never remounts
        // between "waiting" and "developing".
        final raw = _controller.value;
        final t = reduced ? raw : Motion.emph.transform(raw);
        final opacity = reduced ? raw : (raw / 0.3).clamp(0.0, 1.0);
        final scale = reduced ? 1.0 : 1.05 - 0.05 * t;
        return Opacity(
          key: const ValueKey('poster-reveal'),
          opacity: opacity,
          child: Transform.scale(
            scale: scale,
            child: ColorFiltered(
              colorFilter: ColorFilter.matrix(
                reduced || raw >= 1 ? _kIdentityMatrix : developMatrix(t),
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

const List<double> _kIdentityMatrix = [
  1, 0, 0, 0, 0, //
  0, 1, 0, 0, 0, //
  0, 0, 1, 0, 0, //
  0, 0, 0, 1, 0,
];

class _PosterMeta extends StatelessWidget {
  const _PosterMeta({
    required this.controller,
    required this.photos,
    required this.index,
    required this.pager,
    required this.posterSize,
    this.entrance = true,
  });

  final CameraController controller;
  final List<AlbumPhoto> photos;
  final int index;
  final PageController pager;
  final Size posterSize;

  /// Plays the connection entrance ([_Entrance]) once this turns true.
  final bool entrance;

  String get _date {
    if (photos.isEmpty) return '';
    final date = photos[index].bucketDate ?? DateTime.now();
    return '${date.month}/${date.day}';
  }

  @override
  Widget build(BuildContext context) {
    final photo = photos.isEmpty ? null : photos[index];
    final preview = photo?.preview;
    return ListenableBuilder(
      listenable: controller.photoMeta,
      builder: (context, _) {
        // The serif line only takes room when the photo has a lens model or
        // the exposure fallback that replaces one. While its EXIF is still
        // being read the room is kept, so a photo that does have a line
        // doesn't push the date up when it arrives.
        final key = preview == null ? null : '${photo!.id}|${preview.profile}';
        final meta = controller.photoMeta;
        final hasSerifLine =
            key != null &&
            (!meta.isResolved(key) ||
                photoExifHasSecondLine(meta.exifFor(key)));
        return TweenAnimationBuilder<double>(
          tween: Tween(end: hasSerifLine ? 1 : 0),
          duration: Motion.of(context, Motion.move),
          curve: Motion.settle,
          builder: (context, lensT, _) => _block(context, lensT),
        );
      },
    );
  }

  Widget _block(BuildContext context, double lensT) {
    final photo = photos.isEmpty ? null : photos[index];
    final preview = photo?.preview;
    final blockHeight =
        _kDateBlockHeight - (_kLensLineHeight + _kLensInfoGap) * (1 - lensT);
    final prevPhoto = index > 0 && index - 1 < photos.length
        ? photos[index - 1]
        : null;
    final prevPreview = prevPhoto?.preview;
    final nextPhoto = index + 1 < photos.length ? photos[index + 1] : null;
    final nextPreview = nextPhoto?.preview;
    // The frosted fill needs each line's top-left inside the poster. The block
    // is pinned there and lays its text out from the top, so both the layout
    // and the shaders read the same values.
    final origin = Offset(
      _kMetaSide,
      posterSize.height - _kMetaBottom - blockHeight,
    );
    final lensOrigin = Offset(
      _kMetaSide,
      origin.dy + _kDateLineHeight + _kDateLensGap,
    );
    // The slot keeps its full height and the content sits on its bottom
    // edge: a photo with neither a lens nor exposure drops the date toward
    // the readout, and the readout and the action beside it stay put.
    return SizedBox(
      height: _kDateBlockHeight,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: _content(
          context,
          lensT,
          blockHeight,
          photo,
          preview,
          prevPhoto,
          prevPreview,
          nextPhoto,
          nextPreview,
          origin,
          lensOrigin,
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    double lensT,
    double blockHeight,
    AlbumPhoto? photo,
    DlnaRes? preview,
    AlbumPhoto? prevPhoto,
    DlnaRes? prevPreview,
    AlbumPhoto? nextPhoto,
    DlnaRes? nextPreview,
    Offset origin,
    Offset lensOrigin,
  ) {
    return SizedBox(
      height: blockHeight,
      child: Row(
        // The action is the footer of the info stack: its bottom edge lands on
        // the details' bottom edge, beside it rather than below it.
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Entrance.rise(
                  play: entrance,
                  at: _Entrance.date,
                  offset: const Offset(0, 18),
                  child: preview != null
                      ? Transform.translate(
                          offset: const Offset(-_kDateOpticalTrim, 0),
                          child: FrostedPosterText(
                            key: const ValueKey('poster-date'),
                            text: _date,
                            style: const TextStyle(
                              fontFamily: kPosterSerifFamily,
                              fontFamilyFallback: kPosterSerifFallback,
                              fontSize: _kDateSize,
                              fontWeight: FontWeight.w400,
                              height: 1.02,
                              letterSpacing: 0.5,
                            ),
                            provider: posterImageFor(
                              id: photo!.id,
                              profile: preview.profile,
                              url: preview.url,
                            ),
                            posterSize: posterSize,
                            origin: Offset(
                              origin.dx - _kDateOpticalTrim,
                              origin.dy,
                            ),
                            frosted:
                                posterDateFrosted && DepthEffects.blur(context),
                            specularHighlight:
                                posterDateFrosted && DepthEffects.blur(context),
                            sliceKey: '${photo.id}|${preview.profile}',
                            pager: pager,
                            pageIndex: index,
                            prevProvider: prevPreview == null
                                ? null
                                : posterImageFor(
                                    id: prevPhoto!.id,
                                    profile: prevPreview.profile,
                                    url: prevPreview.url,
                                  ),
                            prevSliceKey: prevPreview == null
                                ? null
                                : '${prevPhoto!.id}|${prevPreview.profile}',
                            nextProvider: nextPreview == null
                                ? null
                                : posterImageFor(
                                    id: nextPhoto!.id,
                                    profile: nextPreview.profile,
                                    url: nextPreview.url,
                                  ),
                            nextSliceKey: nextPreview == null
                                ? null
                                : '${nextPhoto!.id}|${nextPreview.profile}',
                          ),
                        )
                      : Text(
                          _date,
                          key: const ValueKey('poster-date'),
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(
                            color: AppColors.ink,
                            fontSize: _kDateSize,
                            height: 1.02,
                          ),
                        ),
                ),
                const SizedBox(height: _kDateLensGap),
                Expanded(
                  child: _Entrance.rise(
                    play: entrance,
                    at: _Entrance.lens,
                    offset: const Offset(0, 14),
                    child: _PosterMetaLine(
                      controller: controller,
                      photo: photo,
                      prevPhoto: prevPhoto,
                      nextPhoto: nextPhoto,
                      pager: pager,
                      pageIndex: index,
                      posterSize: posterSize,
                      lensOrigin: lensOrigin,
                      lensT: lensT,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (photo != null) ...[
            _Entrance.rise(
              play: entrance,
              at: _Entrance.pill,
              offset: const Offset(0, 12),
              child: ListenableBuilder(
                listenable: controller.selectionChanges,
                builder: (context, _) {
                  final selected = controller.isPhotoSelected(photo.id);
                  return CircleIconButton(
                    key: const ValueKey('poster-select-photo'),
                    icon: AppGlyph.select,
                    tooltip: selected ? '移出待下载队列' : '加入待下载队列',
                    size: 40,
                    lightGlass: true,
                    glyph: AnimatedSwitcher(
                      duration: Motion.of(context, Motion.fast),
                      child: GlyphIcon(
                        selected ? AppGlyph.check : AppGlyph.select,
                        key: ValueKey(selected),
                        size: 20,
                      ),
                    ),
                    onPressed: controller.isConnected
                        ? () {
                            HapticFeedback.selectionClick();
                            controller.togglePhotoSelection(photo);
                          }
                        : null,
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
          ],
          _Entrance.rise(
            play: entrance,
            at: _Entrance.pill,
            offset: const Offset(0, 12),
            scale: 0.9,
            child: AnimatedOpacity(
              // §5.8 "connection lost": nothing can be imported until the
              // camera is back, so the action dims and stops answering.
              opacity: controller.isConnected ? 1 : 0.4,
              duration: Motion.of(context, Motion.fast),
              child: GlassPill(
                key: const ValueKey('poster-import'),
                semanticLabel: '导入当前照片',
                light: true,
                onTap: photo == null || !controller.isConnected
                    ? null
                    : () => startPhotoDownloadFlow(context, controller, [
                        photo,
                      ], import: true),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlyphIcon(AppGlyph.arrow, size: 15, color: AppColors.ink),
                    SizedBox(width: 6),
                    Text('导入', style: GlassPill.labelStyle),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The lens and camera readout under the date.
///
/// The lens is a second frosted serif line, so the two most distinctive parts
/// of the frame — when and with what — share the same photo-derived colour.
/// When the camera did not record a lens model, that line carries the exposure
/// (`ISO400 1/80 F5.6`) instead and the small line below keeps only the clock
/// time. Its column is narrower than the poster because the import action
/// shares the bottom row; a line that is too long is scaled down by a
/// [FittedBox] instead of ending in an ellipsis. The details stay in the small
/// sans line below, whose bottom edge is also the pill's. Both read the EXIF of
/// the same `JPEG_SM` preview the poster is already painting, so a swiped-to
/// photo gains its readout without another transfer. Photos without EXIF leave
/// the readout blank.
class _PosterMetaLine extends StatefulWidget {
  const _PosterMetaLine({
    required this.controller,
    required this.photo,
    required this.prevPhoto,
    required this.nextPhoto,
    required this.pager,
    required this.pageIndex,
    required this.posterSize,
    required this.lensOrigin,
    required this.lensT,
  });

  final CameraController controller;
  final AlbumPhoto? photo;
  final AlbumPhoto? prevPhoto;
  final AlbumPhoto? nextPhoto;
  final PageController pager;
  final int pageIndex;
  final Size posterSize;

  /// Top-left of the second (serif) line: the lens, or the exposure that
  /// replaces it when the camera recorded no lens model.
  final Offset lensOrigin;

  /// 1 when the serif line has its room, 0 when it is collapsed.
  final double lensT;

  @override
  State<_PosterMetaLine> createState() => _PosterMetaLineState();
}

class _PosterMetaLineState extends State<_PosterMetaLine> {
  static String? _keyFor(AlbumPhoto? photo) {
    final preview = photo?.preview;
    return preview == null ? null : '${photo!.id}|${preview.profile}';
  }

  @override
  void initState() {
    super.initState();
    _requestMeta();
  }

  @override
  void didUpdateWidget(_PosterMetaLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_keyFor(oldWidget.photo) != _keyFor(widget.photo)) {
      _requestMeta();
    }
  }

  void _requestMeta() {
    final preview = widget.photo?.preview;
    final key = _keyFor(widget.photo);
    if (key == null || preview == null) return;
    unawaited(widget.controller.photoMeta.ensure(key: key, url: preview.url));
  }

  @override
  Widget build(BuildContext context) {
    final key = _keyFor(widget.photo);
    final preview = widget.photo?.preview;
    final prevPreview = widget.prevPhoto?.preview;
    final nextPreview = widget.nextPhoto?.preview;
    return ListenableBuilder(
      listenable: widget.controller.photoMeta,
      builder: (context, _) {
        final exif = key == null
            ? null
            : widget.controller.photoMeta.exifFor(key);
        final lens = photoExifLensLine(exif);
        // Without a lens model the serif line carries the exposure instead,
        // and the small line below keeps only the clock time.
        final secondary = lens ?? photoExifExposureLine(exif);
        final camera = lens != null
            ? photoExifCameraLine(exif)
            : photoExifTimeLine(exif);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: _kLensLineHeight * widget.lensT,
              child: secondary != null && preview != null && widget.lensT > 0
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.topLeft,
                      child: FrostedPosterText(
                        key: ValueKey(
                          lens != null ? 'poster-lens' : 'poster-exposure',
                        ),
                        text: secondary,
                        style: _kLensStyle,
                        provider: posterImageFor(
                          id: widget.photo!.id,
                          profile: preview.profile,
                          url: preview.url,
                        ),
                        posterSize: widget.posterSize,
                        origin: widget.lensOrigin,
                        frosted:
                            posterDateFrosted && DepthEffects.blur(context),
                        specularHighlight:
                            posterDateFrosted && DepthEffects.blur(context),
                        sliceKey: '${widget.photo!.id}|${preview.profile}',
                        pager: widget.pager,
                        pageIndex: widget.pageIndex,
                        prevProvider: prevPreview == null
                            ? null
                            : posterImageFor(
                                id: widget.prevPhoto!.id,
                                profile: prevPreview.profile,
                                url: prevPreview.url,
                              ),
                        prevSliceKey: prevPreview == null
                            ? null
                            : '${widget.prevPhoto!.id}|${prevPreview.profile}',
                        nextProvider: nextPreview == null
                            ? null
                            : posterImageFor(
                                id: widget.nextPhoto!.id,
                                profile: nextPreview.profile,
                                url: nextPreview.url,
                              ),
                        nextSliceKey: nextPreview == null
                            ? null
                            : '${widget.nextPhoto!.id}|${nextPreview.profile}',
                      ),
                    )
                  : null,
            ),
            SizedBox(height: _kLensInfoGap * widget.lensT),
            const Spacer(),
            if (camera != null)
              Text(
                camera,
                key: const ValueKey('poster-meta'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: _kSubSize,
                  height: 1.3,
                  letterSpacing: 0.2,
                  color: AppColors.ink.withValues(alpha: 0.82),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _RecentSection extends StatelessWidget {
  const _RecentSection({
    required this.controller,
    required this.photos,
    required this.loading,
    required this.onScroll,
    required this.index,
    required this.strip,
    required this.bottomInset,
    required this.onSelect,
    required this.onBrowseAll,
    required this.onThumbSide,
    this.entrance = true,
    this.entranceDone = true,
  });

  /// Plays the cascade once this turns true: heading, then each tile.
  final bool entrance;

  /// The cascade has played; tiles built later appear at rest.
  final bool entranceDone;

  final List<AlbumPhoto> photos;
  final int index;
  final CameraController controller;
  final ScrollController strip;
  final bool loading;
  final NotificationListenerCallback<ScrollNotification> onScroll;
  final double bottomInset;
  final ValueChanged<int> onSelect;
  final VoidCallback? onBrowseAll;

  /// Reports the square the strip actually got, so the carousel can scroll it
  /// to the right offset without guessing the heading's height.
  final ValueChanged<double> onThumbSide;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Entrance.rise(
            play: entrance,
            at: _Entrance.heading,
            offset: const Offset(0, 14),
            child: AppSectionHead(
              title: '最近拍摄',
              hint: loading ? '加载中…' : null,
              large: true,
              padding: const EdgeInsets.fromLTRB(
                AppSizes.pageHorizontalPadding,
                14,
                AppSizes.pageHorizontalPadding,
                10,
              ),
              // The heading sits on the photo's field colour, not the canvas.
              titleColor: AppColors.ink,
              hintColor: AppColors.ink.withValues(alpha: 0.62),
              trailing: AppTextButton(
                key: const ValueKey('recent-browse-all'),
                label: '查看全部',
                color: AppColors.ink,
                flat: true,
                height: 30,
                // Only the left side is padded: the link's own content has to end
                // on the page gutter, like it does in the design, instead of
                // sitting 8dp inside it.
                padding: const EdgeInsets.only(left: 10),
                onPressed: onBrowseAll,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '查看全部',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(width: 2),
                    GlyphIcon(AppGlyph.chevron, size: 16),
                  ],
                ),
              ),
            ),
          ),
          // The strip takes whatever the heading leaves; its tiles stay square
          // and capped, so a short window shrinks the strip instead of
          // overflowing the column.
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final side = constraints.maxHeight.clamp(64.0, 168.0);
                // Use a few physical-size buckets so small layout changes
                // don't invalidate the decoded images in the strip.
                final pixels = side * MediaQuery.devicePixelRatioOf(context);
                final decodeWidth = ((pixels / 80).ceil() * 80).clamp(
                  160,
                  kThumbDecodeWidth,
                );
                onThumbSide(side);
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    height: side,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: onScroll,
                      child: ListView.builder(
                        key: const ValueKey('recent-strip'),
                        controller: strip,
                        scrollDirection: Axis.horizontal,
                        itemExtent: side + _kRecentGap,
                        scrollCacheExtent: ScrollCacheExtent.pixels(
                          (side + _kRecentGap) * 2,
                        ),
                        padding: const EdgeInsetsDirectional.only(
                          start: _kMetaSide,
                          end: _kMetaSide - _kRecentGap,
                        ),
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        itemCount: photos.length,
                        findChildIndexCallback: (key) {
                          final id = (key as ValueKey<String>).value;
                          final i = photos.indexWhere(
                            (photo) => photo.id == id,
                          );
                          return i < 0 ? null : i;
                        },
                        itemBuilder: (context, i) {
                          return _RecentThumb(
                            key: ValueKey(photos[i].id),
                            controller: controller,
                            photo: photos[i],
                            index: i,
                            side: side,
                            decodeWidth: decodeWidth,
                            selected: i == index,
                            onTap: () => onSelect(i),
                            entrance: entrance,
                            entranceDone: entranceDone,
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentThumb extends StatefulWidget {
  const _RecentThumb({
    super.key,
    required this.controller,
    required this.photo,
    required this.index,
    required this.side,
    required this.decodeWidth,
    required this.selected,
    required this.onTap,
    required this.entrance,
    required this.entranceDone,
  });

  final CameraController controller;
  final AlbumPhoto photo;
  final int index;
  final double side;
  final int decodeWidth;
  final bool selected;
  final VoidCallback onTap;
  final bool entrance;
  final bool entranceDone;

  @override
  State<_RecentThumb> createState() => _RecentThumbState();
}

class _RecentThumbState extends State<_RecentThumb>
    with AutomaticKeepAliveClientMixin<_RecentThumb> {
  static const _radius = BorderRadius.all(Radius.circular(16));

  // Keep the initial strip warm for back-scrolling, without retaining a
  // decoded image for every tile revealed by pagination.
  @override
  bool get wantKeepAlive => widget.index < _kRecentBatch;

  @override
  void didUpdateWidget(_RecentThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) updateKeepAlive();
  }

  late final int? _entranceIndex =
      !widget.entranceDone && widget.index < _Entrance.tiles
      ? widget.index
      : null;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final photo = widget.photo;
    final preview = photo.preview;
    final selected = widget.selected;
    final tile = Semantics(
      key: ValueKey('recent-photo-${widget.index}'),
      button: true,
      selected: selected,
      label: '照片 ${photo.filename}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPress: () {
          HapticFeedback.selectionClick();
          widget.controller.togglePhotoSelection(photo);
        },
        child: SizedBox.square(
          dimension: widget.side,
          child: ClipRRect(
            borderRadius: _radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: AppColors.raised),
                if (preview != null)
                  Image(
                    image: thumbImageFor(
                      id: photo.id,
                      profile: preview.profile,
                      url: preview.url,
                      decodeWidth: widget.decodeWidth,
                    ),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.low,
                    errorBuilder: (context, error, stackTrace) =>
                        const SizedBox.shrink(),
                  ),
                // Dim unselected tiles with a tinted scrim instead of
                // AnimatedOpacity so scrolling never allocates a saveLayer
                // per tile.
                IgnorePointer(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: selected ? 0.0 : 0.36),
                    duration: Motion.of(context, Motion.fast),
                    curve: Motion.swap,
                    builder: (context, alpha, _) => alpha <= 0.005
                        ? const SizedBox.shrink()
                        : ColoredBox(
                            color: AppColors.canvas.withValues(alpha: alpha),
                          ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: IgnorePointer(
                    child: ListenableBuilder(
                      listenable: widget.controller.selectionChanges,
                      builder: (context, _) {
                        if (!widget.controller.isPhotoSelected(photo.id)) {
                          return const SizedBox.shrink();
                        }
                        return const DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppColors.paper,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(3),
                            child: GlyphIcon(
                              AppGlyph.check,
                              size: 13,
                              color: AppColors.onPaper,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                if (selected)
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 8,
                    child: Center(child: PosterSelectionMark()),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    final i = _entranceIndex;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: _kRecentGap),
      child: i == null
          ? tile
          : _Entrance.rise(
              play: widget.entrance,
              at: _Entrance.tile(i),
              offset: const Offset(26, 0),
              scale: 0.92,
              duration: _Entrance.tileDuration,
              child: tile,
            ),
    );
  }
}
