/// Sink for the camera transport's diagnostic trace.
///
/// The PTP session reports handshake, index, chunk-fallback and reconnect
/// events through [PtpDiagnostics]; on Android a screen-off transfer cannot be
/// observed through logcat on some ROMs, so the lines are also kept in a
/// bounded file the user can copy from Settings.
abstract class PtpDiagnostics {
  /// Routes the PTP session tracer into this sink. Safe to call repeatedly.
  void install();

  void log(String tag, String message);

  /// Last few hundred lines, oldest first.
  Future<String> read();

  Future<void> clear();
}

/// Used on web (and anywhere a file is not available).
class NoopPtpDiagnostics implements PtpDiagnostics {
  const NoopPtpDiagnostics();

  @override
  void install() {}

  @override
  void log(String tag, String message) {}

  @override
  Future<String> read() async => '';

  @override
  Future<void> clear() async {}
}
