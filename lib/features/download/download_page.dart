import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_glyphs.dart';
import '../../app/app_theme.dart';
import '../../app/motion.dart';
import '../../core/format.dart';
import '../../core/images/thumb_image.dart';
import '../../state/album_photo.dart';
import '../../state/app_settings.dart';
import '../../state/camera_controller.dart';
import '../../state/download_task.dart';
import '../../widgets/app_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../album/download_flow.dart';

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key, required this.controller});

  final CameraController controller;

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage>
    with SingleTickerProviderStateMixin {
  /// "清除已结束" (§4.2): finished rows fold away one after another, 30 ms
  /// apart, before the queue drops them, instead of vanishing together.
  late final AnimationController _clear = AnimationController(vsync: this);
  Map<String, int> _clearing = const {};

  static const _collapse = Motion.base;

  void _clearFinished() {
    if (_clearing.isNotEmpty) return;
    final finished = [
      for (final task in _orderedTasks)
        if (!task.status.isActive && task.status != DownloadStatus.paused)
          task.id,
    ];
    if (finished.isEmpty) return;
    final reduced = Motion.reduced(context);
    if (reduced) {
      _controller.clearFinishedDownloads();
      return;
    }
    final count = finished.length.clamp(1, Motion.staggerCap);
    setState(() {
      _clearing = {
        for (var i = 0; i < finished.length; i++)
          finished[i]: i.clamp(0, Motion.staggerCap - 1),
      };
      _selectedTaskIds.removeAll(finished);
    });
    _clear.duration = _collapse + Motion.staggerCollapse * (count - 1);
    _clear.forward(from: 0).whenCompleteOrCancel(() {
      if (!mounted) return;
      _controller.clearFinishedDownloads();
      setState(() => _clearing = const {});
      _clear.value = 0;
    });
  }

  /// 1 → 0 for the row at stagger slot [slot] while a clear is running.
  double _rowPresence(int slot) {
    final total = _clear.duration?.inMicroseconds ?? 0;
    if (total == 0) return 1;
    final start = (Motion.staggerCollapse * slot).inMicroseconds / total;
    final span = _collapse.inMicroseconds / total;
    final t = ((_clear.value - start) / span).clamp(0.0, 1.0);
    return 1 - Motion.swap.transform(t);
  }

  @override
  void dispose() {
    _clear.dispose();
    super.dispose();
  }

  final Set<String> _selectedTaskIds = <String>{};
  bool _managing = false;

  CameraController get _controller => widget.controller;

  List<DownloadTask> get _orderedTasks {
    final allTasks = _controller.downloadTasks;
    return [
      ...allTasks.where((task) => task.isActive),
      ...allTasks.where((task) => !task.isActive).toList().reversed,
    ];
  }

  List<DownloadTask> get _selectedTasks => [
    for (final task in _controller.downloadTasks)
      if (_selectedTaskIds.contains(task.id)) task,
  ];

  void _toggleManaging() {
    setState(() {
      _managing = !_managing;
      if (!_managing) _selectedTaskIds.clear();
    });
  }

  void _toggleTask(DownloadTask task) {
    setState(() {
      if (!_selectedTaskIds.remove(task.id)) {
        _selectedTaskIds.add(task.id);
      }
    });
  }

  void _selectAll(List<DownloadTask> tasks) {
    setState(() {
      _selectedTaskIds
        ..clear()
        ..addAll(tasks.map((task) => task.id));
    });
  }

  void _clearSelection() {
    setState(_selectedTaskIds.clear);
  }

  void _runBatch(void Function(List<DownloadTask>) action) {
    final selected = _selectedTasks;
    if (selected.isEmpty) return;
    action(selected);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: AppColors.canvas,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: AppColors.canvas,
        extendBody: true,
        body: ListenableBuilder(
          listenable: Listenable.merge([
            _controller.transferViewChanges,
            _controller.selectionChanges,
          ]),
          builder: (context, _) {
            final tasks = _orderedTasks;
            final managing = _managing && tasks.isNotEmpty;
            final pending = managing
                ? const <AlbumPhoto>[]
                : _controller.selectedPhotos;
            final selected = _selectedTasks;
            final hasFinished = tasks.any(
              (task) =>
                  task.status == DownloadStatus.completed ||
                  task.status == DownloadStatus.failed ||
                  task.status == DownloadStatus.canceled,
            );
            final canPause = selected.any(
              (task) =>
                  task.status == DownloadStatus.queued ||
                  task.status == DownloadStatus.downloading,
            );
            final canRetry = selected.any(
              (task) =>
                  task.status.canRetry || task.status == DownloadStatus.paused,
            );
            final canCancel = selected.any(
              (task) =>
                  task.status.isActive || task.status == DownloadStatus.paused,
            );

            final media = MediaQuery.paddingOf(context);
            final contentTop =
                media.top +
                AppSizes.headerTopGap +
                AppSizes.downloadHeaderHeight +
                12;
            final batchInset = managing
                ? AppSizes.downloadBatchBarHeight + media.bottom
                : 0.0;

            return Stack(
              children: [
                Positioned.fill(
                  child: tasks.isEmpty && pending.isEmpty
                      ? _DownloadEmptyState(
                          topPadding: contentTop,
                          bottomPadding: media.bottom + 20,
                        )
                      : CustomScrollView(
                          slivers: [
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                AppSizes.pageHorizontalPadding,
                                contentTop,
                                AppSizes.pageHorizontalPadding,
                                batchInset + media.bottom + 24,
                              ),
                              sliver: SliverMainAxisGroup(
                                slivers: [
                                  if (pending.isNotEmpty) ...[
                                    SliverToBoxAdapter(
                                      child: _pendingHeader(context, pending),
                                    ),
                                    SliverList.separated(
                                      itemCount: pending.length,
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(height: 10),
                                      itemBuilder: (context, index) =>
                                          _DownloadPhotoTile(
                                            photo: pending[index],
                                            controller: _controller,
                                          ),
                                    ),
                                  ],
                                  if (tasks.isNotEmpty) ...[
                                    SliverToBoxAdapter(
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          top: pending.isEmpty ? 0 : 20,
                                          bottom: 10,
                                        ),
                                        child: _TransferSummary(
                                          controller: _controller,
                                          tasks: tasks,
                                        ),
                                      ),
                                    ),
                                    SliverList.separated(
                                      key: const ValueKey('transfer-list'),
                                      itemCount: tasks.length,
                                      findItemIndexCallback: (key) {
                                        final i = tasks.indexWhere(
                                          (task) =>
                                              task.id ==
                                              (key as ValueKey<String>).value,
                                        );
                                        return i < 0 ? null : i;
                                      },
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(height: 10),
                                      itemBuilder: (context, index) =>
                                          _taskTile(tasks[index], managing),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: HeaderBackdrop(
                    solidHeight:
                        media.top +
                        AppSizes.headerTopGap +
                        AppSizes.downloadHeaderHeight,
                    fadeHeight: 24,
                    overContent: tasks.isNotEmpty || pending.isNotEmpty,
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _DownloadHeader(
                    statusText: _downloadStatusLine(_controller, tasks),
                    hasFinished: hasFinished,
                    managing: managing,
                    canManage: tasks.isNotEmpty,
                    onToggleManaging: _toggleManaging,
                    onClearFinished: _clearFinished,
                  ),
                ),
                if (managing)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _BatchActionBar(
                      selectedCount: selected.length,
                      allSelected: selected.length == tasks.length,
                      canRetry: canRetry,
                      canPause: canPause,
                      canCancel: canCancel,
                      onSelectAll: () => _selectAll(tasks),
                      onClearSelection: _clearSelection,
                      onRetry: () => _runBatch(_controller.retryDownloads),
                      onPause: () => _runBatch(_controller.pauseDownloads),
                      onCancel: () => _runBatch(_controller.cancelDownloads),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _pendingHeader(BuildContext context, List<AlbumPhoto> photos) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: AppSectionHead(
        title: '待下载',
        large: true,
        padding: const EdgeInsets.only(bottom: 10),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppTextButton(
              key: const ValueKey('queue-clear-selection'),
              label: '清除已选',
              flat: true,
              onPressed: _controller.clearPhotoSelection,
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 120,
              child: PrimaryButton(
                key: const ValueKey('queue-download'),
                label: '下载 ${photos.length} 张',
                height: 36,
                radius: 18,
                onPressed: () =>
                    startPhotoDownloadFlow(context, _controller, photos),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskTile(DownloadTask task, bool managing) {
    final tile = _DownloadPhotoTile(
      photo: task.photo,
      task: task,
      controller: _controller,
      selected: managing && _selectedTaskIds.contains(task.id),
      onToggle: managing ? () => _toggleTask(task) : null,
    );
    final key = ValueKey(task.id);
    final slot = _clearing[task.id];
    if (slot == null) return KeyedSubtree(key: key, child: tile);
    return AnimatedBuilder(
      key: key,
      animation: _clear,
      child: tile,
      builder: (context, child) {
        final presence = _rowPresence(slot);
        return IgnorePointer(
          child: ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: presence,
              child: Opacity(
                opacity: presence,
                child: Transform.translate(
                  offset: Offset(-24 * (1 - presence), 0),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The line under the title: live throughput while photos are transferring,
/// a short queue state otherwise, and an explicit label when the list is free.
String _downloadStatusLine(
  CameraController controller,
  List<DownloadTask> tasks,
) {
  if (controller.isDownloading) {
    final speed = controller.downloadBytesPerSecond;
    // The first sampling window has to fill before a rate means anything.
    return speed > 0 ? '下载速度 ${formatSpeed(speed)}' : '正在下载…';
  }
  final pending = controller.pendingDownloadCount;
  if (pending > 0) return '队列中 $pending 张 · 等待下载';
  final paused = tasks
      .where((task) => task.status == DownloadStatus.paused)
      .length;
  if (paused > 0) return '已暂停 $paused 张';
  if (controller.selectedCount > 0) return '${controller.selectedCount} 张待下载';
  return tasks.isEmpty ? '暂无下载任务' : '下载已结束';
}

class _DownloadHeader extends StatelessWidget {
  const _DownloadHeader({
    required this.statusText,
    required this.hasFinished,
    required this.managing,
    required this.canManage,
    required this.onToggleManaging,
    required this.onClearFinished,
  });

  final String statusText;
  final bool hasFinished;
  final bool managing;
  final bool canManage;
  final VoidCallback onToggleManaging;
  final VoidCallback onClearFinished;

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return Padding(
      key: const ValueKey('download-header'),
      padding: EdgeInsets.only(
        top: statusBarHeight + AppSizes.headerTopGap,
        left: AppSizes.pageHorizontalPadding,
        right: AppSizes.pageHorizontalPadding,
      ),
      child: SizedBox(
        height: AppSizes.downloadHeaderHeight,
        child: Row(
          children: [
            CircleIconButton(
              icon: AppGlyph.back,
              tooltip: '返回',
              // Translucent tint only: the header band already blurs here.
              backgroundColor: AppColors.glass,
              size: AppSizes.headerActionSize,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('下载', style: AppText.serifTitle),
                  const SizedBox(height: 4),
                  Text(
                    statusText,
                    key: const ValueKey('download-header-status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.secondary.copyWith(height: 1.3),
                  ),
                ],
              ),
            ),
            if ((!managing && hasFinished) || canManage)
              const SizedBox(width: 8),
            if (!managing && hasFinished)
              AppTextButton(
                key: const ValueKey('download-clear-finished'),
                label: '清除已结束',
                color: AppColors.ink3,
                fontWeight: FontWeight.w400,
                height: AppSizes.headerActionSize,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                backgroundColor: AppColors.glass,
                onPressed: onClearFinished,
              ),
            if (!managing && hasFinished && canManage) const SizedBox(width: 8),
            if (canManage)
              AppTextButton(
                key: const ValueKey('download-manage-toggle'),
                label: managing ? '完成' : '管理',
                color: AppColors.ink,
                height: AppSizes.headerActionSize,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                backgroundColor: AppColors.glass,
                onPressed: onToggleManaging,
              ),
          ],
        ),
      ),
    );
  }
}

class _BatchActionBar extends StatelessWidget {
  const _BatchActionBar({
    required this.selectedCount,
    required this.allSelected,
    required this.canRetry,
    required this.canPause,
    required this.canCancel,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRetry,
    required this.onPause,
    required this.onCancel,
  });

  final int selectedCount;
  final bool allSelected;
  final bool canRetry;
  final bool canPause;
  final bool canCancel;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final VoidCallback onRetry;
  final VoidCallback onPause;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('download-batch-bar'),
      color: AppColors.raised,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  '已选 $selectedCount 项',
                  key: const ValueKey('download-selected-count'),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: AppColors.ink2,
                  ),
                ),
                const Spacer(),
                AppTextButton(
                  key: const ValueKey('download-select-all'),
                  label: '全选',
                  color: AppColors.ink,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  onPressed: allSelected ? null : onSelectAll,
                ),
                const SizedBox(width: 8),
                AppTextButton(
                  key: const ValueKey('download-deselect-all'),
                  label: '全不选',
                  color: AppColors.ink3,
                  fontWeight: FontWeight.w400,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  onPressed: selectedCount == 0 ? null : onClearSelection,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: _BatchButton(
                    key: const ValueKey('download-retry-selected'),
                    label: '重试',
                    icon: AppGlyph.retry,
                    onPressed: canRetry ? onRetry : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _BatchButton(
                    key: const ValueKey('download-pause-selected'),
                    label: '暂停',
                    icon: AppGlyph.pause,
                    onPressed: canPause ? onPause : null,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _BatchButton(
                    key: const ValueKey('download-cancel-selected'),
                    label: '取消',
                    icon: AppGlyph.stop,
                    onPressed: canCancel ? onCancel : null,
                    destructive: true,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BatchButton extends StatelessWidget {
  const _BatchButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final AppGlyph icon;
  final VoidCallback? onPressed;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final color = destructive ? AppColors.danger : AppColors.ink;
    return AppTextButton(
      label: label,
      color: color,
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GlyphIcon(icon, size: 16),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _DownloadPhotoTile extends StatelessWidget {
  const _DownloadPhotoTile({
    required this.photo,
    required this.controller,
    this.task,
    this.selected = false,
    this.onToggle,
  });

  final AlbumPhoto photo;
  final CameraController controller;
  final DownloadTask? task;
  final bool selected;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final task = this.task;
    final status = task?.status;
    final res = task?.res ?? photo.importResFor(controller.settings);
    final managing = onToggle != null;
    // §4.3 error: a row that has just failed shakes once; its state text and
    // icon carry the failure after that.
    return Shake(
      when: status == DownloadStatus.failed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onToggle,
        child: AnimatedContainer(
          duration: Motion.fast,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: selected ? AppColors.raised2 : AppColors.raised,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (managing) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: _TaskSelectionMark(selected: selected),
                    ),
                    const SizedBox(width: 10),
                  ],
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 58,
                      height: 58,
                      child: _PhotoThumb(photo: photo),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          photo.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                            color: AppColors.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          res == null
                              ? '没有可用的下载地址'
                              : '${profileDisplayName(res.profile)} · ${formatBytes(res.size)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            height: 1.3,
                            color: AppColors.ink3,
                          ),
                        ),
                        const SizedBox(height: 7),
                        _StatusLine(task: task),
                      ],
                    ),
                  ),
                  if (!managing) ...[
                    const SizedBox(width: 8),
                    AnimatedSwitcher(
                      duration: Motion.of(
                        context,
                        const Duration(milliseconds: 320),
                      ),
                      switchInCurve: Motion.pop,
                      transitionBuilder: (child, animation) => ScaleTransition(
                        scale: Tween(begin: 0.5, end: 1.0).animate(animation),
                        child: FadeTransition(opacity: animation, child: child),
                      ),
                      child: KeyedSubtree(
                        key: ValueKey(status),
                        child: task != null
                            ? _TrailingStatus(
                                task: task,
                                controller: controller,
                              )
                            : CircleIconButton(
                                icon: AppGlyph.close,
                                tooltip: '移除 ${photo.filename}',
                                size: 32,
                                onPressed: () =>
                                    controller.removePhotoSelection(photo.id),
                              ),
                      ),
                    ),
                  ],
                ],
              ),
              // Holds at full for a beat when the row finishes, then folds
              // away (§5.6) instead of disappearing in one frame.
              if (task != null) _RowProgress(task: task),
              if (status == DownloadStatus.completed &&
                  task?.result != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    const GlyphIcon(
                      AppGlyph.okCircle,
                      size: 14,
                      color: AppColors.live,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '已保存到 ${task!.result!.displayPath}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: AppColors.live,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (task != null &&
                  (status == DownloadStatus.failed ||
                      status == DownloadStatus.canceled)) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GlyphIcon(
                      task.status == DownloadStatus.canceled
                          ? AppGlyph.cancelCircle
                          : AppGlyph.alert,
                      size: 14,
                      color: task.status == DownloadStatus.canceled
                          ? AppColors.ink3
                          : AppColors.danger,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        task.error ??
                            (task.status == DownloadStatus.canceled
                                ? '已取消'
                                : '下载失败，请重试。'),
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.45,
                          color: task.status == DownloadStatus.canceled
                              ? AppColors.ink3
                              : AppColors.danger,
                        ),
                      ),
                    ),
                    if (!managing)
                      AppTextButton(
                        label: '重试',
                        color: AppColors.ink,
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        onPressed: () => controller.retryDownload(task),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskSelectionMark extends StatelessWidget {
  const _TaskSelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: Motion.fast,
      width: 23,
      height: 23,
      decoration: BoxDecoration(
        color: selected ? AppColors.paper : AppColors.raised3,
        shape: BoxShape.circle,
      ),
      child: selected
          ? const GlyphIcon(AppGlyph.check, size: 15, color: AppColors.onPaper)
          : null,
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.task});

  final DownloadTask? task;

  @override
  Widget build(BuildContext context) {
    final progress = task?.progress;
    final (text, color) = switch (task?.status) {
      null => ('待确认下载', AppColors.ink3),
      DownloadStatus.queued => ('排队等待下载', AppColors.ink3),
      DownloadStatus.downloading => (
        progress == null ? '正在接收照片…' : '正在接收 ${(progress * 100).round()}%',
        AppColors.ink2,
      ),
      DownloadStatus.paused => ('已暂停，可继续下载', AppColors.ink3),
      DownloadStatus.completed => ('下载完成', AppColors.live),
      DownloadStatus.failed => ('下载失败', AppColors.danger),
      DownloadStatus.canceled => ('已取消', AppColors.ink3),
    };
    return AnimatedDefaultTextStyle(
      duration: Motion.of(context, Motion.fast),
      curve: Motion.swap,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        height: 1.3,
        color: color,
        fontFeatures: AppText.tabular,
      ),
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

class _TrailingStatus extends StatelessWidget {
  const _TrailingStatus({required this.task, required this.controller});

  final DownloadTask task;
  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    if (task.status == DownloadStatus.queued) {
      return const GlyphIcon(AppGlyph.clock, size: 20, color: AppColors.ink3);
    }
    if (task.status == DownloadStatus.downloading) {
      return SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          value: task.progress,
          valueColor: const AlwaysStoppedAnimation<Color>(AppColors.paper),
          backgroundColor: AppColors.line2,
        ),
      );
    }
    if (task.status == DownloadStatus.paused) {
      return CircleIconButton(
        key: ValueKey('download-resume-${task.id}'),
        icon: AppGlyph.play,
        tooltip: '继续下载',
        size: 32,
        iconSize: 20,
        foregroundColor: AppColors.ink,
        onPressed: () => controller.resumeDownload(task),
      );
    }
    if (task.status == DownloadStatus.canceled) {
      return CircleIconButton(
        key: ValueKey('download-retry-${task.id}'),
        icon: AppGlyph.retry,
        tooltip: '重新下载',
        size: 32,
        iconSize: 20,
        foregroundColor: AppColors.ink,
        onPressed: () => controller.retryDownload(task),
      );
    }
    if (task.status == DownloadStatus.completed) {
      return CircleIconButton(
        icon: AppGlyph.okCircle,
        tooltip: '移除记录',
        semanticLabel: '移除这条下载记录',
        size: 32,
        iconSize: 20,
        foregroundColor: AppColors.live,
        onPressed: () => controller.removeDownloadTask(task),
      );
    }
    return CircleIconButton(
      icon: AppGlyph.cancelCircle,
      tooltip: '移除记录',
      semanticLabel: '移除这条失败记录',
      size: 32,
      iconSize: 20,
      foregroundColor: AppColors.danger,
      onPressed: () => controller.removeDownloadTask(task),
    );
  }
}

class _PhotoThumb extends StatelessWidget {
  const _PhotoThumb({required this.photo});

  final AlbumPhoto photo;

  @override
  Widget build(BuildContext context) {
    final preview = photo.preview;
    const placeholder = ColoredBox(
      color: AppColors.raised2,
      child: Center(
        child: GlyphIcon(AppGlyph.imageOff, size: 20, color: AppColors.ink4),
      ),
    );
    if (preview == null) return placeholder;
    return Image(
      image: thumbImageFor(
        id: photo.id,
        profile: preview.profile,
        url: preview.url,
        decodeWidth: 174,
      ),
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}

class _DownloadEmptyState extends StatelessWidget {
  const _DownloadEmptyState({
    required this.topPadding,
    required this.bottomPadding,
  });

  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: const BoxDecoration(
                  color: AppColors.raised,
                  shape: BoxShape.circle,
                ),
                child: const GlyphIcon(
                  AppGlyph.okCircle,
                  size: 38,
                  color: AppColors.ink3,
                ),
              ),
              const SizedBox(height: 16),
              const Text('暂无下载任务', style: AppText.sheetTitle),
              const SizedBox(height: 8),
              const Text(
                '在首页或相册选择照片，确认后即可在这里查看下载进度。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: AppColors.ink3,
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: 180,
                child: PrimaryButton(
                  label: '返回',
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The queue at a glance (§4.2 Transfers): a rolling count of photos landed,
/// one aggregate paper bar, and the throughput or what is left.
class _TransferSummary extends StatelessWidget {
  const _TransferSummary({required this.controller, required this.tasks});

  final CameraController controller;
  final List<DownloadTask> tasks;

  @override
  Widget build(BuildContext context) {
    final done = tasks
        .where((task) => task.status == DownloadStatus.completed)
        .length;
    final failed = tasks.where((task) => task.status.canRetry).length;
    var total = 0, received = 0;
    for (final task in tasks) {
      final size = task.total ?? task.res.size ?? 0;
      total += size;
      received += task.status == DownloadStatus.completed
          ? size
          : task.received.clamp(0, size);
    }
    final fraction = total > 0
        ? received / total
        : (tasks.isEmpty ? 0.0 : done / tasks.length);
    final running = controller.isDownloading;
    final speed = controller.downloadBytesPerSecond;
    final left = (total - received).clamp(0, total);
    final active = tasks.where((task) => task.status.isActive).toList();
    final paused = tasks
        .where((task) => task.status == DownloadStatus.paused)
        .toList();
    return Container(
      key: const ValueKey('download-summary'),
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      decoration: BoxDecoration(
        color: AppColors.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              RollingCount(
                value: done,
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w600,
                  height: 1,
                  letterSpacing: -0.6,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '/ ${tasks.length} 张已保存',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: AppColors.ink3,
                  fontFeatures: AppText.tabular,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: fraction.clamp(0.0, 1.0)),
              duration: Motion.of(context, Motion.base),
              builder: (context, value, _) => LinearProgressIndicator(
                value: value,
                minHeight: 4,
                backgroundColor: AppColors.line2,
                color: failed > 0 && !running
                    ? AppColors.danger
                    : done == tasks.length
                    ? AppColors.live
                    : AppColors.paper,
              ),
            ),
          ),
          const SizedBox(height: 10),
          DefaultTextStyle.merge(
            style: AppText.meta,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    running
                        ? (speed > 0 ? formatSpeed(speed) : '正在下载…')
                        : done == tasks.length
                        ? '全部完成'
                        : failed > 0
                        ? '$failed 张未完成'
                        : '已停止',
                  ),
                ),
                if (running && total > 0) Text('剩余 ${formatBytes(left)}'),
              ],
            ),
          ),
          // §4.2 Transfers: 全部暂停/继续, and 重试失败 only when relevant.
          AnimatedSize(
            duration: Motion.of(context, Motion.base),
            curve: Motion.settle,
            alignment: Alignment.topCenter,
            child: (active.isEmpty && paused.isEmpty && failed == 0)
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Row(
                      children: [
                        if (active.isNotEmpty || paused.isNotEmpty)
                          Expanded(
                            child: PrimaryButton(
                              key: const ValueKey('download-pause-all'),
                              label: active.isNotEmpty ? '全部暂停' : '全部继续',
                              height: 40,
                              variant: ButtonVariant.secondary,
                              leading: GlyphIcon(
                                active.isNotEmpty
                                    ? AppGlyph.pause
                                    : AppGlyph.play,
                                size: 16,
                              ),
                              onPressed: () {
                                HapticFeedback.selectionClick();
                                active.isNotEmpty
                                    ? controller.pauseDownloads(active)
                                    : controller.resumeDownloads(paused);
                              },
                            ),
                          ),
                        if ((active.isNotEmpty || paused.isNotEmpty) &&
                            failed > 0)
                          const SizedBox(width: 10),
                        if (failed > 0)
                          Expanded(
                            child: PrimaryButton(
                              key: const ValueKey('download-retry-failed'),
                              label: '重试失败',
                              height: 40,
                              variant: ButtonVariant.secondary,
                              leading: const GlyphIcon(
                                AppGlyph.retry,
                                size: 16,
                              ),
                              onPressed: () => controller.retryDownloads(
                                tasks.where((task) => task.status.canRetry),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// A row's progress bar. While the task runs or is paused it tracks the
/// transfer; when the task leaves those states the bar fills, waits 200 ms
/// and then collapses over [Motion.base] (§5.6 "item done").
class _RowProgress extends StatefulWidget {
  const _RowProgress({required this.task});

  final DownloadTask task;

  @override
  State<_RowProgress> createState() => _RowProgressState();
}

class _RowProgressState extends State<_RowProgress>
    with SingleTickerProviderStateMixin {
  static const _hold = Duration(milliseconds: 200);

  late final AnimationController _collapse = AnimationController(
    vsync: this,
    duration: _hold + Motion.base,
    value: _shown ? 0 : 1,
  );

  bool get _shown =>
      widget.task.status == DownloadStatus.downloading ||
      widget.task.status == DownloadStatus.paused;

  /// Last value shown while running, so the folding bar keeps its fill.
  double _lastValue = 0;

  @override
  void didUpdateWidget(_RowProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shown) {
      _collapse.value = 0;
    } else if (_collapse.value == 0 && !_collapse.isAnimating) {
      if (Motion.reduced(context)) {
        _collapse.value = 1;
      } else {
        _collapse.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _collapse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final paused = task.status == DownloadStatus.paused;
    final finished = task.status == DownloadStatus.completed;
    return AnimatedBuilder(
      animation: _collapse,
      builder: (context, _) {
        if (_collapse.value >= 1) return const SizedBox.shrink();
        final total = (_hold + Motion.base).inMicroseconds;
        final start = _hold.inMicroseconds / total;
        final t = ((_collapse.value - start) / (1 - start)).clamp(0.0, 1.0);
        final presence = 1 - Motion.settle.transform(t);
        if (_shown) _lastValue = task.progress ?? _lastValue;
        final target = finished
            ? 1.0
            : paused && task.progress == null
            ? 0.0
            : (task.progress ?? _lastValue);
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: presence,
            child: Opacity(
              opacity: presence,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: TweenAnimationBuilder<double>(
                    // Progress ticks arrive every ~120 ms; a tween between
                    // them keeps the bar continuous (§5.10).
                    tween: Tween(end: target),
                    duration: Motion.of(context, Motion.base),
                    builder: (context, value, _) => LinearProgressIndicator(
                      value: _shown && task.progress == null && !paused
                          ? null
                          : value,
                      minHeight: 3,
                      backgroundColor: AppColors.line2,
                      color: paused
                          ? AppColors.ink3
                          : finished
                          ? AppColors.live
                          : AppColors.paper,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
