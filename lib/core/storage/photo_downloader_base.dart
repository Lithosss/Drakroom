import 'dart:async';

import '../dlna/models.dart';

class DownloadResult {
  const DownloadResult({
    required this.path,
    required this.displayPath,
    required this.bytes,
    required this.fileName,
    required this.profile,
  });

  /// Platform locator for the saved photo (content URI, Photos identifier or
  /// file URI), not a path inside the app sandbox.
  final String path;

  /// Human-readable album location shown in the download list.
  final String displayPath;
  final int bytes;
  final String fileName;
  final String profile;
}

/// A user-facing download failure raised by a downloader implementation.
class PhotoDownloadException implements Exception {
  const PhotoDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised when the caller (pause/cancel) aborts a transfer. This is normal
/// control flow, not a camera error, so the queue keeps the task's paused or
/// canceled state instead of showing a failure.
class DownloadCanceledException implements Exception {
  const DownloadCanceledException();

  @override
  String toString() => '下载已取消';
}

/// One-shot signal used by the queue to abort a running transfer. Downloader
/// implementations listen to [whenCanceled] and stop their HTTP work.
class DownloadCancellation {
  final Completer<void> _canceled = Completer<void>();

  bool get isCanceled => _canceled.isCompleted;

  Future<void> get whenCanceled => _canceled.future;

  void cancel() {
    if (!_canceled.isCompleted) _canceled.complete();
  }
}

/// Identity of one queued import.
///
/// Downloaders that keep their own queue (the iOS background session) need to
/// recognise a task before Flutter starts it, so the same id travels with the
/// queued item and with the download call that later awaits it.
class DownloadTicket {
  const DownloadTicket({required this.queueId, this.thumbnailUrl});

  /// Stable id of the queue entry (`DownloadTask.id`).
  final String queueId;

  /// Camera preview of the photo, used by the Live Activity to show the frame
  /// that is being transferred right now.
  final String? thumbnailUrl;
}

/// One entry of the remaining queue, handed to a downloader that can run the
/// batch on its own while the Flutter isolate is suspended.
class PrimedDownload {
  const PrimedDownload({
    required this.ticket,
    required this.res,
    required this.fileName,
    required this.profile,
  });

  final DownloadTicket ticket;
  final DlnaRes res;
  final String fileName;
  final String profile;
}

abstract class PhotoDownloader {
  Future<DownloadResult> download(
    DlnaRes res, {
    required String fileName,
    required String profile,
    DownloadTicket? ticket,
    void Function(int received, int? total)? onProgress,
    DownloadCancellation? cancellation,
  });

  Future<void> dispose();
}

/// A downloader that keeps its own queue (the iOS background session).
///
/// Implementations run the batch natively, so the Flutter queue only has to
/// hand over what is still waiting and to await each task's result. It extends
/// [PhotoDownloader] so a `PhotoDownloader` field promotes on an `is` test.
abstract interface class QueuePrimingDownloader implements PhotoDownloader {
  void primeQueue(
    List<PrimedDownload> remaining, {
    required int concurrency,
    required int batchTotal,
  });
}

String sanitizePhotoFileName(String raw) {
  var name = raw.trim();
  name = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_');
  name = name.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.isEmpty) name = 'photo';
  if (!name.contains('.')) name = '$name.jpg';
  if (name.length > 120) {
    final dot = name.lastIndexOf('.');
    final extension = dot > 0 ? name.substring(dot) : '';
    name = name.substring(0, 120 - extension.length) + extension;
  }
  return name;
}
