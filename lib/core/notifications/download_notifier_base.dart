/// Mirrors the ongoing download queue into the Android 16+ live-update
/// notification.
abstract class DownloadNotifier {
  void showProgress({
    required int completed,
    required int total,
    required int percent,
    required int failed,
  });

  void complete({
    required int completed,
    required int total,
    required int failed,
  });

  void cancel();
}

/// Used on platforms without a live-update notification and in tests.
class NoopDownloadNotifier implements DownloadNotifier {
  const NoopDownloadNotifier();

  @override
  void showProgress({
    required int completed,
    required int total,
    required int percent,
    required int failed,
  }) {}

  @override
  void complete({
    required int completed,
    required int total,
    required int failed,
  }) {}

  @override
  void cancel() {}
}
