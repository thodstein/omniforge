import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/theme/theme_studio.dart';
import 'app_settings.dart';

/// Контроллер настроек: загрузка из Drift и сохранение изменений.
class SettingsController extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async {
    final database = await ref.watch(databaseProvider.future);
    return _load(database);
  }

  Future<AppSettings> _load(AppDatabase database) async {
    final values = await database.allSettings();
    final theme = ThemeMode.values.firstWhere(
      (mode) => mode.name == values[SettingsKeys.themeMode],
      orElse: () => ThemeMode.system,
    );
    final requirePin = values[SettingsKeys.requirePinOnStart] == 'true';
    final languageCode = values[SettingsKeys.locale] == 'en' ? 'en' : 'ru';
    final amoledDark = values[SettingsKeys.amoledDark] == 'true';
    final accentId = normalizeAccentId(values[SettingsKeys.accentId]);
    return AppSettings(
      themeMode: theme,
      requirePinOnStart: requirePin,
      languageCode: languageCode,
      amoledDark: amoledDark,
      accentId: accentId,
    );
  }

  AppSettings get _current => state.asData?.value ?? AppSettings.defaults;

  Future<AppDatabase> _db() => ref.read(databaseProvider.future);

  Future<void> setThemeMode(ThemeMode mode) async {
    final database = await _db();
    await database.setSetting(SettingsKeys.themeMode, mode.name);
    state = AsyncData(_current.copyWith(themeMode: mode));
  }

  Future<void> setRequirePinOnStart(bool value) async {
    final database = await _db();
    await database.setSetting(
      SettingsKeys.requirePinOnStart,
      value ? 'true' : 'false',
    );
    state = AsyncData(_current.copyWith(requirePinOnStart: value));
  }

  /// Переключает язык интерфейса (`ru`/`en`), сохраняя выбор в БД.
  Future<void> setLanguage(String languageCode) async {
    final normalized = languageCode == 'en' ? 'en' : 'ru';
    final database = await _db();
    await database.setSetting(SettingsKeys.locale, normalized);
    state = AsyncData(_current.copyWith(languageCode: normalized));
  }

  /// Включает/выключает чистый чёрный фон тёмной темы (AMOLED).
  Future<void> setAmoledDark(bool value) async {
    final database = await _db();
    await database.setSetting(
      SettingsKeys.amoledDark,
      value ? 'true' : 'false',
    );
    state = AsyncData(_current.copyWith(amoledDark: value));
  }

  /// Выбирает акцент темы из [kThemeAccents] и сохраняет его в БД.
  Future<void> setAccentId(String accentId) async {
    final normalized = normalizeAccentId(accentId);
    final database = await _db();
    await database.setSetting(SettingsKeys.accentId, normalized);
    state = AsyncData(_current.copyWith(accentId: normalized));
  }
}

/// Настройки приложения; до загрузки используются значения по умолчанию.
final settingsProvider = AsyncNotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);
