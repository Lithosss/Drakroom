/// Application-wide constants and development overrides.
///
/// The defaults target the Sony A6000, whose DLNA media server is
/// reachable at a fixed address while the phone is joined to the camera's
/// `DIRECT-xxxx` Wi-Fi network.
abstract final class AppConfig {
  static const appName = 'Darkroom';

  static const defaultDdUrl = 'http://10.0.0.1:64321/DmsDesc.xml';

  /// Optional build-time override used by the preview harness / mock camera:
  /// `flutter run --dart-define=IEM_DD_URL=http://127.0.0.1:8099/DmsDesc.xml`.
  static const ddUrlOverride = String.fromEnvironment('IEM_DD_URL');

  /// Connect automatically on launch. Only intended for previews and CI.
  static const autoConnect = bool.fromEnvironment('IEM_AUTO_CONNECT');

  /// Preview-only SSID, because browsers cannot read the Wi-Fi network name.
  static const wifiNameOverride = String.fromEnvironment('IEM_WIFI_NAME');

  static String get initialDdUrl =>
      ddUrlOverride.isEmpty ? defaultDdUrl : ddUrlOverride;
}
