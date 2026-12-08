import 'package:flutter/material.dart';

import '../../app/app_glyphs.dart';
import '../../app/app_theme.dart';
import '../../core/format.dart';
import '../../core/images/thumb_image.dart';
import '../../state/album_photo.dart';
import '../../state/app_settings.dart';
import '../../state/camera_controller.dart';
import '../../widgets/app_widgets.dart';

/// Confirms [photos] and returns true when at least one transfer was queued.
Future<bool> startPhotoDownloadFlow(
  BuildContext context,
  CameraController controller,
  List<AlbumPhoto> photos, {
  bool import = false,
}) async {
  if (photos.isEmpty) {
    await showAppDialog(
      context,
      title: '还没有选择照片',
      message: '在相册中长按照片，或点右上角的选择按钮，选中照片后再下载。',
    );
    return false;
  }
  if (!controller.isConnected) {
    await showAppDialog(
      context,
      title: '尚未连接相机',
      message: '请先连接相机的 DIRECT-xxxx Wi-Fi，连接成功后再下载照片。',
      icon: AppGlyph.wifiOff,
      tone: AppColors.danger,
    );
    return false;
  }

  final settings = controller.settings;
  final downloadable = <AlbumPhoto>[];
  var skipped = 0;
  for (final photo in photos) {
    if (photo.importResFor(settings) == null) {
      skipped++;
    } else {
      downloadable.add(photo);
    }
  }
  if (downloadable.isEmpty) {
    await showAppDialog(
      context,
      title: '无法下载照片',
      message: '所选照片没有可用的下载地址，请刷新相册后重试。',
      icon: AppGlyph.alert,
      tone: AppColors.danger,
    );
    return false;
  }

  final choice = await showAppSheet<_DownloadChoice>(
    context,
    child: _DownloadConfirmSheet(
      photos: downloadable,
      settings: settings,
      skippedCount: skipped,
      import: import,
    ),
  );
  if (choice == null || !context.mounted) return false;

  // The album can hold a whole card; a deliberate selection should still be
  // able to cover only the newest frame of a large import. "Latest" sorts by
  // capture date first so it does not depend on the order the user tapped.
  final planned = choice.limit == null
      ? downloadable
      : (List<AlbumPhoto>.of(downloadable)..sort(compareAlbumPhotos))
            .take(choice.limit!)
            .toList(growable: false);
  final error = controller.enqueueDownloads(planned);
  if (error != null) {
    if (context.mounted) {
      await showAppDialog(
        context,
        title: import ? '无法开始导入' : '无法开始下载',
        message: error,
        icon: AppGlyph.alert,
        tone: AppColors.danger,
      );
    }
    return false;
  }

  // The current page stays open; the header download entry tracks the queue.
  if (controller.selectedCount == 0) controller.exitSelectionMode();
  return true;
}

/// What the confirmation sheet returns: a limit of `null` means every photo.
class _DownloadChoice {
  const _DownloadChoice({this.limit});

  final int? limit;
}

class _DownloadConfirmSheet extends StatefulWidget {
  const _DownloadConfirmSheet({
    required this.photos,
    required this.settings,
    required this.skippedCount,
    this.import = false,
  });

  final List<AlbumPhoto> photos;
  final AppSettings settings;
  final int skippedCount;
  final bool import;

  @override
  State<_DownloadConfirmSheet> createState() => _DownloadConfirmSheetState();
}

class _DownloadConfirmSheetState extends State<_DownloadConfirmSheet> {
  /// Above this many photos the sheet offers "latest N" as the default.
  static const int _batchLimit = 20;

  late bool _latestOnly = widget.photos.length > _batchLimit;

