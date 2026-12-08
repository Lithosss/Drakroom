import '../camera/camera_brand.dart';

/// Where a camera's Wi-Fi credentials came from.
enum PairingSource { nfc, manual, connection }

extension PairingSourceX on PairingSource {
  String get label => switch (this) {
    PairingSource.nfc => 'NFC',
    PairingSource.manual => '手动输入',
    PairingSource.connection => '连接记录',
  };

  String get id => name;
}

PairingSource pairingSourceFromId(Object? value) {
  for (final source in PairingSource.values) {
    if (source.name == value) return source;
  }
  return PairingSource.manual;
}

/// Wi-Fi credentials read from an NFC tag or typed by the user.
class CameraCredentials {
  const CameraCredentials({
    required this.ssid,
    this.password = '',
    this.modelName,
    this.ddUrl,
    this.adapterId,
    this.source = PairingSource.manual,
  });

  final String ssid;
  final String password;
  final String? modelName;
  final String? ddUrl;
  final String? adapterId;
  final PairingSource source;

  CameraCredentials copyWith({
    String? ssid,
    String? password,
    String? modelName,
    String? ddUrl,
    String? adapterId,
    PairingSource? source,
  }) {
    return CameraCredentials(
      ssid: ssid ?? this.ssid,
      password: password ?? this.password,
      modelName: modelName ?? this.modelName,
      ddUrl: ddUrl ?? this.ddUrl,
      adapterId: adapterId ?? this.adapterId,
      source: source ?? this.source,
    );
  }
}

/// A camera remembered by the app. The Wi-Fi password is kept out of this
/// object: it lives in the platform secure store and is looked up by [ssid].
class PairedCamera {
  const PairedCamera({
    required this.ssid,
    required this.ddUrl,
    required this.source,
    required this.pairedAt,
    this.modelName,
    this.adapterId,
  });

  final String ssid;
  final String ddUrl;
  final PairingSource source;
  final DateTime pairedAt;
  final String? modelName;
  final String? adapterId;

  String get displayName {
    final name = modelName?.trim();
    if (name != null && name.isNotEmpty) return name;
    // A manually added camera has no model until its DD is read, so the saved
    // SSID is the best stable label for the device list.
    final network = ssid.trim();
    if (network.isNotEmpty) return network;
    return adapterId == CameraBrand.nikon ? 'Nikon 相机' : 'Sony 相机';
  }

  PairedCamera copyWith({
    String? ssid,
    String? ddUrl,
    PairingSource? source,
    DateTime? pairedAt,
    String? modelName,
    String? adapterId,
  }) {
    return PairedCamera(
      ssid: ssid ?? this.ssid,
      ddUrl: ddUrl ?? this.ddUrl,
      source: source ?? this.source,
      pairedAt: pairedAt ?? this.pairedAt,
      modelName: modelName ?? this.modelName,
      adapterId: adapterId ?? this.adapterId,
    );
  }

  Map<String, Object?> toJson() => {
    'ssid': ssid,
    'ddUrl': ddUrl,
    'source': source.id,
    'pairedAt': pairedAt.toIso8601String(),
    if (modelName != null && modelName!.trim().isNotEmpty)
      'modelName': modelName,
    if (adapterId != null && adapterId!.trim().isNotEmpty)
      'adapterId': adapterId,
  };

