import '../../app/app_glyphs.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_icons.dart';
import '../../app/app_theme.dart';
import '../../app/motion.dart';
import '../../core/format.dart';
import '../../core/images/thumb_image.dart';
import '../../state/album_photo.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/motion_widgets.dart';
import 'date_search_sheet.dart';
import 'photo_preview_page.dart';

/// Three columns: a wall of photographs, not a list of files.
const int _kGridColumns = 3;
const double _kGridSpacing = 4;
const double _kTileRadius = AppRadius.sm;

/// Date headings use the poster's serif, at a size that still lets three
/// rows of thumbnails share the screen with it.
const double _kHeadingSize = 34;

/// Large serif digits carry a left side bearing the sans count next to them
/// does not; the poster trims 4dp at 58pt, which is 2dp at this size.
const double _kHeadingOpticalTrim = 2;

class AlbumPage extends StatefulWidget {
  const AlbumPage({
    super.key,
    required this.controller,
    required this.onConnectRequested,
    this.scrollOffset,
    this.active = true,
  });

  final CameraController controller;
  final VoidCallback onConnectRequested;
  final ValueNotifier<double>? scrollOffset;

  /// Whether the album tab is currently the visible one. The slow-load hint is
  /// only shown while the user can see the album.
  final bool active;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage>
    with SingleTickerProviderStateMixin {
  final _scrollController = ScrollController();

  /// Date-filter swap (§5.4): the grid steps back to transparent, scrolls
  /// home while nobody can see it, then rises 8 dp back in over 210 ms.
  late final AnimationController _dateSwap = AnimationController(
    vsync: this,
    duration: Motion.fadeIn,
    value: 1,
  );
  DateTime? _lastSelectedDate;
  bool _slowHintPending = false;
  bool _viewerOpen = false;

  /// Live tile rectangles for the drag gesture. Only mounted tiles have a
  /// context, so a paint run can never select a thumbnail that is not on
  /// screen.
  final Map<String, GlobalKey> _tileKeys = {};

  /// Pointer positions are recorded from the raw pointer stream: once a long
  /// press wins the arena, the tile's own callbacks stop reporting moves, but
  /// the page-level [Listener] keeps seeing every sample of that pointer.
  final Map<int, Offset> _pointerPositions = {};

  /// The run being painted, or null when the finger is not dragging a
  /// selection. [_paintSelected] is the value applied to every tile crossed.
  bool? _paintSelected;
  int? _paintPointer;
  Offset? _paintLastPoint;
  Timer? _paintAutoScroll;

  /// Identity of [CameraController.photos] backing [_photosById], so a drag
  /// does not rebuild the id lookup on every move event.
  List<AlbumPhoto>? _photosSource;
  Map<String, AlbumPhoto>? _photosById;

  /// Date sections for the current grid, cached on the same list identity.
  List<AlbumPhoto>? _sectionsSource;
  List<_AlbumSection> _sections = const [];

  /// Speed cap of the edge auto-scroll, in logical pixels per tick.
  static const double _paintScrollSpeed = 16;
  static const double _paintScrollZone = 64;

  @override
  void initState() {
    super.initState();
    _lastSelectedDate = widget.controller.selectedDate;
    widget.controller.addListener(_handleControllerChange);
    widget.scrollOffset?.addListener(_handleScrollRequest);
  }

  /// The shell writes a negative offset when the active album tab is tapped
  /// again (§4.1): scroll home.
  void _handleScrollRequest() {
    final notifier = widget.scrollOffset;
    if (notifier == null || notifier.value >= 0) return;
    notifier.value = 0;
    if (!_scrollController.hasClients) return;
    if (Motion.reduced(context)) {
      _scrollController.jumpTo(0);
    } else {
      _scrollController.animateTo(0, duration: Motion.move, curve: Motion.emph);
    }
  }

  @override
  void didUpdateWidget(covariant AlbumPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollOffset, widget.scrollOffset)) {
      oldWidget.scrollOffset?.removeListener(_handleScrollRequest);
      widget.scrollOffset?.addListener(_handleScrollRequest);
    }
    if (widget.active && !oldWidget.active) {
      _maybeShowSlowHint();
      _fillViewportIfNeeded();
    }
  }

  /// Switching back to a tab whose content is shorter than the viewport does
  /// not emit new scroll metrics, so check once after the frame.
  void _fillViewportIfNeeded() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active || !_scrollController.hasClients) return;
      _requestMore(_scrollController.position);
    });
  }

  @override
  void dispose() {
    _dateSwap.dispose();
    _endPaint();
    widget.scrollOffset?.removeListener(_handleScrollRequest);
    widget.controller.removeListener(_handleControllerChange);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleControllerChange() {
    final notifier = widget.scrollOffset;
    if (notifier != null &&
        !widget.controller.isConnected &&
        notifier.value != 0) {
      // The scrolled grid is replaced by the disconnected empty list, which
      // starts at the top; do not leave the compact title stranded.
      notifier.value = 0;
    }

    final selectedDate = widget.controller.selectedDate;
    if (selectedDate != _lastSelectedDate) {
      _lastSelectedDate = selectedDate;
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
      // The new day's grid has already replaced the old one by the time the
      // controller notifies, so the swap starts invisible and arrives.
      if (Motion.reduced(context)) {
        _dateSwap.value = 1;
      } else {
        _dateSwap.forward(from: 0);
      }
    }

    if (widget.controller.albumSlow) _slowHintPending = true;
    if (widget.active) _maybeShowSlowHint();
  }

  void _maybeShowSlowHint() {
    if (!mounted || !widget.active || !_slowHintPending) return;
    if (!widget.controller.consumeAlbumSlowHint()) {
      _slowHintPending = false;
      return;
    }
    _slowHintPending = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showAppSnack(
        context,
        '照片不全？试试按日期搜索',
        icon: const GlyphIcon(AppGlyph.search, size: 20, color: AppColors.ink2),
        duration: const Duration(seconds: 8),
        actionLabel: '按日期搜索',
        onAction: () => showAlbumDateSearch(context, widget.controller),
      );
    });
  }

  Future<void> _handlePhotoTap(AlbumPhoto photo) async {
    final controller = widget.controller;
    if (controller.selectionMode) {
      controller.togglePhotoSelection(photo);
      return;
    }
    // The viewer pages through the grid as it stands now, starting here.
    final photos = controller.photos;
    final index = photos.indexWhere((item) => item.id == photo.id);
    _viewerOpen = true;
    try {
      await Navigator.of(context).push(
        PhotoPreviewPage.route(
          context: context,
          controller: controller,
          photos: index < 0 ? [photo] : photos,
          initialIndex: index < 0 ? 0 : index,
          onBeforeClose: _revealPhoto,
        ),
      );
    } finally {
      _viewerOpen = false;
    }
  }

  /// Jump under the non-opaque viewer, then ensure the destination Hero is
  /// mounted before the reverse flight. Model offsets are corrected against
  /// mounted tiles, so font metrics and the filter bar do not accumulate drift.
  Future<void> _revealPhoto(String id) async {
    if (!mounted || !_scrollController.hasClients) return;
    final photos = widget.controller.photos;
    if (!photos.any((photo) => photo.id == id)) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final width = box.size.width;
    final tile = (width - 2 * _kGutter - 2 * _kGridSpacing) / _kGridColumns;
    final stride = tile + _kGridSpacing;
    final offsets = <String, double>{};
    var y = AppSizes.contentTopInset(context);
    final compact = widget.controller.hasDateFilter;
    if (compact) {
      // Corrected from visible tiles below; estimate only matters if every
      // previously mounted tile was removed by an in-flight album update.
      y += 48 + AppSizes.albumContentTopGap + _kCompactTopGap;
      for (var i = 0; i < photos.length; i++) {
        offsets[photos[i].id] = y + (i ~/ _kGridColumns) * stride;
      }
    } else {
      final sections = _sectionsFor(photos);
      final scaler = MediaQuery.textScalerOf(context);
      for (var i = 0; i < sections.length; i++) {
        final section = sections[i];
        y += i == 0 ? AppSizes.albumContentTopGap : _kSectionGap;
        y +=
            scaler.scale(section.date == null ? 19 * 1.2 : _kHeadingSize) +
            _kHeadingGap;
        for (var j = 0; j < section.photos.length; j++) {
          offsets[section.photos[j].id] = y + (j ~/ _kGridColumns) * stride;
        }
        y +=
            ((section.photos.length + _kGridColumns - 1) ~/ _kGridColumns) *
                stride -
            _kGridSpacing;
      }
    }
    for (var attempt = 0; attempt < 8; attempt++) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _tileKeys[id]?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          duration: Duration.zero,
          alignment: 0.5,
        );
        await WidgetsBinding.instance.endOfFrame;
        return;
      }
      var correction = 0.0;
      var nearest = double.infinity;
      for (final entry in _tileKeys.entries) {
        final expected = offsets[entry.key];
        final tileBox = entry.value.currentContext?.findRenderObject();
        if (expected == null || tileBox is! RenderBox || !tileBox.hasSize) {
          continue;
        }
        final distance = (expected - offsets[id]!).abs();
        if (distance >= nearest) continue;
        nearest = distance;
        correction =
            tileBox.localToGlobal(Offset.zero, ancestor: box).dy +
            _scrollController.offset -
            expected;
      }
      final position = _scrollController.position;
      final desired =
          offsets[id]! + correction - position.viewportDimension / 2 + tile / 2;
      _scrollController.jumpTo(
        desired.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  void _handlePhotoLongPress(AlbumPhoto photo) {
    final controller = widget.controller;
    final wasSelecting = controller.selectionMode;
    final wasSelected = controller.isPhotoSelected(photo.id);
    if (wasSelecting) {
      // Long-pressing again inside selection mode starts a paint run: a
      // selected tile wipes the run, an unselected one fills it.
      HapticFeedback.selectionClick();
      controller.setPhotosSelection([photo], selected: !wasSelected);
    } else {
      // §4.4: entering selection is a medium impact.
      HapticFeedback.mediumImpact();
      controller.enterSelectionMode(photo);
    }
    final pointer = _pointerPositions.isEmpty
        ? null
        : _pointerPositions.keys.last;
    _beginPaint(pointer, selected: wasSelecting ? !wasSelected : true);
  }

  GlobalKey _tileKey(String photoId) =>
      _tileKeys.putIfAbsent(photoId, () => GlobalKey(debugLabel: photoId));

  void _handlePointerDown(PointerDownEvent event) {
    _pointerPositions[event.pointer] = event.position;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    _pointerPositions[event.pointer] = event.position;
    if (event.pointer != _paintPointer) return;
    _paintAt(event.position);
  }

  void _handlePointerEnd(PointerEvent event) {
    _pointerPositions.remove(event.pointer);
    if (event.pointer == _paintPointer) _endPaint();
  }

  /// Starts welding the tile under the long press to the finger until it is
  /// lifted. [pointer] may be null when the press arrived outside the page's
  /// pointer stream; the selection made by the long press still stands.
  void _beginPaint(int? pointer, {required bool selected}) {
    _endPaint();
    _paintSelected = selected;
    _paintPointer = pointer;
    _paintLastPoint = pointer == null ? null : _pointerPositions[pointer];
    if (pointer == null) return;
    _paintAutoScroll = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _autoScrollForPaint(),
    );
  }

  void _endPaint() {
    _paintAutoScroll?.cancel();
    _paintAutoScroll = null;
    _paintSelected = null;
    _paintPointer = null;
    _paintLastPoint = null;
  }

  /// Paints every tile crossed between the previous sample and [global].
  ///
  /// Samples are interpolated because a fast swipe emits far fewer move
  /// events than the finger crosses thumbnails.
  void _paintAt(Offset global) {
    final selected = _paintSelected;
    if (selected == null || !mounted) return;
    final controller = widget.controller;
    if (!controller.selectionMode) return;

    final targets = _mountedTiles(controller);
    final previous = _paintLastPoint;
    final samples = <Offset>[];
    if (previous != null && previous != global) {
      final steps = ((global - previous).distance / 12).ceil().clamp(1, 96);
      for (var step = 1; step <= steps; step++) {
        samples.add(Offset.lerp(previous, global, step / steps)!);
      }
    } else {
      // Standing still (or the first sample): re-check the tile under the
      // finger, so auto-scrolling keeps painting what slides beneath it.
      samples.add(global);
    }

    final hits = <AlbumPhoto>[];
    for (final sample in samples) {
      for (final target in targets) {
        if (!target.rect.contains(sample)) continue;
        if (hits.any((photo) => photo.id == target.photo.id)) continue;
        hits.add(target.photo);
      }
    }
    if (hits.isNotEmpty) {
      // One selection click per tile that actually changes under the finger.
      final changed = hits.any(
        (photo) => controller.isPhotoSelected(photo.id) != selected,
      );
      if (changed) HapticFeedback.selectionClick();
      controller.setPhotosSelection(hits, selected: selected);
    }
    _paintLastPoint = global;
  }

  List<_PaintTarget> _mountedTiles(CameraController controller) {
    final photosById = _photoLookup(controller);
    final targets = <_PaintTarget>[];
    for (final entry in _tileKeys.entries) {
      final photo = photosById[entry.key];
      if (photo == null) continue;
      final context = entry.value.currentContext;
      if (context == null) continue;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      targets.add(
        _PaintTarget(photo, box.localToGlobal(Offset.zero) & box.size),
      );
    }
    return targets;
  }

  /// Id lookup for the current grid. The album replaces `photos` wholesale on
  /// load and filter changes but keeps the same list while selection changes,
  /// so the map survives a whole drag.
  Map<String, AlbumPhoto> _photoLookup(CameraController controller) {
    final photos = controller.photos;
    final cached = _photosById;
    if (cached != null && identical(photos, _photosSource)) return cached;
    _photosSource = photos;
    return _photosById = {for (final photo in photos) photo.id: photo};
  }

  /// Scrolls the grid while the finger rests near the top or bottom edge of
  /// the visible area, then paints whatever slid under it.
  void _autoScrollForPaint() {
    if (!mounted || _paintSelected == null || !_scrollController.hasClients) {
      return;
    }
    final pointer = _paintPointer;
    if (pointer == null) return;
    final position = _pointerPositions[pointer];
    if (position == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;

    final local = box.globalToLocal(position);
    final top = AppSizes.contentTopInset(context);
    final bottom = box.size.height - AppSizes.bottomNavInset(context);
    double delta = 0;
    if (local.dy < top + _paintScrollZone) {
      delta =
          -_paintScrollSpeed *
          ((top + _paintScrollZone - local.dy) / _paintScrollZone).clamp(
            0.0,
            1.0,
          );
    } else if (local.dy > bottom - _paintScrollZone) {
      delta =
          _paintScrollSpeed *
          ((local.dy - (bottom - _paintScrollZone)) / _paintScrollZone).clamp(
            0.0,
            1.0,
          );
    }
    if (delta == 0) return;

    final metrics = _scrollController.position;
    final target = (metrics.pixels + delta).clamp(
      metrics.minScrollExtent,
      metrics.maxScrollExtent,
    );
    if (target == metrics.pixels) return;
    _scrollController.jumpTo(target);
    _paintAt(position);
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _requestMore(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: ListenableBuilder(
          listenable: widget.controller.albumViewChanges,
          builder: (context, _) {
            final controller = widget.controller;
            // One canvas in every state (§3.1): no flip between an empty
            // page and a page of photographs.
            return ColoredBox(
              key: const ValueKey('album-surface'),
              color: AppColors.canvas,
              child: AnimatedBuilder(
                animation: _dateSwap,
                child: _buildBody(context, controller),
                builder: (context, child) {
                  final t = Motion.settle.transform(_dateSwap.value);
                  return Opacity(
                    key: const ValueKey('album-date-swap'),
                    opacity: t,
                    alwaysIncludeSemantics: true,
                    child: Transform.translate(
                      offset: Offset(0, 8 * (1 - t)),
                      child: child,
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, CameraController controller) {
    // The header is overlaid on the page, so content starts at
    // `contentTopInset`; the first sliver adds [AppSizes.albumContentTopGap]
    // so the first row keeps a little breathing room below the title bar.
    final topInset = AppSizes.contentTopInset(context);
    if (!controller.isConnected) {
      return ListView(
        padding: AppSizes.pagePadding.copyWith(
          top: topInset + AppSizes.albumContentTopGap,
          bottom: AppSizes.bottomNavInset(context) + 16,
        ),
        children: [
          _AlbumEmptyState(
            title: '尚未连接相机',
            message: '让手机加入相机的 DIRECT-xxxx Wi-Fi，连接后即可浏览最近拍摄的照片。',
            actionLabel: '去连接',
            onAction: widget.onConnectRequested,
            hint: '手机提示「无互联网连接」时，请选择保持连接。',
          ),
          const SizedBox(height: 16),
        ],
      );
    }

    final photos = controller.photos;
    final loading = controller.albumLoading || controller.dateFilterLoading;
    // Selection is carried by the header and the tab-bar action bar, so only
    // the date filter bar compacts the top of the grid.
    final compactTop = controller.hasDateFilter;

    // A raw pointer listener sits above the scroll view so a press-and-drag
    // that begins on a thumbnail can keep painting selection across the grid;
    // the tiles' own gesture callbacks stop at the long press.
    return Listener(
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      child: RefreshIndicator(
        color: AppColors.paper,
        backgroundColor: AppColors.raised2,
        edgeOffset: topInset,
        onRefresh: controller.refreshAlbum,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: topInset)),
            if (controller.hasDateFilter)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  _kGutter,
                  AppSizes.albumContentTopGap,
                  _kGutter,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: _DateFilterBar(controller: controller),
                ),
              ),
            if (photos.isEmpty && loading) _skeletonSliver(compact: compactTop),
            if (photos.isEmpty && !loading) _emptySliver(controller),
            if (photos.isNotEmpty)
              ..._photoSlivers(controller, compactTop: compactTop),
            if (controller.dateFilterError != null && photos.isNotEmpty)
              _warningSliver(
                message: controller.dateFilterError!,
                onRetry: controller.retrySelectedDate,
              ),
            if (controller.failedBuckets > 0 &&
                !controller.albumLoading &&
                photos.isNotEmpty)
              _warningSliver(
                message: '有 ${controller.failedBuckets} 个日期没有读取成功',
                onRetry: controller.refreshAlbum,
              ),
            if (controller.albumHasMore &&
                !controller.hasDateFilter &&
                photos.isNotEmpty)
              SliverToBoxAdapter(
                child: _LoadMoreFooter(
                  loading: controller.loadingMoreBuckets,
                  onPressed: controller.loadMoreBuckets,
                ),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: AppSizes.bottomNavInset(context) + 24),
            ),
          ],
        ),
      ),
    );
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final notifier = widget.scrollOffset;
    if (notifier != null && notification.depth == 0) {
      final pixels = notification.metrics.pixels;
      notifier.value = pixels < 0 ? 0 : pixels;
    }
    if (notification.depth == 0) _requestMore(notification.metrics);
    return false;
  }

  /// Loads the next page of date folders slightly before the end of the grid.
  /// `extentAfter` is also 0 when the content is shorter than the viewport, so
  /// a card with only a few photos keeps filling itself.
  void _requestMore(ScrollMetrics metrics) {
    // Paging only while the grid is visible: an inactive tab in the
    // IndexedStack must not drain the camera in the background.
    if (!widget.active || _viewerOpen) return;
    final controller = widget.controller;
    if (!controller.isConnected ||
        controller.hasDateFilter ||
        controller.photos.isEmpty ||
        !controller.albumHasMore ||
        controller.albumLoading ||
        controller.loadingMoreBuckets) {
      return;
    }
    if (metrics.extentAfter > 600) return;
    unawaited(controller.loadMoreBuckets());
  }

  /// Splits the grid into runs of one date, in album order. The controller
  /// already lists photos bucket by bucket, so a run is a camera date folder.
  List<_AlbumSection> _sectionsFor(List<AlbumPhoto> photos) {
    if (identical(photos, _sectionsSource)) return _sections;
    final sections = <_AlbumSection>[];
    for (final photo in photos) {
      final raw = photo.bucketDate;
      final date = raw == null ? null : DateTime(raw.year, raw.month, raw.day);
      if (sections.isNotEmpty && sections.last.date == date) {
        sections.last.photos.add(photo);
      } else {
        sections.add(
          _AlbumSection(date: date, title: photo.dateLabel, photos: [photo]),
        );
      }
    }
    _sectionsSource = photos;
    return _sections = sections;
  }

  /// The photographs: one serif-dated chapter per day, or a single grid while
  /// a date filter is on — the filter bar already names that day.
  List<Widget> _photoSlivers(
    CameraController controller, {
    required bool compactTop,
  }) {
    final firstTop = compactTop ? _kCompactTopGap : AppSizes.albumContentTopGap;
    if (controller.hasDateFilter) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(_kGutter, firstTop, _kGutter, 0),
          sliver: _grid(controller, controller.photos),
        ),
      ];
    }

    final sections = _sectionsFor(controller.photos);
    final thisYear = DateTime.now().year;
    return [
      for (var i = 0; i < sections.length; i++)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            _kGutter,
            i == 0 ? firstTop : _kSectionGap,
            _kGutter,
            0,
          ),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: _SectionHeading(
                  section: sections[i],
                  // The year is noise until it changes: name it once, on the
                  // first day that is not in the year the reader assumes.
                  showYear:
                      sections[i].date != null &&
                      sections[i].date!.year !=
                          (i == 0
                              ? thisYear
                              : sections[i - 1].date?.year ?? thisYear),
                ),
              ),
              _grid(controller, sections[i].photos),
            ],
          ),
        ),
    ];
  }

  Widget _grid(CameraController controller, List<AlbumPhoto> photos) {
    return SliverGrid(
      gridDelegate: _kGridDelegate,
      delegate: SliverChildBuilderDelegate((context, index) {
        final photo = photos[index];
        return KeyedSubtree(
          key: _tileKey(photo.id),
          child: _PhotoTile(
            key: ValueKey('album-photo-${photo.id}'),
            photo: photo,
            selectionMode: controller.selectionMode,
            selected: controller.isPhotoSelected(photo.id),
            onTap: () => _handlePhotoTap(photo),
            onLongPress: () => _handlePhotoLongPress(photo),
            developIndex: index,
          ),
        );
      }, childCount: photos.length),
    );
  }

  Widget _skeletonSliver({required bool compact}) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        _kGutter,
        compact ? _kCompactTopGap : AppSizes.albumContentTopGap,
        _kGutter,
        0,
      ),
      sliver: SliverMainAxisGroup(
        slivers: [
          // Stands in for the date heading, so the first real row does not
          // jump down when the photos land.
          if (!compact)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: _kHeadingGap),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: const AppSkeleton(
                    width: 92,
                    height: _kHeadingSize,
                    radius: 8,
                  ),
                ),
              ),
            ),
          SliverGrid(
            gridDelegate: _kGridDelegate,
            delegate: SliverChildBuilderDelegate(
              (context, index) => const AppSkeleton(height: double.infinity),
              childCount: _kGridColumns * 3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptySliver(CameraController controller) {
    const padding = EdgeInsets.fromLTRB(
      _kGutter,
      AppSizes.albumContentTopGap,
      _kGutter,
      0,
    );
    if (controller.hasDateFilter) {
      final date = formatDate(controller.selectedDate!);
      final failure = controller.dateFilterError;
      return SliverPadding(
        padding: padding,
        sliver: SliverToBoxAdapter(
          child: _AlbumEmptyState(
            title: failure != null ? '这一天读取失败' : '$date 没有照片',
            message: failure ?? '这一天的照片可能还没读取完，或相机里这一天没有照片。可以换一个日期，或查看全部日期。',
            actionLabel: failure != null ? '重试' : '查看全部日期',
            onAction: failure != null
                ? controller.retrySelectedDate
                : controller.clearAlbumDateFilter,
            hint: '点右上角日历可以切换日期。',
          ),
        ),
      );
    }

    final failure = controller.albumError;
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: _AlbumEmptyState(
          title: failure != null ? '相册读取失败' : '相机里还没有照片',
          message: failure ?? '拍摄后回到这里下拉刷新，就能看到相机里的照片。',
          actionLabel: failure != null ? '重新读取' : '刷新相册',
          onAction: controller.refreshAlbum,
          hint: controller.isConnected ? '照片很多时，可以点右上角日历按日期查看。' : null,
        ),
      ),
    );
  }

  /// A read problem that leaves the grid usable: warn ink on the canvas,
  /// with the retry beside it.
  Widget _warningSliver({
    required String message,
    required VoidCallback onRetry,
  }) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(_kGutter, 16, _kGutter, 0),
      sliver: SliverToBoxAdapter(
        child: _NightBar(
          tint: AppColors.warn,
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          child: Row(
            children: [
              const GlyphIcon(AppGlyph.alert, size: 16, color: AppColors.warn),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: AppColors.warn,
                  ),
                ),
              ),
              AppTextButton(
                label: '重试',
                flat: true,
                color: AppColors.warn,
                onPressed: onRetry,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const double _kGutter = AppSizes.pageHorizontalPadding;

/// Gap above the first row when a bar already sits between it and the header.
const double _kCompactTopGap = 12;

/// Air between one day's last row and the next day's heading.
const double _kSectionGap = 30;

/// Gap between a date heading and its first row.
const double _kHeadingGap = 12;

const SliverGridDelegateWithFixedCrossAxisCount _kGridDelegate =
    SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: _kGridColumns,
      mainAxisSpacing: _kGridSpacing,
      crossAxisSpacing: _kGridSpacing,
    );

const List<String> _kWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// One run of photos sharing a camera date folder.
class _AlbumSection {
  _AlbumSection({
    required this.date,
    required this.title,
    required this.photos,
  });

  /// Midnight of the day, or null when the folder name is not a date.
  final DateTime? date;

  /// Heading for a folder without a date.
  final String title;

  final List<AlbumPhoto> photos;
}

/// One on-screen thumbnail and its global bounds, sampled by the drag gesture.
class _PaintTarget {
  const _PaintTarget(this.photo, this.rect);

  final AlbumPhoto photo;
  final Rect rect;
}

/// A day's heading: the poster's serif date, then the weekday and the count in
/// the small sans line the poster uses for its camera readout.
class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.section, required this.showYear});

  final _AlbumSection section;
  final bool showYear;

  @override
  Widget build(BuildContext context) {
    final date = section.date;
    final count = '${section.photos.length} 张';
    final meta = date == null
        ? count
        : [
            if (showYear) '${date.year}',
            _kWeekdays[date.weekday - 1],
            count,
          ].join(' · ');
    final spoken = date == null
        ? '${section.title}，$count'
        : '${date.year}年${date.month}月${date.day}日，'
              '${_kWeekdays[date.weekday - 1]}，$count';

    return Semantics(
      header: true,
      label: spoken,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: _kHeadingGap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            if (date == null)
              Flexible(
                child: Text(
                  section.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    height: 1.2,
                    color: AppColors.ink,
                  ),
                ),
              )
            else
              Transform.translate(
                offset: const Offset(-_kHeadingOpticalTrim, 0),
                child: Text(
                  '${date.month}/${date.day}',
                  maxLines: 1,
                  style: const TextStyle(
                    fontFamily: kPosterSerifFamily,
                    fontFamilyFallback: kPosterSerifFallback,
                    fontSize: _kHeadingSize,
                    fontWeight: FontWeight.w400,
                    height: 1,
                    letterSpacing: 0.3,
                    color: AppColors.ink,
                  ),
                ),
              ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  letterSpacing: 0.2,
                  color: AppColors.ink3,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A borderless translucent strip, the flat counterpart of the poster's
/// frosted pill. It sits on a
/// plain colour, so there is nothing behind it worth blurring.
class _NightBar extends StatelessWidget {
  const _NightBar({
    super.key,
    required this.child,
    required this.padding,
    this.tint,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Colours the fill for a warning.
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final tint = this.tint;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: tint == null ? AppColors.raised2 : tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
      ),
      child: child,
    );
  }
}

class _DateFilterBar extends StatelessWidget {
  const _DateFilterBar({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final date = controller.selectedDate!;
    final loading = controller.dateFilterLoading;
    return _NightBar(
      key: const ValueKey('album-date-filter-bar'),
      padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
      child: Row(
        children: [
          const GlyphIcon(AppGlyph.calendar, size: 16, color: AppColors.ink3),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '仅看 ${formatDate(date)} · ${controller.photos.length} 张',
              key: const ValueKey('album-date-filter-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: AppColors.ink,
                ),
              ),
            ),
          AppTextButton(
            key: const ValueKey('album-date-filter-change'),
            label: '换日期',
            flat: true,
            color: AppColors.ink,
            fontSize: 13,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            onPressed: () => showAlbumDateSearch(context, controller),
          ),
          CircleIconButton(
            key: const ValueKey('album-date-filter-clear'),
            icon: AppGlyph.close,
            tooltip: '查看全部日期',
            onPressed: controller.clearAlbumDateFilter,
            size: 30,
            iconSize: 16,
            foregroundColor: AppColors.ink3,
            backgroundColor: Colors.transparent,
          ),
        ],
      ),
    );
  }
}

