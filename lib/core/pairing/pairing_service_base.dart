import 'pairing_models.dart';

/// Platform bridge for camera pairing.
///
/// Implementations may be unsupported (web, desktop preview); the UI treats
/// that as a normal state and offers manual Wi-Fi pairing instead.
abstract class PairingService {
  Future<PairingCapabilities> capabilities();

  /// Opens the platform NFC reader UI and returns the tag content.
  ///
  /// [NfcTagPayload.text] carries decoded printable text; [NfcTagPayload.pmmHex]
  /// carries the exact Sony PMM bytes when the platform bridge can provide
  /// them. Returns `null` when the user cancels. Throws [PairingException] for
  /// a missing radio, a disabled NFC switch, or a tag without readable records.
  Future<NfcTagPayload?> readNfcTag();

  Future<void> cancelNfcRead();

  /// Joins the camera access point. Platforms that cannot join Wi-Fi return an
  /// unsuccessful [WifiJoinResult] with an `UNSUPPORTED` code instead of
  /// throwing, so the caller can show manual instructions.
  Future<WifiJoinResult> joinCameraWifi({
    required String ssid,
    required String password,
    Duration timeout = const Duration(seconds: 30),
  });

  Future<CameraWifiStatus> currentWifiStatus();

  Future<void> disconnectCameraWifi();

  Future<void> openWifiSettings();

  /// Opens the system Settings app at its main screen. Returns false when the
  /// platform refused; callers must not substitute another page.
  Future<bool> openSettingsHome();

  Future<bool> savePassword(String ssid, String password);

  Future<String?> loadPassword(String ssid);

  Future<bool> deletePassword(String ssid);
}

/// Used on web and in desktop previews where neither Wi-Fi joining nor NFC
/// reading is available.
class UnsupportedPairingService implements PairingService {
  const UnsupportedPairingService();

  @override
  Future<PairingCapabilities> capabilities() async =>
      PairingCapabilities.unsupported;

  @override
  Future<NfcTagPayload?> readNfcTag() async {
    throw const PairingException(
      'NFC_UNSUPPORTED',
      '当前平台不支持 NFC 配对，请手动输入相机 Wi-Fi。',
    );
  }

  @override
  Future<void> cancelNfcRead() async {}

  @override
  Future<WifiJoinResult> joinCameraWifi({
    required String ssid,
    required String password,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    return const WifiJoinResult(
      ok: false,
      errorCode: 'UNSUPPORTED',
      message: '当前平台不支持自动连接相机 Wi-Fi，请在系统设置中手动连接。',
    );
  }

  @override
  Future<CameraWifiStatus> currentWifiStatus() async =>
      CameraWifiStatus.unknown;

  @override
  Future<void> disconnectCameraWifi() async {}

  @override
  Future<void> openWifiSettings() async {}

  @override
  Future<bool> openSettingsHome() async => false;

  @override
  Future<bool> savePassword(String ssid, String password) async => false;

  @override
  Future<String?> loadPassword(String ssid) async => null;

  @override
  Future<bool> deletePassword(String ssid) async => false;
}
