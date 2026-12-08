import 'dart:io';

import 'package:flutter/services.dart';

import 'foreground_transfer_base.dart';

/// Keep in sync with `MainActivity.kt`.
const String foregroundTransferChannel = 'iem/transfer';

ForegroundTransfer createForegroundTransfer() {
  if (Platform.isAndroid) return const AndroidForegroundTransfer();
  return const NoopForegroundTransfer();
}

/// Starts and stops the Android foreground transfer service.
///
/// Every call is best-effort: a missing plugin (tests, hot reload of an older
/// build) or a platform refusal (Android 12+ blocks background starts) must
/// never fail the download itself.
class AndroidForegroundTransfer implements ForegroundTransfer {
  const AndroidForegroundTransfer();

  static const MethodChannel _channel = MethodChannel(
    foregroundTransferChannel,
  );

  @override
  Future<void> start() => _invoke('start');

  @override
  Future<void> stop() => _invoke('stop');

  Future<void> _invoke(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // No native implementation: the transfer runs without the service.
    } on PlatformException {
      // A refused foreground start is logged natively; keep downloading.
    }
  }
}
