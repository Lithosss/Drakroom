import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../ptp/ptp_ip_client.dart';
import 'ptp_diagnostics_base.dart';

/// Bounded, append-only trace of the Nikon transport.
///
/// The file is capped at 512 KiB and rotated once into `.1`, so a long-running
/// install cannot grow without bound. Lines are batched for 250 ms before a
/// write: the tracer is synchronous and runs on the same isolate as the
/// transfer, so it must never await file I/O at the call site.
class FilePtpDiagnostics implements PtpDiagnostics {
  FilePtpDiagnostics({Directory? directory}) : _fixedDirectory = directory;

  /// Test seam: the app resolves the application support directory lazily.
  final Directory? _fixedDirectory;

  static const int _maxFileBytes = 512 * 1024;
  static const int _maxReadLines = 400;
  static const Duration _flushDelay = Duration(milliseconds: 250);

  final List<String> _pending = <String>[];
  Timer? _flushTimer;
  Future<Directory?>? _opening;
  bool _installed = false;

  @override
  void install() {
    if (_installed) return;
    _installed = true;
    PtpIpSession.tracer = (tag, message) => log(tag, message);
    log('diag', '传输日志已启用');
  }

  @override
  void log(String tag, String message) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${now.millisecond.toString().padLeft(3, '0')}';
    _pending.add('$stamp [$tag] $message');
    // A stalled flush must not grow the queue without bound.
    if (_pending.length > 500) _pending.removeRange(0, _pending.length - 500);
    _flushTimer ??= Timer(_flushDelay, () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  @override
  Future<String> read() async {
    await flush();
    final directory = await _open();
    if (directory == null) return '';
    final current = File('${directory.path}/ptp.log');
    final backup = File('${directory.path}/ptp.log.1');
    final lines = <String>[];
    for (final file in <File>[backup, current]) {
      try {
        if (await file.exists()) {
          lines.addAll(const LineSplitter().convert(await file.readAsString()));
        }
      } catch (_) {
        // A partially written or unreadable file simply contributes nothing.
      }
    }
    final start = lines.length > _maxReadLines
        ? lines.length - _maxReadLines
        : 0;
    return lines.sublist(start).join('\n');
  }

  @override
  Future<void> clear() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pending.clear();
    final directory = await _open();
    if (directory == null) return;
    for (final name in const <String>['ptp.log', 'ptp.log.1']) {
      try {
        final file = File('${directory.path}/$name');
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best effort: a locked file is retried on the next clear.
      }
    }
  }

  /// Writes everything queued so far. Public for tests and for [read].
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pending.isEmpty) return;
    final lines = List<String>.of(_pending);
    _pending.clear();
    final directory = await _open();
    if (directory == null) return;
    final file = File('${directory.path}/ptp.log');
    try {
      await directory.create(recursive: true);
      if (await file.exists() && await file.length() > _maxFileBytes) {
        final backup = File('${directory.path}/ptp.log.1');
        if (await backup.exists()) await backup.delete();
        await file.rename(backup.path);
      }
      await file.writeAsString(
        '${lines.join('\n')}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // Diagnostics must never be able to fail a transfer.
    }
  }

  Future<Directory?> _open() {
    final fixed = _fixedDirectory;
    if (fixed != null) return Future<Directory?>.value(fixed);
    return _opening ??= _resolveDirectory();
  }

  Future<Directory?> _resolveDirectory() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory('${support.path}${Platform.pathSeparator}diagnostics');
    } catch (_) {
      return null;
    }
  }
}

PtpDiagnostics createPtpDiagnostics() => FilePtpDiagnostics();