  static PairedCamera? fromJson(Object? value) {
    if (value is! Map) return null;
    final ssid = value['ssid'];
    final ddUrl = value['ddUrl'];
    if (ssid is! String || ssid.trim().isEmpty) return null;
    final pairedAtRaw = value['pairedAt'];
    final pairedAt = pairedAtRaw is String
        ? DateTime.tryParse(pairedAtRaw)
        : null;
    final modelName = value['modelName'];
    final adapterId = value['adapterId'];
    return PairedCamera(
      ssid: ssid.trim(),
      ddUrl: ddUrl is String && ddUrl.trim().isNotEmpty ? ddUrl.trim() : '',
      source: pairingSourceFromId(value['source']),
      pairedAt: pairedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      modelName: modelName is String && modelName.trim().isNotEmpty
          ? modelName.trim()
          : null,
      adapterId: adapterId is String && adapterId.trim().isNotEmpty
          ? adapterId.trim()
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PairedCamera &&
      other.ssid == ssid &&
      other.ddUrl == ddUrl &&
      other.source == source &&
      other.pairedAt == pairedAt &&
      other.modelName == modelName;

  @override
  int get hashCode => Object.hash(ssid, ddUrl, source, pairedAt, modelName);
}

/// Capabilities reported by the current platform.
class PairingCapabilities {
  const PairingCapabilities({
    this.nfc = false,
    this.wifiJoin = false,
    this.secureStorage = false,
    this.wifiSettings = false,
  });

  static const unsupported = PairingCapabilities();

  final bool nfc;
  final bool wifiJoin;
  final bool secureStorage;

  /// The platform can open its Wi-Fi network list directly (Android). iOS
  /// has no public link to it: the only public Settings URL opens the app's
  /// own page under「App」, so the UI must not offer a Wi-Fi shortcut there.
  final bool wifiSettings;

  PairingCapabilities copyWith({
    bool? nfc,
    bool? wifiJoin,
    bool? secureStorage,
    bool? wifiSettings,
  }) {
    return PairingCapabilities(
      nfc: nfc ?? this.nfc,
      wifiJoin: wifiJoin ?? this.wifiJoin,
      secureStorage: secureStorage ?? this.secureStorage,
      wifiSettings: wifiSettings ?? this.wifiSettings,
    );
  }
}

/// Raw text decoded from an NFC tag. Parsing stays in Dart so the same rules
/// apply to tags read on every platform.
class NfcTagPayload {
  const NfcTagPayload({
    required this.text,
    this.mimeTypes = const [],
    this.pmmHex,
  });

  final String text;
  final List<String> mimeTypes;

  /// Raw bytes of the `application/x-sony-pmm` record, as hex.
  ///
  /// Sony's PMM payload is a binary TLV; keeping the exact bytes lets the Dart
  /// parser recover the SSID/password without relying on printable text runs.
  final String? pmmHex;

  factory NfcTagPayload.fromMap(Map<Object?, Object?> map) {
    final text = map['text'];
    final mimeTypes = map['mimeTypes'];
    final pmmHex = map['pmmHex'];
    return NfcTagPayload(
      text: text is String ? text : '',
      mimeTypes: mimeTypes is List
          ? [
              for (final value in mimeTypes)
                if (value is String) value,
            ]
          : const [],
      pmmHex: pmmHex is String && pmmHex.isNotEmpty ? pmmHex : null,
    );
  }
}

class WifiJoinResult {
  const WifiJoinResult({required this.ok, this.errorCode, this.message});

  static const success = WifiJoinResult(ok: true);

  final bool ok;
  final String? errorCode;
  final String? message;

  factory WifiJoinResult.fromMap(Map<Object?, Object?> map) {
    return WifiJoinResult(
      ok: map['ok'] == true,
      errorCode: map['errorCode'] as String?,
      message: map['message'] as String?,
    );
  }
}

class CameraWifiStatus {
  const CameraWifiStatus({
    this.linkUp = false,
    this.ssid,
    this.wifiEnabled = true,
    this.vpnActive = false,
  });

  static const unknown = CameraWifiStatus();

  final bool linkUp;
  final String? ssid;
  final bool wifiEnabled;
  final bool vpnActive;

  factory CameraWifiStatus.fromMap(Map<Object?, Object?> map) {
    return CameraWifiStatus(
      linkUp: map['linkUp'] == true,
      ssid: map['ssid'] as String?,
      wifiEnabled: map['wifiEnabled'] != false,
      vpnActive: map['vpnActive'] == true,
    );
  }
}

/// A user-facing pairing failure with a stable machine-readable code.
class PairingException implements Exception {
  const PairingException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'PairingException($code): $message';
}

/// Decodes a credential payload embedded in a raw NFC byte string.
///
/// Sony writes a binary `application/x-sony-pmm` record; the printable ASCII
/// segments still contain the SSID and the eight-character password, so the
/// service channel returns the tag bytes as ISO-8859-1 and this helper strips
/// the control bytes before the normal parser sees it.
String printableTagText(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune == 0x0A || rune == 0x0D || rune == 0x09) {
      buffer.writeCharCode(rune);
      continue;
    }
    if (rune >= 0x20 && rune != 0x7F) {
      buffer.writeCharCode(rune);
    } else {
      buffer.writeCharCode(0x20);
    }
  }
  return buffer.toString();
}
