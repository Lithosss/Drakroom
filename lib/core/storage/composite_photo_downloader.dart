import '../dlna/models.dart';
import 'photo_downloader_base.dart';

/// Routes DLNA HTTP transfers and Nikon PTP transfers to their own downloaders.
///
/// It also remains a [QueuePrimingDownloader] so the iOS background URLSession
/// can still own the HTTP part of a batch; PTP tasks stay in Dart because their
/// socket belongs to the main isolate.
class CompositePhotoDownloader implements QueuePrimingDownloader {
  const CompositePhotoDownloader({required this.http, required this.ptp});

  final PhotoDownloader http;
  final PhotoDownloader ptp;

  @override
  Future<DownloadResult> download(
    DlnaRes res, {
    required String fileName,
    required String profile,
    DownloadTicket? ticket,
    void Function(int received, int? total)? onProgress,
    DownloadCancellation? cancellation,
  }) {
    if (res.url.startsWith('ptp://')) {
      return ptp.download(
        res,
        fileName: fileName,
        profile: profile,
        ticket: ticket,
        onProgress: onProgress,
        cancellation: cancellation,
      );
    }
    return http.download(
      res,
      fileName: fileName,
      profile: profile,
      ticket: ticket,
      onProgress: onProgress,
      cancellation: cancellation,
    );
  }

  @override
  void primeQueue(
    List<PrimedDownload> remaining, {
    required int concurrency,
    required int batchTotal,
  }) {
    final target = http;
    if (target is! QueuePrimingDownloader) return;
    final httpOnly = remaining
        .where((item) => !item.res.url.startsWith('ptp://'))
        .toList(growable: false);
    if (httpOnly.isEmpty) return;
    target.primeQueue(
      httpOnly,
      concurrency: concurrency,
      batchTotal: httpOnly.length,
    );
  }

  @override
  Future<void> dispose() async {
    await http.dispose();
    await ptp.dispose();
  }
}
