import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'pairing_models.dart';
import 'pairing_service_base.dart';

PairingService createPairingService() {
  if (!Platform.isAndroid && !Platform.isIOS) {
    return const UnsupportedPairingService();
  }
  return PlatformPairingService();
}

/// Method-channel bridge used on Android and iOS.
///
/// Channel missing (tests, desktop preview, a platform without the native
/// implementation) degrades to the unsupported result instead of throwing.
class PlatformPairingService implements PairingService {
  static const _pairing = MethodChannel('iem/pairing');
  static const _nfc = MethodChannel('iem/nfc');

  bool _permissionRequested = false;

  @override
  Future<PairingCapabilities> capabilities() async {
    var nfcSupported = false;
    try {
      nfcSupported = await _nfc.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      // The NFC channel is not implemented on this platform.
    } on PlatformException {
      // A missing radio is a capability, not a failure.
    } catch (_) {
      // Treat an unavailable channel as unsupported.
    }

    var wifiJoin = Platform.isAndroid;
    var secureStorage = false;
    var wifiSettings = Platform.isAndroid;
    try {
      final raw = await _pairing.invokeMethod<Map<Object?, Object?>>(
        'capabilities',
      );
      if (raw != null) {
        wifiJoin = raw['wifiJoin'] == true;
        secureStorage = raw['secureStorage'] == true;
        wifiSettings = raw['wifiSettings'] == true;
      }
    } on MissingPluginException {
      wifiJoin = false;
    } catch (_) {
      wifiJoin = false;
    }

    return PairingCapabilities(
      nfc: nfcSupported,
      wifiJoin: wifiJoin,
      secureStorage: secureStorage,
      wifiSettings: wifiSettings,
    );
  }

  @override
  Future<NfcTagPayload?> readNfcTag() async {
    try {
      final raw = await _nfc.invokeMethod<Map<Object?, Object?>>('readTag');
      if (raw == null) return null;
      if (raw['cancelled'] == true) return null;
      if (raw['ok'] != true) {
        throw PairingException(
          raw['errorCode'] as String? ?? 'NFC_FAILED',
          raw['message'] as String? ?? '没有读到 NFC 标签，请重试。',
        );
      }
      return NfcTagPayload.fromMap(raw);
    } on MissingPluginException {
      throw const PairingException(
        'NFC_UNSUPPORTED',
        '当前平台不支持 NFC 配对，请手动输入相机 Wi-Fi。',
      );
    } on PlatformException catch (error) {
      throw PairingException(error.code, error.message ?? '读取 NFC 标签失败，请重试。');
    }
  }

  @override
  Future<void> cancelNfcRead() async {
    try {
      await _nfc.invokeMethod<void>('cancel');
    } catch (_) {
      // Nothing to cancel on a platform without NFC.
    }
  }

  @override
  Future<WifiJoinResult> joinCameraWifi({
    required String ssid,
    required String password,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    await _requestAndroidWifiPermission();
    try {
      final raw = await _pairing.invokeMethod<Map<Object?, Object?>>(
        'joinWifi',
        {
          'ssid': ssid,
          'password': password,
          'timeoutMs': timeout.inMilliseconds,
        },
      );
      if (raw == null) {
        return const WifiJoinResult(
          ok: false,
          errorCode: 'NO_RESULT',
          message: '连接相机 Wi-Fi 没有返回结果，请重试。',
        );
      }
      return WifiJoinResult.fromMap(raw);
    } on MissingPluginException {
      return const WifiJoinResult(
        ok: false,
        errorCode: 'UNSUPPORTED',
        message: '当前平台不支持自动连接相机 Wi-Fi，请在系统设置中手动连接。',
      );
    } on PlatformException catch (error) {
      return WifiJoinResult(
        ok: false,
        errorCode: error.code,
        message: error.message ?? '连接相机 Wi-Fi 失败，请重试。',
      );
    }
  }

  @override
  Future<CameraWifiStatus> currentWifiStatus() async {
    try {
      final raw = await _pairing.invokeMethod<Map<Object?, Object?>>(
        'currentWifi',
      );
      return raw == null
          ? CameraWifiStatus.unknown
          : CameraWifiStatus.fromMap(raw);
    } catch (_) {
      return CameraWifiStatus.unknown;
    }
  }

  @override
  Future<void> disconnectCameraWifi() async {
    try {
      await _pairing.invokeMethod<void>('disconnectWifi');
    } catch (_) {
      // Best effort: clearing the saved pairing must still work.
    }
  }

  @override
  Future<void> openWifiSettings() async {
    try {
      await _pairing.invokeMethod<void>('openWifiSettings');
    } catch (_) {
      // Best effort: desktop previews have no settings shortcut.
    }
  }

  @override
  Future<bool> openSettingsHome() async {
    try {
      return await _pairing.invokeMethod<bool>('openSettingsHome') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> savePassword(String ssid, String password) async {
    try {
      return await _pairing.invokeMethod<bool>('saveSecret', {
            'ssid': ssid,
            'password': password,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> loadPassword(String ssid) async {
    try {
      return await _pairing.invokeMethod<String>('loadSecret', {'ssid': ssid});
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> deletePassword(String ssid) async {
    try {
      return await _pairing.invokeMethod<bool>('deleteSecret', {
            'ssid': ssid,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _requestAndroidWifiPermission() async {
    if (!Platform.isAndroid || _permissionRequested) return;
    _permissionRequested = true;
    try {
      var status = await Permission.nearbyWifiDevices.status;
      if (status.isDenied) {
        status = await Permission.nearbyWifiDevices.request();
      }
      if (!status.isGranted) {
        // Android 10–12 still consult location permission. The app asks for it
        // at launch, so only retry when the user has not permanently denied it.
        final location = await Permission.locationWhenInUse.status;
        if (location.isDenied) {
          await Permission.locationWhenInUse.request();
        }
      }
    } catch (_) {
      // The native channel maps a rejected permission to a readable error.
    }
  }
}