/// One photograph in the grid: the picture and nothing else. The filename and
/// the size are a tap away in the preview.
class _PhotoTile extends StatelessWidget {
  const _PhotoTile({
    super.key,
    required this.photo,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    this.developIndex = 0,
  });

  final AlbumPhoto photo;

  /// Position in the grid, used to stagger the develop-in wave.
  final int developIndex;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final preview = photo.preview;
    final rawLabel = photo.isRaw ? '，RAW 格式' : '';
    final semanticsLabel = selectionMode
        ? '照片 ${photo.filename}$rawLabel，${selected ? '已选择' : '未选择'}，点按切换选择'
        : '照片 ${photo.filename}$rawLabel，${selected ? '已加入待下载，' : ''}点按预览原图';
    return Semantics(
      button: true,
      selected: selectionMode ? selected : null,
      label: semanticsLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: AppColors.raised),
            // A chosen photo insets and rounds (§3.8) instead of the rest
            // being dimmed: you judge the pictures you are choosing between
            // at full exposure.
            AnimatedPadding(
              duration: Motion.of(context, Motion.fast),
              curve: Motion.settle,
              padding: EdgeInsets.all(selected ? 7 : 0),
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.fast),
                curve: Motion.settle,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    selected ? 6 : _kTileRadius,
                  ),
                ),
                child: Hero(
                  tag: 'album-photo-${photo.id}',
                  transitionOnUserGestures: true,
                  flightShuttleBuilder: photoHeroShuttle,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      selected ? 6 : _kTileRadius,
                    ),
                    child: preview == null
                        ? const _ThumbUnavailable()
                        : Image(
                            image: thumbImageFor(
                              id: photo.id,
                              profile: preview.profile,
                              url: preview.url,
                            ),
                            fit: BoxFit.cover,
                            filterQuality: FilterQuality.low,
                            // Thumbnails arrive one by one over the camera's Wi-Fi;
                            // easing each in keeps the wall from popping.
                            frameBuilder: (context, child, frame, wasSynchronous) {
                              if (wasSynchronous) return child;
                              if (frame == null) {
                                return const SizedBox.expand();
                              }
                              // Develops in like a print (§5.5), staggered by
                              // grid position so a cold load reads as a wave.
                              return Develop(
                                delay:
                                    Motion.staggerGrid *
                                    (developIndex % Motion.staggerCap),
                                child: child,
                              );
                            },
                            errorBuilder: (context, error, stackTrace) =>
                                const _ThumbUnavailable(),
                          ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: selectionMode || selected ? 1 : 0,
                  duration: Motion.of(context, Motion.fast),
                  child: AnimatedScale(
                    scale: selectionMode || selected || Motion.reduced(context)
                        ? 1
                        : 0.6,
                    duration: Motion.fast,
                    curve: Motion.settle,
                    child: _SelectBadge(selected: selected),
                  ),
                ),
              ),
            ),
            if (photo.isRaw)
              const Positioned(left: 8, bottom: 8, child: _RawBadge()),
          ],
        ),
      ),
    );
  }
}

