import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../dlna/models.dart';
import 'photo_downloader_base.dart';

/// Keep in sync with `BackgroundDownloadManager.swift`.
const String backgroundDownloadChannelName = 'iem/background_download';

/// iOS downloader backed by `URLSessionConfiguration.background`.
///
/// Dart hands the whole queue to native code up front ([primeQueue]). Native
/// then owns the batch: it starts the next photo when one finishes, retries a
/// dropped camera connection, saves to the photo library, and drives the Live
/// Activity. That way a suspended Flutter isolate cannot stall an import; Dart
/// still awaits each task so the download page keeps its per-row state.
class IosBackgroundPhotoDownloader
    implements PhotoDownloader, QueuePrimingDownloader {
  IosBackgroundPhotoDownloader({
    MethodChannel? channel,
    PhotoDownloader? fallback,
  }) : _channel = channel ?? const MethodChannel(backgroundDownloadChannelName),
       _fallback = fallback;

  final MethodChannel _channel;

  /// Used when the native handler is absent (for example a hot-reloaded binary
  /// from before background downloads existed).
  final PhotoDownloader? _fallback;

  final Map<String, _PendingIosDownload> _pending = {};
  /// Queue id → native task id for photos that were primed but not awaited yet.
  final Map<String, String> _plannedIds = {};
  List<String>? _lastPrimed;
  int _lastBatchTotal = -1;
  int _lastConcurrency = -1;
  int _sequence = 0;
  bool _handlerInstalled = false;

  @override
  void primeQueue(
    List<PrimedDownload> remaining, {
    required int concurrency,
    required int batchTotal,
  }) {
    _ensureHandler();
    final ids = <String>[];
    final items = <Map<String, Object?>>[];
    for (final entry in remaining) {
      final queueId = entry.ticket.queueId;
      final nativeId = _plannedIds.putIfAbsent(queueId, _nextTaskId);
      ids.add(nativeId);
      items.add({
        'taskId': nativeId,
        'url': entry.res.url,
        'fileName': sanitizePhotoFileName(entry.fileName),
        'profile': entry.profile,
      });
    }
    // Anything Dart no longer lists was paused, canceled or removed.
    final queued = remaining.map((entry) => entry.ticket.queueId).toSet();
    _plannedIds.removeWhere((queueId, _) => !queued.contains(queueId));

    final unchanged =
        _lastPrimed != null &&
        listEquals(_lastPrimed, ids) &&
        _lastBatchTotal == batchTotal &&
        _lastConcurrency == concurrency;
    if (unchanged) return;
    _lastPrimed = List<String>.of(ids);
    _lastBatchTotal = batchTotal;
    _lastConcurrency = concurrency;

    unawaited(
      _invoke('prime', {
        'items': items,
        'total': batchTotal,
        'concurrency': concurrency,
      }),
    );
  }

  @override
  Future<DownloadResult> download(
    DlnaRes res, {
    required String fileName,
    required String profile,
    DownloadTicket? ticket,
    void Function(int received, int? total)? onProgress,
    DownloadCancellation? cancellation,
  }) async {
    if (cancellation?.isCanceled ?? false) {
      throw const DownloadCanceledException();
    }
    final uri = Uri.tryParse(res.url);
    if (uri == null || !uri.hasScheme) {
      throw const FormatException('照片地址无效');
    }

    _ensureHandler();
    final safeName = sanitizePhotoFileName(fileName);
    // Reuse the id the queue was primed with, so native can already be running
    // (or have finished) this transfer when Flutter reaches it.
    final queueId = ticket?.queueId;
    final taskId = (queueId == null ? null : _plannedIds.remove(queueId)) ??
        _nextTaskId();
    final completer = Completer<DownloadResult>();
    _pending[taskId] = _PendingIosDownload(
      fileName: safeName,
      profile: profile,
      completer: completer,
      onProgress: onProgress,
    );

    final cancel = cancellation;
    if (cancel != null) {
      unawaited(
        cancel.whenCanceled.then((_) {
          final pending = _pending.remove(taskId);
          if (pending == null || pending.completer.isCompleted) return;
          pending.completer.completeError(const DownloadCanceledException());
          unawaited(_invokeCancel(taskId));
        }),
      );
    }

    try {
      await _channel.invokeMethod<void>('enqueue', <String, Object?>{
        'taskId': taskId,
        'url': uri.toString(),
        'fileName': safeName,
        'profile': profile,
      });
    } on MissingPluginException {
      _pending.remove(taskId);
      return _runFallback(
        res,
        fileName: fileName,
        profile: profile,
        onProgress: onProgress,
      );
    } on PlatformException catch (error) {
      _pending.remove(taskId);
      if (error.code == 'unsupported') {
        return _runFallback(
          res,
          fileName: fileName,
          profile: profile,
          onProgress: onProgress,
        );
      }
      throw PhotoDownloadException(_messageFor(error));
    }

    if (!_pending.containsKey(taskId)) {
      // The caller paused/canceled while `enqueue` was in flight; make sure
      // the native task does not start silently.
      unawaited(_invokeCancel(taskId));
    }
    return completer.future;
  }

  Future<void> _invokeCancel(String taskId) async {
    try {
      await _channel.invokeMethod<void>('cancel', <String, Object?>{
        'taskId': taskId,
      });
    } on MissingPluginException {
      // The native handler disappeared (hot reload/old binary); the transfer
      // future has already been completed as canceled.
    } on PlatformException {
      // Cancellation is best-effort; the UI already reflects the pause.
    }
  }

  Future<DownloadResult> _runFallback(
    DlnaRes res, {
    required String fileName,
    required String profile,
    void Function(int received, int? total)? onProgress,
  }) {
    final fallback = _fallback;
    if (fallback == null) {
      throw const PhotoDownloadException('当前系统版本不支持后台下载，请更新 App 后重试。');
    }
    return fallback.download(
      res,
      fileName: fileName,
      profile: profile,
      onProgress: onProgress,
    );
  }

  void _ensureHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<Object?> _handleNativeCall(MethodCall call) async {
    final arguments = call.arguments;
    if (arguments is! Map) return null;
    final taskId = arguments['taskId'];
    if (taskId is! String) return null;
    final pending = _pending[taskId];
    if (pending == null) return null;

    switch (call.method) {
      case 'onProgress':
        final received = arguments['received'];
        final total = arguments['total'];
        if (received is int) {
          pending.onProgress?.call(
            received,
            total is int && total > 0 ? total : null,
          );
        }
      case 'onResult':
        _pending.remove(taskId);
        if (arguments['ok'] != true) {
          if (arguments['canceled'] == true) {
            pending.completer.completeError(const DownloadCanceledException());
            return null;
          }
          final message = arguments['message'];
          pending.completer.completeError(
            PhotoDownloadException(
              message is String && message.isNotEmpty ? message : '下载失败，请重试。',
            ),
          );
          return null;
        }
        pending.completer.complete(
          DownloadResult(
            path: arguments['path'] is String
                ? arguments['path'] as String
                : '',
            displayPath: arguments['displayPath'] is String
                ? arguments['displayPath'] as String
                : '照片/${pending.fileName}',
            bytes: (arguments['bytes'] as num?)?.toInt() ?? 0,
            fileName: arguments['fileName'] is String
                ? arguments['fileName'] as String
                : pending.fileName,
            profile: arguments['profile'] is String
                ? arguments['profile'] as String
                : pending.profile,
          ),
        );
    }
    return null;
  }

  String _nextTaskId() =>
      'ios-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';

  Future<void> _invoke(String method, Map<String, Object?> arguments) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // No native handler: the queue falls back to `download()` per task.
    } on PlatformException {
      // Priming is an optimisation; the awaited `download()` still runs.
    }
  }

  String _messageFor(PlatformException error) => switch (error.code) {
    'permission_denied' => '没有相册写入权限，请在系统设置中允许「Darkroom」访问照片。',
    'invalid_url' => '照片地址无效，无法下载。',
    'bad_args' => '后台下载参数无效，请重试。',
    _ when error.message != null && error.message!.isNotEmpty => error.message!,
    _ => '下载失败，请重试。',
  };

  @override
  Future<void> dispose() async {}
}

class _PendingIosDownload {
  const _PendingIosDownload({
    required this.fileName,
    required this.profile,
    required this.completer,
    required this.onProgress,
  });

  final String fileName;
  final String profile;
  final Completer<DownloadResult> completer;
  final void Function(int received, int? total)? onProgress;
}
