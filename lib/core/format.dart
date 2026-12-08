// Small, platform-neutral formatting helpers shared by the UI.

String formatBytes(int? bytes) {
  if (bytes == null || bytes <= 0) return '—';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  }
  final mb = kb / 1024;
  return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
}

/// Transfer throughput such as `1.2 MB/s`; non-positive samples read `0 B/s`.
String formatSpeed(double? bytesPerSecond) {
  final rate = bytesPerSecond;
  if (rate == null || !rate.isFinite || rate <= 0) return '0 B/s';
  if (rate < 1024) return '${rate.round()} B/s';
  final kb = rate / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB/s';
  }
  final mb = kb / 1024;
  return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB/s';
}

/// `2026-11-2` / `2026/11/02` / `2026.11.2` and `20261102` are accepted.
DateTime? parseDateToken(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;

  final separated = RegExp(
    r'(\d{4})\s*[-/.]\s*(\d{1,2})\s*[-/.]\s*(\d{1,2})',
  ).firstMatch(text);
  if (separated != null) {
    final year = int.tryParse(separated.group(1)!);
    final month = int.tryParse(separated.group(2)!);
    final day = int.tryParse(separated.group(3)!);
    return _checkedDate(year, month, day);
  }

  final compact = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(text);
  if (compact != null) {
    return _checkedDate(
      int.tryParse(compact.group(1)!),
      int.tryParse(compact.group(2)!),
      int.tryParse(compact.group(3)!),
    );
  }

  final iso = DateTime.tryParse(text);
  if (iso != null) return DateTime(iso.year, iso.month, iso.day);
  return null;
}

DateTime? _checkedDate(int? year, int? month, int? day) {
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}

String formatDate(DateTime date) => '${date.year}-${date.month}-${date.day}';
