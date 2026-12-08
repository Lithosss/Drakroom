import 'package:flutter/material.dart';

import '../../app/app_glyphs.dart';
import '../../app/app_theme.dart';
import '../../core/format.dart';
import '../../state/album_photo.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';

/// Opens the "browse by date" selector for the camera album.
///
/// The selector is useful before the full album has loaded: dates appear as
/// soon as the camera's `Date` folder has been read, and choosing one starts
/// loading exactly that day's folder.
Future<void> showAlbumDateSearch(
  BuildContext context,
  CameraController controller,
) {
  return showAppSheet<void>(
    context,
    child: _DateSearchSheet(controller: controller),
  );
}

class _DateSearchSheet extends StatelessWidget {
  const _DateSearchSheet({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ConstrainedBox(
      key: const ValueKey('album-date-sheet'),
      constraints: BoxConstraints(maxHeight: media.size.height * 0.65),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Title and options share one text column on the sheet's gutter;
          // no leading icon, so the block centres on the sheet.
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('按日期查看', style: AppText.sheetTitle),
                SizedBox(height: 4),
                Text('选择相机里的日期文件夹，只加载这一天的照片', style: AppText.secondaryOnGlass),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Flexible(
            child: ListenableBuilder(
              listenable: controller.albumViewChanges,
              builder: (context, _) => _buildBody(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final dates = controller.albumDates;
    if (dates.isEmpty) {
      if (controller.albumLoading ||
          controller.phase == ConnectionPhase.connecting) {
        return const _SheetMessage(
          icon: AppGlyph.download,
          title: '正在读取相机日期',
          message: '日期一出现就可以先打开这一天的照片。',
          busy: true,
        );
      }
      if (controller.albumError != null) {
        return _SheetMessage(
          icon: AppGlyph.alert,
          title: '日期读取失败',
          message: controller.albumError!,
          actionLabel: '重新读取',
          onAction: controller.refreshAlbum,
        );
      }
      return const _SheetMessage(
        icon: AppGlyph.calendar,
        title: '相机里还没有可选的日期',
        message: '拍摄后刷新相册，日期会出现在这里。',
      );
    }

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        _DateOption(
          key: const ValueKey('date-option-all'),
          label: '全部日期',
          subtitle: '显示相机里所有日期的照片',
          selected: !controller.hasDateFilter,
          onTap: () {
            controller.clearAlbumDateFilter();
            Navigator.of(context).pop();
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
          child: Text(
            '相机日期',
            style: AppText.meta.copyWith(
              fontWeight: FontWeight.w600,
              color: AppColors.ink2,
            ),
          ),
        ),
        for (final group in dates)
          _DateOption(
            key: ValueKey('date-option-${_dateKey(group.date)}'),
            label: formatDate(group.date),
            subtitle: _dateSubtitle(group),
            selected:
                controller.selectedDate != null &&
                _sameDay(controller.selectedDate!, group.date),
            busy: !group.loaded && controller.albumLoading,
            onTap: () {
              controller.selectAlbumDate(group.date);
              Navigator.of(context).pop();
            },
          ),
        if (controller.dateFilterError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Row(
              children: [
                const GlyphIcon(
                  AppGlyph.alert,
                  size: 15,
                  color: AppColors.warn,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    controller.dateFilterError!,
                    style: AppText.meta.copyWith(color: AppColors.warn),
                  ),
                ),
                AppTextButton(
                  label: '重试',
                  color: AppColors.warn,
                  onPressed: controller.retrySelectedDate,
                ),
              ],
            ),
          ),
        if (controller.failedBuckets > 0 && controller.dateFilterError == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Text(
              '有 ${controller.failedBuckets} 个日期没有读取成功，选择对应日期可再次尝试。',
              style: AppText.meta.copyWith(color: AppColors.ink2),
            ),
          ),
      ],
    );
  }

  String _dateSubtitle(AlbumDateGroup group) {
    if (!group.loaded) {
      if (controller.albumLoading || controller.dateFilterLoading) {
        return '正在读取这一天的照片…';
      }
      return '尚未读取';
    }
    if (group.photoCount == 0) return '这一天没有照片';
    return '${group.photoCount} 张照片';
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _dateKey(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}

/// One date row: label and count on the sheet's text column, state on the
/// right (a check when chosen, a spinner while it reads). No icon discs or
/// grey fills: on the translucent card they read as smudges.
class _DateOption extends StatelessWidget {
  const _DateOption({
    super.key,
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.busy = false,
  });

  final String label;
  final String subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        splashColor: AppColors.paper.withValues(alpha: 0.05),
        highlightColor: AppColors.paper.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: AppText.rowTitle.copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        fontFeatures: AppText.tabular,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: AppText.secondaryOnGlass.copyWith(height: 1.3),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SizedBox.square(
                dimension: 20,
                child: busy
                    ? const Padding(
                        padding: EdgeInsets.all(2),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.ink2,
                        ),
                      )
                    : selected
                    ? const GlyphIcon(
                        AppGlyph.okCircle,
                        size: 20,
                        color: AppColors.paper,
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetMessage extends StatelessWidget {
  const _SheetMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.busy = false,
    this.actionLabel,
    this.onAction,
  });

  final AppGlyph icon;
  final String title;
  final String message;
  final bool busy;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 28,
            child: busy
                ? const Padding(
                    padding: EdgeInsets.all(4),
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.ink2,
                    ),
                  )
                : GlyphIcon(icon, size: 24, color: AppColors.ink2),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.3,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppText.secondaryOnGlass,
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 14),
            AppTextButton(
              label: actionLabel!,
              color: AppColors.paper,
              height: 34,
              onPressed: onAction,
            ),
          ],
        ],
      ),
    );
  }
}
