/// Keeps a download queue alive while the app is in the background.
///
/// On Android this starts a `dataSync` foreground service that holds a partial
/// wake lock and a high-performance Wi-Fi lock for as long as the queue runs.
/// Other platforms already handle background transfers themselves (iOS uses a
/// background URLSession for HTTP) or have no equivalent service, so the
/// default implementation does nothing.
abstract class ForegroundTransfer {
  Future<void> start();

  Future<void> stop();
}

/// Used on platforms without a foreground service and in tests.
class NoopForegroundTransfer implements ForegroundTransfer {
  const NoopForegroundTransfer();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}
