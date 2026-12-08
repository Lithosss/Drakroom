import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../state/app_settings.dart';
import 'settings_store_base.dart';

SettingsStore createSettingsStore() => FileSettingsStore();

class FileSettingsStore implements SettingsStore {
  Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    return File('${directory.path}/settings.json');
  }

  @override
  Future<AppSettings?> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return AppSettings.fromJson(decoded);
      }
    } catch (_) {
      // Corrupt or inaccessible settings should not block the app.
    }
    return null;
  }

  @override
  Future<void> save(AppSettings settings) async {
    try {
      final file = await _file();
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(settings.toJson()), flush: true);
      await temp.rename(file.path);
    } catch (_) {
      // Persisting preferences is best-effort.
    }
  }
}
