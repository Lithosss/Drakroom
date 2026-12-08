import 'dart:async';

import '../core/dlna/models.dart';
import '../core/storage/photo_downloader_base.dart';
import 'album_photo.dart';

enum DownloadStatus { queued, downloading, paused, completed, failed, canceled }

extension DownloadStatusX on DownloadStatus {
  String get label => switch (this) {
    DownloadStatus.queued => '排队中',
    DownloadStatus.downloading => '下载中',
    DownloadStatus.paused => '已暂停',
    DownloadStatus.completed => '已完成',
    DownloadStatus.failed => '下载失败',
    DownloadStatus.canceled => '已取消',
  };

  bool get isActive =>
      this == DownloadStatus.queued || this == DownloadStatus.downloading;

  bool get canRetry =>
      this == DownloadStatus.failed || this == DownloadStatus.canceled;
}

/// One photo waiting in (or moving through) the parallel download queue.
class DownloadTask {
  DownloadTask({required this.id, required this.photo, required this.res});

  final String id;
  final AlbumPhoto photo;

  /// The DLNA resource chosen when the task was queued, so later quality
  /// changes do not alter a running transfer.
  final DlnaRes res;

  DownloadStatus status = DownloadStatus.queued;
  double? progress;
  int received = 0;
  int? total;
  String? error;
  DownloadResult? result;

  /// Set while a transfer is running so pause/cancel can abort it.
  DownloadCancellation? cancellation;

  /// Invalidates callbacks from a worker that was paused/canceled and then
  /// superseded by retry/resume.
  int runGeneration = 0;

  /// Completes when this task leaves the queue, including via failure or
  /// disconnect. Callers may await it for single-photo imports.
  final Completer<void> _done = Completer<void>();

  Future<void> get done => _done.future;

  bool get isActive => status.isActive;

  void complete() {
    if (!_done.isCompleted) _done.complete();
  }
}
