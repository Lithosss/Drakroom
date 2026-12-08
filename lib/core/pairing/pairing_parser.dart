import 'dart:convert';

import 'pairing_models.dart';

/// Turns OCR text, NFC payloads and manual input into camera credentials.
///
/// The parser never guesses `0/O` or `1/I`: both characters are valid in a
/// Wi-Fi password, and a wrong "correction" makes the join fail. The confirm
/// sheet therefore shows the parsed values and lets the user fix them.
abstract final class PairingParser {
  static final _directSsid = RegExp(
    r'DIRECT-[A-Za-z0-9]{4,8}:[A-Za-z0-9._-]{2,32}',
    caseSensitive: false,
  );
  static final _passwordLabel = RegExp(
    r'(password|passwd|passphrase|pass|psk|密码|パスワード|비밀번호)\s*[:=：]?\s*(.*)$',
    caseSensitive: false,
  );
  static final _keyValue = RegExp(
    r'(?:^|[\s,;])(?:password|passwd|passphrase|pass|psk)\s*[:=]\s*([^\s,;]{4,64})',
    caseSensitive: false,
  );
  static final _ssidKeyValue = RegExp(
    r'(?:^|[\s,;])(?:ssid|wifi|wi-fi|network)\s*[:=]\s*([^\s,;]{3,64})',
    caseSensitive: false,
  );
  static final _eightCharToken = RegExp(
    r'(?:^|[^A-Za-z0-9])([A-Za-z0-9]{8})(?:$|[^A-Za-z0-9])',
  );

  static const _ignoredPasswordTokens = {
    'PASSWORD',
    'PASSWD',
    'PASSPHRASE',
    'DIRECT',
    'CAMERA',
    'SONY',
    'WIFI',
    'WIRELESS',
    'NETWORK',
    'VERSION',
    'SERVICE',
    'ACCESS',
  };

