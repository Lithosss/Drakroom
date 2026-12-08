import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../camera/camera_client.dart';
import 'dd.dart';
import 'didl.dart';
import 'models.dart';

class DlnaException implements Exception {
  final String message;
  DlnaException(this.message);

  @override
  String toString() => message;
}

class DlnaClient implements CameraClient {
  final Uri ddUrl;
  final http.Client _http;

  DeviceDescription? _dd;
  DdService? _cd;

  DlnaClient(this.ddUrl, {http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  DeviceDescription get dd {
    final value = _dd;
    if (value == null) throw DlnaException('尚未连接');
    return value;
  }

  DdService get cd {
    final value = _cd;
    if (value == null) throw DlnaException('DD 中没有 ContentDirectory');
    return value;
  }

  @override
  Future<DeviceDescription> connect() async {
    final resp = await _http.get(ddUrl).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw DlnaException('DD HTTP ${resp.statusCode}');
    }
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
    final desc = parseDeviceDescription(text, ddUrl);
    final service = desc.contentDirectory;
    if (service == null || service.controlUrl.isEmpty) {
      throw DlnaException('DD 中没有 ContentDirectory');
    }
    _dd = desc;
    _cd = service;
    return desc;
  }

  /// Lightweight reachability check used by the connection watchdog.
  ///
  /// Re-reading the device description proves the camera is still answering on
  /// its Wi-Fi without touching the album or spending a Browse round trip.
  @override
  Future<void> ping() async {
    final resp = await _http.get(ddUrl).timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) {
      throw DlnaException('DD HTTP ${resp.statusCode}');
    }
  }

  Future<(List<DlnaObject>, int)> browse(
    String objectId, {
    String flag = 'BrowseDirectChildren',
    int start = 0,
    int count = 0,
  }) async {
    final body = _soap(objectId, flag, start, count);
    final resp = await _http
        .post(
          Uri.parse(cd.controlUrl),
          headers: {
            'Content-Type': 'text/xml; charset="utf-8"',
            'SOAPAction': '"${cd.serviceType}#Browse"',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 15));

    if (resp.statusCode != 200) {
      throw DlnaException('Browse HTTP ${resp.statusCode}');
    }

    final doc = XmlDocument.parse(
      utf8.decode(resp.bodyBytes, allowMalformed: true),
    );
    String? result;
    var total = 0;
    for (final el in doc.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'Result') {
        result = el.innerText;
      } else if (el.name.local == 'TotalMatches') {
        total = int.tryParse(el.innerText.trim()) ?? 0;
      }
    }
    if (result == null) {
      throw DlnaException('Browse 响应里没有 Result');
    }
    final objects = parseDidl(result);
    return (objects, total == 0 ? objects.length : total);
  }

  @override
  Future<List<DlnaObject>> browseAll(String objectId, {int limit = 500}) async {
    final out = <DlnaObject>[];
    var start = 0;
    while (out.length < limit) {
      final page = await browse(objectId, start: start);
      final items = page.$1;
      final total = page.$2;
      if (items.isEmpty) break;
      out.addAll(items);
      if (out.length >= total) break;
      start += items.length;
    }
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  String _soap(String objectId, String flag, int start, int count) {
    final id = _escape(objectId);
    return '''<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
<s:Body>
<u:Browse xmlns:u="${cd.serviceType}">
<ObjectID>$id</ObjectID>
<BrowseFlag>$flag</BrowseFlag>
<Filter>*</Filter>
<StartingIndex>$start</StartingIndex>
<RequestedCount>$count</RequestedCount>
<SortCriteria></SortCriteria>
</u:Browse>
</s:Body>
</s:Envelope>''';
  }

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  @override
  void close() => _http.close();
}