  List<AlbumPhoto> get _planned {
    if (!_latestOnly || widget.photos.length <= _batchLimit) {
      return widget.photos;
    }
    final sorted = List<AlbumPhoto>.of(widget.photos)..sort(compareAlbumPhotos);
    return sorted.take(_batchLimit).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final photos = _planned;
    final totalBytes = photos.fold<int>(0, (sum, photo) {
      return sum + (photo.importResFor(widget.settings)?.size ?? 0);
    });
    final qualityLabel = widget.settings.quality.label;
    final offerLimit = widget.photos.length > _batchLimit;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.import ? '导入 ${photos.length} 张照片' : '下载 ${photos.length} 张照片',
          style: AppText.heading,
        ),
        const SizedBox(height: 6),
        Text(
          '照片将保存到系统相册。',
          style: const TextStyle(
            fontSize: 12,
            height: 1.5,
            color: AppColors.ink2,
          ),
        ),
        if (widget.skippedCount > 0) ...[
          const SizedBox(height: 6),
          Text(
            '有 ${widget.skippedCount} 张照片没有可用的下载地址，将自动跳过。',
            style: const TextStyle(
              fontSize: 11,
              height: 1.5,
              color: AppColors.warn,
            ),
          ),
        ],
        if (offerLimit) ...[
          const SizedBox(height: 14),
          AppSegmented<bool>(
            key: const ValueKey('download-batch-limit'),
            values: const [true, false],
            selected: _latestOnly,
            labelOf: (latest) =>
                latest ? '最新 $_batchLimit 张' : '全部 ${widget.photos.length} 张',
            keyOf: (latest) => ValueKey(
              latest ? 'download-limit-latest' : 'download-limit-all',
            ),
            onChanged: (latest) => setState(() => _latestOnly = latest),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              _latestOnly
                  ? '大卡一次跑完可能很久；已选最新的 $_batchLimit 张，其余随时可再拉。'
                  : '将按拍摄时间从新到旧下载全部 ${widget.photos.length} 张。',
              style: const TextStyle(
                fontSize: 11,
                height: 1.5,
                color: AppColors.ink2,
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        _SelectedPreview(photos: photos),
        const SizedBox(height: 16),
        AppCard(
          children: [
            InfoRow(label: '照片数量', value: '${photos.length} 张'),
            InfoRow(label: '传输质量', value: qualityLabel),
            InfoRow(label: '预计大小', value: formatBytes(totalBytes)),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            AppTextButton(
              label: '取消',
              color: AppColors.ink2,
              fontSize: 14,
              fontWeight: FontWeight.w400,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              onPressed: () => Navigator.of(context).pop(),
            ),
            const Spacer(),
            SizedBox(
              width: 148,
              child: PrimaryButton(
                label: widget.import ? '开始导入' : '开始下载',
                onPressed: () => Navigator.of(
                  context,
                ).pop(_DownloadChoice(limit: _latestOnly ? _batchLimit : null)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SelectedPreview extends StatelessWidget {
  const _SelectedPreview({required this.photos});

  final List<AlbumPhoto> photos;

  @override
  Widget build(BuildContext context) {
    const maxVisible = 4;
    final visible = photos.take(maxVisible).toList();
    final remaining = photos.length - visible.length;

    return Row(
      children: [
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 54,
              height: 54,
              child: _SheetThumb(photo: visible[i]),
            ),
          ),
        ],
        if (remaining > 0) ...[
          const SizedBox(width: 8),
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: AppColors.raised2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                '+$remaining',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink2,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _SheetThumb extends StatelessWidget {
  const _SheetThumb({required this.photo});

  final AlbumPhoto photo;

  @override
  Widget build(BuildContext context) {
    final preview = photo.preview;
    if (preview == null) {
      return const ColoredBox(
        color: AppColors.raised,
        child: Center(
          child: GlyphIcon(AppGlyph.imageOff, size: 18, color: AppColors.ink4),
        ),
      );
    }
    return Image(
      image: thumbImageFor(
        id: photo.id,
        profile: preview.profile,
        url: preview.url,
      ),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, sync) {
        if (frame != null || sync) return child;
        return const ColoredBox(color: AppColors.raised);
      },
      errorBuilder: (context, error, stackTrace) {
        return const ColoredBox(
          color: AppColors.raised,
          child: Center(
            child: GlyphIcon(
              AppGlyph.imageOff,
              size: 18,
              color: AppColors.ink4,
            ),
          ),
        );
      },
    );
  }
}
