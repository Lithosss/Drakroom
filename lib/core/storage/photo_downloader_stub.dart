import '../dlna/models.dart';
import 'photo_downloader_base.dart';

PhotoDownloader createPhotoDownloader() => UnsupportedPhotoDownloader();

class UnsupportedPhotoDownloader implements PhotoDownloader {
  @override
  Future<DownloadResult> download(
    DlnaRes res, {
    required String fileName,
    required String profile,
    DownloadTicket? ticket,
    void Function(int received, int? total)? onProgress,
    DownloadCancellation? cancellation,
  }) {
    throw UnsupportedError('当前平台暂不支持保存照片');
  }

  @override
  Future<void> dispose() async {}
}
