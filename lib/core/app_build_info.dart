import 'package:flutter/services.dart';

/// The installed package is authoritative, including Flutter build overrides.
class AppBuildInfo {
  const AppBuildInfo({
    required this.version,
    required this.buildNumber,
    required this.nativeBuildHash,
  });

  static const _channel = MethodChannel('relay/app_info');
  static const injectedBuildHash = String.fromEnvironment('RELAY_BUILD_HASH');

  final String version;
  final String buildNumber;
  final String nativeBuildHash;

  static String hashFor(AppBuildInfo? info) => injectedBuildHash.isNotEmpty
      ? injectedBuildHash
      : info?.nativeBuildHash ?? '';

  String get versionLabel =>
      buildNumber.isEmpty ? version : '$version ($buildNumber)';

  static Future<AppBuildInfo?> read() async {
    try {
      final values = await _channel.invokeMapMethod<String, String>('read');
      final version = values?['version']?.trim() ?? '';
      if (version.isEmpty) return null;
      return AppBuildInfo(
        version: version,
        buildNumber: values?['buildNumber']?.trim() ?? '',
        nativeBuildHash: values?['buildHash']?.trim() ?? '',
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
