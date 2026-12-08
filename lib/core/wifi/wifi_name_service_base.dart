/// Reads the name (SSID) of the Wi-Fi network the phone is currently on.
abstract class WifiNameService {
  Future<String?> currentWifiName();
}

/// Used on platforms that cannot expose the SSID (web) or in tests.
class NoopWifiNameService implements WifiNameService {
  const NoopWifiNameService();

  @override
  Future<String?> currentWifiName() async => null;
}

/// Cleans up the platform quirks around SSIDs:
/// - Android wraps the name in double quotes;
/// - Android returns `<unknown ssid>` without permission;
/// - iOS 12 may return pseudo names like `Wi-Fi` / `WLAN`.
String? normalizeWifiName(String? raw) {
  if (raw == null) return null;
  var name = raw.trim();
  if (name.length >= 2 && name.startsWith('"') && name.endsWith('"')) {
    name = name.substring(1, name.length - 1).trim();
  }
  if (name.isEmpty) return null;

  final lower = name.toLowerCase();
  const ignored = {'<unknown ssid>', 'unknown', 'wi-fi', 'wlan'};
  if (ignored.contains(lower) || lower.startsWith('0x')) return null;
  return name;
}