  /// Normalizes a manually entered or parsed SSID.
  ///
  /// Camera screens show the SSID in quotes and occasionally as two lines, so
  /// quotes, full-width punctuation and surrounding whitespace are removed.
  static String normalizeSsid(String raw) {
    var value = _halfWidth(raw).trim();
    value = value.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), ' ').trim();
    value = value.replaceAll(RegExp(r'''^["“”'`]+|["“”'`]+$'''), '').trim();

    final labelled = RegExp(
      r'^(?:ssid|wi-?fi|network)\s*[:=：]\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(value);
    if (labelled != null) value = labelled.group(1)!.trim();

    // A value copied from the screen can pick up the label on a previous line.
    final lines = value
        .split(RegExp(r'[\r\n]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    for (final line in lines) {
      if (line.toLowerCase().startsWith('direct-')) return _trimSsid(line);
    }
    value = lines.isEmpty ? value : lines.join(' ');
    return _trimSsid(value);
  }

  static String _trimSsid(String value) {
    var result = value.trim();
    result = result.replaceAll(RegExp(r'[\s]+$'), '');
    result = result.replaceAll(RegExp(r'^[\s]+'), '');
    final direct = _directSsid.firstMatch(result);
    if (direct != null) {
      final match = direct.group(0)!;
      return match.replaceFirst(
        RegExp(r'^direct', caseSensitive: false),
        'DIRECT',
      );
    }
    return result;
  }

  static String normalizePassword(String raw) {
    var value = _halfWidth(raw).trim();
    value = value.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), '').trim();
    return value.replaceAll(RegExp(r'''^["“”'`]+|["“”'`]+$'''), '').trim();
  }

  static String? validateSsid(String raw) {
    final value = normalizeSsid(raw);
    if (value.isEmpty) return '请输入相机 Wi-Fi 名称';
    if (value.length > 32) return 'Wi-Fi 名称不能超过 32 个字符';
    return null;
  }

  /// A hint, not an error: some cameras use a password that is not eight
  /// characters, and a user may already have joined the camera Wi-Fi by hand.
  static String? passwordHint(String raw) {
    final password = normalizePassword(raw);
    if (password.isEmpty) return null;
    if (password.length < 8) {
      return '相机密码通常是 8 位，请核对相机屏幕上的密码。';
    }
    return null;
  }

  /// Parses one raw NFC tag payload.
  ///
  /// [pmmHex] carries the exact bytes of an `application/x-sony-pmm` record
  /// when the platform bridge can provide them. Those bytes are parsed as
  /// Sony's binary TLV first; [raw] remains the fallback for text/URI/JSON
  /// tags and for older bridges that only send decoded text.
  static CameraCredentials? parseTagPayload(
    String raw, {
    String? pmmHex,
    String? modelName,
    String? ddUrl,
  }) {
    final pmm = _credentialsFromSonyPmm(pmmHex);
    if (pmm != null) {
      return pmm.copyWith(
        modelName: modelName ?? pmm.modelName,
        ddUrl: ddUrl ?? pmm.ddUrl,
      );
    }

    final text = printableTagText(raw);
    final json = _tryJson(text);

    final ssid =
        _stringValue(json, const [
          'ssid',
          'wifissid',
          'wifi_ssid',
          'network',
          'networkname',
        ]) ??
        _extractSsid(text);
    if (ssid == null || ssid.trim().isEmpty) return null;

    final password =
        _stringValue(json, const [
          'password',
          'passphrase',
          'pass',
          'psk',
          'key',
        ]) ??
        _extractPassword(text) ??
        '';

    final model =
        modelName ??
        _stringValue(json, const [
          'model',
          'modelname',
          'camera',
          'device',
          'friendlyname',
        ]) ??
        _modelFromSsid(ssid);
    final address =
        ddUrl ??
        _stringValue(json, const [
          'ddurl',
          'dd_url',
          'descriptionurl',
          'description_url',
          'url',
        ]);

    return CameraCredentials(
      ssid: normalizeSsid(ssid),
      password: normalizePassword(password),
      modelName: model?.trim(),
      ddUrl: address?.trim(),
      source: PairingSource.nfc,
    );
  }

  /// Parses the binary TLV carried by Sony's `application/x-sony-pmm` record.
  ///
  /// Field IDs and the two-digit length encoding were recovered from
  /// Imaging Edge Mobile's `NdefDescription`. The parser scans for the field
  /// IDs instead of assuming the TLV starts at byte zero, so tags with a
  /// leading header still work.
  static CameraCredentials? _credentialsFromSonyPmm(String? hex) {
    if (hex == null || hex.isEmpty) return null;
    final bytes = _decodeHex(hex);
    if (bytes == null) return null;

    final ssid = _readPmmString(bytes, 0x1000, requireDirect: true);
    if (ssid == null) return null;
    final normalizedSsid = normalizeSsid(ssid);
    if (normalizedSsid.isEmpty) return null;

    final password = _readPmmString(bytes, 0x1001) ?? '';
    return CameraCredentials(
      ssid: normalizedSsid,
      password: normalizePassword(password),
      modelName: _modelFromSsid(normalizedSsid),
      ddUrl: _readPmmDdUrl(bytes),
      source: PairingSource.nfc,
    );
  }

  static List<int>? _decodeHex(String value) {
    final clean = value.replaceAll(RegExp(r'\s+'), '');
    if (clean.isEmpty || clean.length.isOdd) return null;
    final bytes = <int>[];
    for (var i = 0; i < clean.length; i += 2) {
      final byte = int.tryParse(clean.substring(i, i + 2), radix: 16);
      if (byte == null) return null;
      bytes.add(byte);
    }
    return bytes;
  }

  /// Sony encodes each length as two decimal digits (tens, units), not as a
  /// little-endian 16-bit integer. The scan keeps older tags with a leading
  /// header usable while still validating the length before reading.
  static String? _readPmmString(
    List<int> bytes,
    int id, {
    bool requireDirect = false,
  }) {
    final high = (id >> 8) & 0xFF;
    final low = id & 0xFF;
    for (var i = 0; i + 4 <= bytes.length; i++) {
      if (bytes[i] != high || bytes[i + 1] != low) continue;
      final length = (bytes[i + 2] & 0xFF) * 10 + (bytes[i + 3] & 0xFF);
      if (length <= 0 || i + 4 + length > bytes.length) continue;
      final value = _decodePmmString(bytes.sublist(i + 4, i + 4 + length));
      if (value == null) continue;
      if (requireDirect && !value.toUpperCase().startsWith('DIRECT-')) {
        continue;
      }
      return value;
    }
    return null;
  }

  static String? _readPmmDdUrl(List<int> bytes) {
    const id = 0x1003;
    final high = (id >> 8) & 0xFF;
    final low = id & 0xFF;
    for (var i = 0; i + 4 <= bytes.length; i++) {
      if (bytes[i] != high || bytes[i + 1] != low) continue;
      final length = (bytes[i + 2] & 0xFF) * 10 + (bytes[i + 3] & 0xFF);
      if (length < 8 || i + 4 + length > bytes.length) continue;
      final url = _decodePmmDdUrl(bytes.sublist(i + 4, i + 4 + length));
      if (url != null) return url;
    }
    return null;
  }

  static String? _decodePmmString(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      if (byte == 0) continue;
      if (byte < 0x20 || byte > 0x7E) return null;
      buffer.writeCharCode(byte);
    }
    final value = buffer.toString();
    return value.isEmpty ? null : value;
  }

  static String? _decodePmmDdUrl(List<int> bytes) {
    if (bytes.length < 8) return null;
    final scheme = switch (bytes[0]) {
      1 => 'http',
      2 => 'https',
      _ => null,
    };
    if (scheme == null) return null;
    final ip = '${bytes[1]}.${bytes[2]}.${bytes[3]}.${bytes[4]}';
    final port = (bytes[5] << 8) | bytes[6];
    final hostLength = bytes[7];
    if (hostLength == 0 || 8 + hostLength > bytes.length) return null;
    final host = _decodePmmString(bytes.sublist(8, 8 + hostLength));
    if (host == null) return null;
    return '$scheme://$ip:$port/$host.xml';
  }

  /// Parses a QR code or hand-written `ssid=...&password=...` payload. This
  /// shares the NFC rules so every input path behaves the same.
  static CameraCredentials? parseCredentialText(
    String raw, {
    String? modelName,
    String? ddUrl,
    PairingSource source = PairingSource.manual,
  }) {
    final parsed = parseTagPayload(raw, modelName: modelName, ddUrl: ddUrl);
    return parsed?.copyWith(source: source);
  }

  static String? _extractSsid(String text) {
    final normalized = _halfWidth(text);
    // Keep line breaks: the SSID character class would otherwise swallow the
    // following label/password when a binary payload is flattened.
    final direct = _directSsid.firstMatch(normalized);
    if (direct != null) {
      return direct
          .group(0)!
          .replaceFirst(RegExp(r'^direct', caseSensitive: false), 'DIRECT');
    }

    final labelled = _ssidKeyValue.firstMatch(normalized);
    if (labelled != null) {
      final value = normalizeSsid(labelled.group(1)!);
      if (value.isNotEmpty) return value;
    }

    for (final line in normalized.split(RegExp(r'[\r\n]+'))) {
      final value = normalizeSsid(line);
      if (value.toLowerCase().startsWith('direct-')) return value;
    }

    // Last resort for OCR output that split the SSID over two lines.
    final compact = normalized.replaceAll(RegExp(r'\s+'), '');
    final compactDirect = _directSsid.firstMatch(compact);
    if (compactDirect != null) {
      return compactDirect
          .group(0)!
          .replaceFirst(RegExp(r'^direct', caseSensitive: false), 'DIRECT');
    }
    return null;
  }

  static String? _extractPassword(String text) {
    final flattened = _halfWidth(text).replaceAll(RegExp(r'[ \t]+'), ' ');
    final lines = flattened.split(RegExp(r'[\r\n]+'));

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index].trim();
      if (line.isEmpty) continue;
      final match = _passwordLabel.firstMatch(line);
      if (match == null) continue;
      var value = match.group(2)?.trim() ?? '';
      if (value.isEmpty) {
        for (var next = index + 1; next < lines.length; next++) {
          final candidate = lines[next].trim();
          if (candidate.isNotEmpty) {
            value = candidate;
            break;
          }
        }
      }
      final password = normalizePassword(value);
      if (password.isNotEmpty) return password;
    }

    final keyValue = _keyValue.firstMatch(flattened);
    if (keyValue != null) {
      final password = normalizePassword(keyValue.group(1)!);
      if (password.isNotEmpty) return password;
    }

    // No label: accept a single eight-character alphanumeric token that is not
    // part of the SSID and not a common English word from the tag.
    final ssidMatch = _directSsid.firstMatch(flattened);
    final compactSsid = ssidMatch?.group(0);
    final ssidEnd = ssidMatch?.end ?? 0;
    final afterSsid = <String>[];
    final beforeSsid = <String>[];
    for (final match in _eightCharToken.allMatches(flattened)) {
      final token = match.group(1)!;
      final upper = token.toUpperCase();
      if (_ignoredPasswordTokens.contains(upper)) continue;
      if (compactSsid != null && compactSsid.toUpperCase().contains(upper)) {
        continue;
      }
      // Sony passwords are eight characters, but they may be all digits or
      // all letters. The exact eight-character boundary plus the SSID/ignored
      // word filters are the signal here; requiring both a letter and a digit
      // rejected valid numeric passwords such as 12345678.
      final target = match.start > ssidEnd ? afterSsid : beforeSsid;
      if (!target.contains(token)) target.add(token);
    }
    if (afterSsid.isNotEmpty) return afterSsid.first;
    return beforeSsid.isEmpty ? null : beforeSsid.first;
  }

  static String? _modelFromSsid(String ssid) {
    final normalized = normalizeSsid(ssid);
    final colon = normalized.indexOf(':');
    if (colon < 0 || colon == normalized.length - 1) return null;
    final model = normalized.substring(colon + 1).trim();
    return model.isEmpty ? null : model;
  }

  static Map<String, Object?>? _tryJson(String text) {
    final trimmed = text.trim();
    final start = trimmed.indexOf('{');
    final end = trimmed.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(trimmed.substring(start, end + 1));
      if (decoded is! Map) return null;
      return {
        for (final entry in decoded.entries)
          if (entry.key is String)
            (entry.key as String).toLowerCase().replaceAll(
              RegExp(r'[\s_-]+'),
              '',
            ): entry.value,
      };
    } catch (_) {
      return null;
    }
  }

  static String? _stringValue(Map<String, Object?>? map, List<String> keys) {
    if (map == null) return null;
    for (final key in keys) {
      final normalizedKey = key.toLowerCase().replaceAll(
        RegExp(r'[\s_-]+'),
        '',
      );
      final value = map[normalizedKey];
      if (value is String && value.trim().isNotEmpty) return value;
      if (value is num) return '$value';
    }
    return null;
  }

  /// Converts full-width ASCII and the ideographic space to their half-width
  /// equivalents, which is what OCR and Japanese keyboards often produce.
  static String _halfWidth(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      if (rune == 0x3000) {
        buffer.write(' ');
      } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
        buffer.writeCharCode(rune - 0xFEE0);
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }
}
