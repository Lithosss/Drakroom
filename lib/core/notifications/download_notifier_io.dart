import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'download_notifier_base.dart';

/// Keep in sync with `MainActivity.kt`.
const String downloadNotificationChannel = 'iem/download_notification';

DownloadNotifier createDownloadNotifier() {
  if (Platform.isAndroid) return const AndroidDownloadNotifier();
  return const NoopDownloadNotifier();
}

/// Sends throttled progress snapshots to the Android side, which renders them
/// with `Notification.ProgressStyle` on Android 16+ and a standard progress
/// notification on older versions.
class AndroidDownloadNotifier implements DownloadNotifier {
  const AndroidDownloadNotifier();

  static const MethodChannel _channel = MethodChannel(
    downloadNotificationChannel,
  );

  @override
  void showProgress({
    required int completed,
    required int total,
    required int percent,
    required int failed,
  }) {
    unawaited(
      _invoke('showProgress', {
        'completed': completed,
        'total': total,
        'percent': percent,
        'failed': failed,
      }),
    );
  }

  @override
  void complete({
    required int completed,
    required int total,
    required int failed,
  }) {
    unawaited(
      _invoke('complete', {
        'completed': completed,
        'total': total,
        'failed': failed,
      }),
    );
  }

  @override
  void cancel() {
    unawaited(_invoke('cancel'));
  }

  Future<void> _invoke(String method, [Map<String, Object?>? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Older builds or tests without the native handler: notifications are
      // an optional enhancement, so the download itself must keep working.
    } on PlatformException {
      // A denied notification permission or an OEM restriction must not fail
      // the photo sync.
    }
  }
}
