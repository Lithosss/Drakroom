import '../../state/app_settings.dart';

/// Persists user preferences. Implementations must never throw on load/save;
/// a broken store should degrade to defaults rather than break the UI.
abstract class SettingsStore {
  Future<AppSettings?> load();

  Future<void> save(AppSettings settings);
}

/// In-memory store used by tests and unsupported platforms.
class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([this._value]);

  AppSettings? _value;

  AppSettings? get value => _value;

  @override
  Future<AppSettings?> load() async => _value;

  @override
  Future<void> save(AppSettings settings) async {
    _value = settings;
  }
}