/// The `Raw` mark in the corner of a thumbnail.
///
/// It sits opposite the selection badge, over a dark translucent fill so the
/// white 10pt label stays legible on any photograph. No backdrop filter: a
/// wall of thumbnails must not pay for a blur per tile.
class _RawBadge extends StatelessWidget {
  const _RawBadge();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.glass,
            borderRadius: BorderRadius.circular(5),
          ),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            child: Text(
              'Raw',
              key: ValueKey('album-raw-badge'),
              style: TextStyle(
                fontSize: 10,
                height: 1.2,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: AppColors.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The tick on a thumbnail in selection mode: a paper disc with a dark check
/// when chosen, a white ring otherwise.
class _SelectBadge extends StatelessWidget {
  const _SelectBadge({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    // Selection is paper, never a hue (§3.1): a white ring while open, a
    // paper disc whose tick pops in when chosen.
    return AnimatedContainer(
      duration: Motion.of(context, Motion.fast),
      curve: Motion.swap,
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: selected ? AppColors.paper : const Color(0x2E000000),
        shape: BoxShape.circle,
        border: selected
            ? null
            : Border.all(color: const Color(0xEBFFFFFF), width: 1.5),
        boxShadow: const [
          BoxShadow(
            color: Color(0x59000000),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: AnimatedScale(
        scale: selected ? 1 : 0.4,
        duration: Motion.of(context, Motion.confirm),
        curve: Motion.pop,
        child: AnimatedOpacity(
          opacity: selected ? 1 : 0,
          duration: Motion.of(context, Motion.fast),
          child: const GlyphIcon(
            AppGlyph.check,
            size: 15,
            color: AppColors.onPaper,
          ),
        ),
      ),
    );
  }
}

class _ThumbUnavailable extends StatelessWidget {
  const _ThumbUnavailable();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: GlyphIcon(AppGlyph.imageOff, size: 20, color: AppColors.ink4),
    );
  }
}

/// Footer shown while more date folders are waiting on the camera.
class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({required this.loading, required this.onPressed});

  final bool loading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('album-load-more'),
      padding: const EdgeInsets.fromLTRB(_kGutter, 22, _kGutter, 0),
      child: Center(
        child: loading
            ? const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: AppColors.ink3,
                    ),
                  ),
                  SizedBox(width: 8),
                  Text(
                    '正在读取更早的照片…',
                    style: TextStyle(fontSize: 12, color: AppColors.ink3),
                  ),
                ],
              )
            : AppTextButton(
                label: '加载更早的照片',
                color: AppColors.ink,
                backgroundColor: AppColors.raised2,
                fontSize: 13,
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                onPressed: onPressed,
              ),
      ),
    );
  }
}

class _AlbumEmptyState extends StatelessWidget {
  const _AlbumEmptyState({
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.hint,
  });

  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    // No card (§5.7): the AF-bracket mark, one heading, one sentence and one
    // action, entering with the tab's fade-through only.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AfBrackets(
            state: AfState.idle,
            child: CameraGlyph(size: 34, color: AppColors.ink3),
          ),
          const SizedBox(height: 22),
          Text(title, textAlign: TextAlign.center, style: AppText.sheetTitle),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 290),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: AppText.secondary.copyWith(height: 1.55),
            ),
          ),
          const SizedBox(height: 22),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 168),
            child: PrimaryButton(
              label: actionLabel,
              height: 44,
              onPressed: onAction,
            ),
          ),
          if (hint != null) ...[
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 290),
              child: Text(
                hint!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: AppColors.ink3,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
