import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../ptp/ptp_registry.dart';

/// Limits how many thumbnail requests hit the camera at once.
///
/// Flutter starts an image request as soon as a tile is built, so a grid fill
/// used to open a dozen sockets against the camera's HTTP service while the
/// album workers were still browsing. The camera serialises those requests, so
/// everything (including the next date folder) got slower. Three at a time
/// matches the download path's measured sweet spot.
class ThumbRequestPool {
  ThumbRequestPool({this.maxConcurrent = 3});

  static final ThumbRequestPool instance = ThumbRequestPool();

  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    await _acquire();
    try {
      return await task();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_active < maxConcurrent) {
      _active++;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      // Hand the slot over directly so a caller that arrives in between cannot
      // push the pool past its limit.
      _waiting.removeFirst().complete();
    } else {
      _active--;
    }
  }
}

/// One in-flight request per photo and profile.
///
/// The poster, the strip and the EXIF reader all ask for the same `JPEG_SM`
/// bytes as the current frame lands; sharing the request means the camera sees
/// one transfer instead of three. The key is `objectId|profile`, exactly like
/// the on-disk cache, because Sony's URL token changes between sessions.
final Map<String, Future<Uint8List>> _inFlight = <String, Future<Uint8List>>{};

final http.Client _client = http.Client();

Future<Uint8List> loadThumbBytes({
  required String cacheKey,
  required String url,
}) {
  final pending = _inFlight[cacheKey];
  if (pending != null) return pending;
  final future = ThumbRequestPool.instance.run(() => _download(url));
  _inFlight[cacheKey] = future;
  return future.whenComplete(() {
    if (identical(_inFlight[cacheKey], future)) {
      _inFlight.remove(cacheKey);
    }
  });
}

Future<Uint8List> _download(String url) async {
  if (url.startsWith('ptp://')) {
    return PtpRegistry.fetchThumbUrl(url);
  }
  final response = await _client
      .get(Uri.parse(url))
      .timeout(const Duration(seconds: 15));
  if (response.statusCode != 200) {
    throw StateError('缩略图 HTTP ${response.statusCode}：$url');
  }
  return response.bodyBytes;
}
