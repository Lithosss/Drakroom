import 'dart:io';

import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'wifi_name_service_base.dart';

WifiNameService createWifiNameService() => IoWifiNameService();

class IoWifiNameService implements WifiNameService {
  @override
  Future<String?> currentWifiName() async {
    try {
      if (Platform.isAndroid) {
        if (!await _ensureLocationPermission()) return null;
      } else if (Platform.isIOS) {
        if (!await _ensureLocationPermission()) return null;
      } else if (!Platform.isMacOS) {
        return null;
      }

      // Android prefixes the SSID with quotes; normalizeWifiName strips them.
      final name = await NetworkInfo().getWifiName();
      return normalizeWifiName(name);
    } catch (_) {
      // Missing permission, a disabled Wi-Fi radio or a simulator all end up
      // here; the UI falls back to the camera name.
      return null;
    }
  }

  Future<bool> _ensureLocationPermission() async {
    final permission = Platform.isIOS
        ? Permission.locationWhenInUse
        : Permission.location;
    var status = await permission.status;
    if (status.isGranted) return true;
    if (status.isPermanentlyDenied || status.isRestricted) return false;
    status = await permission.request();
    return status.isGranted;
  }
}
