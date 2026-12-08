part of 'photo_preview_page.dart';

String _formatTakenAt(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

class _PhotoInfo extends StatelessWidget {
  const _PhotoInfo({required this.photo, required this.controller});
  final AlbumPhoto photo;
  final CameraController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller.photoMeta,
    builder: (context, _) {
      final preview = photo.preview;
      final exif = preview == null
          ? null
          : controller.photoMeta.exifFor('${photo.id}|${preview.profile}');
      final rows = <String, String>{
        '文件': photo.filename,
        '日期': exif?.takenAt != null
            ? _formatTakenAt(exif!.takenAt!)
            : photo.dateLabel,
        '分辨率': photo.resolutionLabel,
        '大小': photo.sizeLabel,
        if (photoExifCameraLine(exif, includeTime: false)
            case final String value)
          '拍摄参数': value,
        if (photoExifLensLine(exif) case final String value) '镜头': value,
        if (exif?.cameraModel case final String value) '机身': value,
      };
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.62,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: Text('照片信息', style: AppText.sheetTitle)),
                CircleIconButton(
                  icon: AppGlyph.close,
                  tooltip: '关闭照片信息',
                  size: 36,
                  iconSize: 18,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Flexible(
              child: SingleChildScrollView(
                child: AppCard(
                  color: AppColors.raised2,
                  children: [
                    for (final row in rows.entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              row.key,
                              style: AppText.meta.copyWith(
                                color: AppColors.ink2,
                              ),
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              row.value,
                              style: AppText.rowTitle.copyWith(
                                fontFeatures: AppText.tabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _PhotoPicker extends StatefulWidget {
  const _PhotoPicker({required this.photos, required this.index});
  final List<AlbumPhoto> photos;
  final int index;
  @override
  State<_PhotoPicker> createState() => _PhotoPickerState();
}

class _PhotoPickerState extends State<_PhotoPicker> {
  final ScrollController _scroll = ScrollController();
  bool _positioned = false;
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * 0.66,
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  text: '快速选择 · ',
                  style: AppText.sheetTitle,
                  children: [
                    TextSpan(
                      text: '${widget.index + 1} / ${widget.photos.length}',
                      style: AppText.heading.copyWith(
                        color: AppColors.ink2,
                        fontFeatures: AppText.tabular,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            CircleIconButton(
              icon: AppGlyph.close,
              tooltip: '关闭快速选择',
              size: 36,
              iconSize: 18,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final tile = (constraints.maxWidth - 16) / 3;
              if (!_positioned) {
                _positioned = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted || !_scroll.hasClients) return;
                  _scroll.jumpTo(
                    ((widget.index ~/ 3) * (tile + 8)).clamp(
                      0.0,
                      _scroll.position.maxScrollExtent,
                    ),
                  );
                });
              }
              return GridView.builder(
                controller: _scroll,
                padding: EdgeInsets.zero,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemCount: widget.photos.length,
                itemBuilder: (context, index) {
                  final photo = widget.photos[index];
                  final preview = photo.preview;
                  final current = index == widget.index;
                  return Semantics(
                    key: ValueKey('photo-picker-$index'),
                    button: true,
                    selected: current,
                    label: '第 ${index + 1} 张，${photo.filename}',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(context).pop(index),
                      child: Container(
                        decoration: BoxDecoration(
                          color: AppColors.raised2,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Opacity(
                              opacity: current ? 1 : 0.72,
                              child: preview != null
                                  ? Image(
                                      image: thumbImageFor(
                                        id: photo.id,
                                        profile: preview.profile,
                                        url: preview.url,
                                      ),
                                      fit: BoxFit.cover,
                                      excludeFromSemantics: true,
                                      errorBuilder: (_, _, _) => const Center(
                                        child: GlyphIcon(
                                          AppGlyph.imageOff,
                                          color: AppColors.ink4,
                                        ),
                                      ),
                                    )
                                  : const Center(
                                      child: GlyphIcon(
                                        AppGlyph.album,
                                        color: AppColors.ink4,
                                      ),
                                    ),
                            ),
                            Positioned(
                              bottom: 6,
                              right: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: current
                                      ? AppColors.paper
                                      : AppColors.glass,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${index + 1}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2,
                                    fontFeatures: AppText.tabular,
                                    color: current
                                        ? AppColors.onPaper
                                        : AppColors.ink,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

/// Bottom darkroom culling dock: a left-aligned scrubbing filmstrip over
/// borderless Select & Download controls in the thumb zone.
class _BottomDock extends StatelessWidget {
  const _BottomDock({
    required this.photos,
    required this.index,
    required this.controller,
    required this.canDownload,
    required this.downloadStatus,
    required this.downloadProgress,
    required this.downloaded,
    required this.onSelectPage,
    required this.onToggleSelect,
    required this.onDownload,
  });

  final List<AlbumPhoto> photos;
  final int index;
  final CameraController controller;
  final bool canDownload;
  final DownloadStatus? downloadStatus;
  final double? downloadProgress;
  final bool downloaded;
  final ValueChanged<int> onSelectPage;
  final VoidCallback onToggleSelect;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final photo = photos[index];
    final selected = controller.isPhotoSelected(photo.id);
    final selectedCount = controller.selectedCount;
    return Padding(
      key: const ValueKey('photo-preview-dock'),
      padding: EdgeInsets.only(bottom: bottom + _kDockBottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (photos.length > 1) ...[
            _Filmstrip(
              photos: photos,
              index: index,
              controller: controller,
              onSelect: onSelectPage,
            ),
            const SizedBox(height: _kFilmstripGap),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSizes.pageHorizontalPadding,
            ),
            child: _BottomActionBar(
              selected: selected,
              selectedCount: selectedCount,
              canDownload: canDownload,
              downloadStatus: downloadStatus,
              downloadProgress: downloadProgress,
              downloaded: downloaded,
              onToggleSelect: onToggleSelect,
              onDownload: onDownload,
            ),
          ),
        ],
      ),
    );
  }
}

/// Left-aligned scrubbing thumbnail filmstrip reading solely from local
/// [thumbImageFor] cache. Distinguishes the active frame by scale and
/// exposure (no border stroke) and shows subtle status dots.
class _Filmstrip extends StatefulWidget {
  const _Filmstrip({
    required this.photos,
    required this.index,
    required this.controller,
    required this.onSelect,
  });

  final List<AlbumPhoto> photos;
  final int index;
  final CameraController controller;
  final ValueChanged<int> onSelect;

  @override
  State<_Filmstrip> createState() => _FilmstripState();
}

class _FilmstripState extends State<_Filmstrip> {
  static const double _tileWidth = 36;
  static const double _tileGap = 6;
  static const double _stride = _tileWidth + _tileGap;

  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _reveal(widget.index, animate: false),
    );
  }

  @override
  void didUpdateWidget(covariant _Filmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _reveal(widget.index, animate: !Motion.reduced(context));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the active thumbnail comfortably inside the viewport while
  /// preserving the left-aligned gutter on opening.
  void _reveal(int index, {required bool animate}) {
    if (!mounted || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final itemLeft = AppSizes.pageHorizontalPadding + index * _stride;
    final itemRight = itemLeft + _tileWidth;
    final viewLeft = pos.pixels;
    final viewRight = viewLeft + pos.viewportDimension;
    const margin = AppSizes.pageHorizontalPadding + _stride;
    double? target;
    if (itemLeft < viewLeft + margin) {
      target = itemLeft - margin;
    } else if (itemRight > viewRight - margin) {
      target = itemRight - pos.viewportDimension + margin;
    }
    if (target == null) return;
    final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (!animate) {
      _scroll.jumpTo(clamped);
      return;
    }
    _scroll.animateTo(clamped, duration: Motion.base, curve: Motion.settle);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('photo-preview-filmstrip'),
      height: _kFilmstripHeight,
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSizes.pageHorizontalPadding,
        ),
        itemCount: widget.photos.length,
        separatorBuilder: (_, _) => const SizedBox(width: _tileGap),
        itemBuilder: (context, i) {
          final photo = widget.photos[i];
          final preview = photo.preview;
          final active = i == widget.index;
          final selected = widget.controller.isPhotoSelected(photo.id);
          final downloaded =
              widget.controller.downloadFor(photo.id) != null ||
              widget.controller.taskFor(photo.id)?.status ==
                  DownloadStatus.completed;
          return Semantics(
            key: ValueKey('filmstrip-tile-$i'),
            button: true,
            selected: active,
            label: '第 ${i + 1} 张，${photo.filename}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (i == widget.index) return;
                HapticFeedback.selectionClick();
                widget.onSelect(i);
              },
              child: Align(
                alignment: Alignment.bottomCenter,
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.fast),
                  curve: Motion.settle,
                  width: active ? _tileWidth + 4 : _tileWidth,
                  height: active ? _kFilmstripHeight : _kFilmstripHeight - 7,
                  decoration: BoxDecoration(
                    color: AppColors.raised2,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedOpacity(
                        opacity: active ? 1 : 0.48,
                        duration: Motion.of(context, Motion.fast),
                        child: preview == null
                            ? const Center(
                                child: GlyphIcon(
                                  AppGlyph.album,
                                  size: 14,
                                  color: AppColors.ink4,
                                ),
                              )
                            : Image(
                                image: thumbImageFor(
                                  id: photo.id,
                                  profile: preview.profile,
                                  url: preview.url,
                                ),
                                fit: BoxFit.cover,
                                filterQuality: FilterQuality.low,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                      ),
                      if (selected || downloaded)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 3,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (selected)
                                const _FilmstripDot(color: AppColors.paper),
                              if (selected && downloaded)
                                const SizedBox(width: 3),
                              if (downloaded)
                                const _FilmstripDot(color: AppColors.live),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FilmstripDot extends StatelessWidget {
  const _FilmstripDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 4.5,
      height: 4.5,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 2)],
      ),
    );
  }
}

/// Keeps single-photo downloads unobtrusive and highlights batch downloads
/// once photos are selected.
class _BottomActionBar extends StatelessWidget {
  const _BottomActionBar({
    required this.selected,
    required this.selectedCount,
    required this.canDownload,
    required this.downloadStatus,
    required this.downloadProgress,
    required this.downloaded,
    required this.onToggleSelect,
    required this.onDownload,
  });

  final bool selected;
  final int selectedCount;
  final bool canDownload;
  final DownloadStatus? downloadStatus;
  final double? downloadProgress;
  final bool downloaded;
  final VoidCallback onToggleSelect;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final batchMode = selectedCount > 0;
    final isDone = downloaded || downloadStatus == DownloadStatus.completed;
    final isRunning = downloadStatus?.isActive == true;
    final isFailed = downloadStatus == DownloadStatus.failed;
    final batchLabel = '下载已选 $selectedCount 张';
    final downloadTooltip = !canDownload
        ? '无可用下载地址'
        : isDone
        ? '已下载'
        : isFailed
        ? '下载失败，重试下载'
        : downloadStatus?.label ?? '下载这张照片';
    final radius = BorderRadius.circular(_kActionBarHeight / 2);
    final glyphState = batchMode
        ? _DownloadGlyphState.idle
        : isDone
        ? _DownloadGlyphState.done
        : isRunning
        ? _DownloadGlyphState.running
        : isFailed
        ? _DownloadGlyphState.failed
        : _DownloadGlyphState.idle;

    return Row(
      children: [
        _PreviewActionButton(
          key: const ValueKey('photo-preview-select'),
          tooltip: selected ? '取消选片' : '选片',
          selected: selected,
          onTap: onToggleSelect,
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.fast),
            curve: Motion.swap,
            height: _kActionBarHeight,
            width: _kActionBarHeight,
            decoration: BoxDecoration(
              color: selected
                  ? AppColors.ink.withValues(alpha: 0.22)
                  : AppColors.glass,
              borderRadius: radius,
            ),
            child: Center(
              child: GlyphIcon(
                selected ? AppGlyph.check : AppGlyph.select,
                size: 20,
                color: selected ? AppColors.paper : AppColors.ink2,
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final reduced = Motion.reduced(context);
              return Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _PreviewActionButton(
                  key: const ValueKey('photo-preview-download'),
                  tooltip: batchMode ? batchLabel : downloadTooltip,
                  onTap: onDownload,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: batchMode ? 1 : 0),
                    duration: reduced ? Duration.zero : Motion.base,
                    curve: Motion.swap,
                    child: AnimatedSwitcher(
                      duration: Motion.of(context, Motion.base),
                      child: batchMode
                          ? Padding(
                              padding: const EdgeInsetsDirectional.only(
                                start: 8,
                                end: 4,
                              ),
                              child: Text(
                                batchLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: AppText.tabular,
                                  color: AppColors.onPaper,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    builder: (context, expansion, label) => Container(
                      width:
                          _kActionBarHeight +
                          (constraints.maxWidth - _kActionBarHeight) *
                              expansion,
                      height: _kActionBarHeight,
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          AppColors.glass,
                          AppColors.paper,
                          expansion,
                        ),
                        borderRadius: radius,
                      ),
                      clipBehavior: Clip.hardEdge,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _DownloadGlyph(
                            state: glyphState,
                            progress: downloadProgress,
                            idleColor: Color.lerp(
                              canDownload ? AppColors.ink2 : AppColors.ink4,
                              AppColors.onPaper,
                              expansion,
                            )!,
                          ),
                          Flexible(
                            child: ClipRect(
                              child: Align(
                                widthFactor: expansion,
                                child: label,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PreviewActionButton extends StatelessWidget {
  const _PreviewActionButton({
    super.key,
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.selected,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;
  final bool? selected;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      selected: selected,
      label: tooltip,
      excludeSemantics: true,
      onTap: onTap,
      child: Pressable(onTap: onTap, child: child),
    ),
  );
}
