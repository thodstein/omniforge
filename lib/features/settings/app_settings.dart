import 'package:material_ui/material_ui.dart';

/// Переносимые настройки приложения (хранятся в Drift `app_settings`).
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.requirePinOnStart = false,
  });

  final ThemeMode themeMode;
  final bool requirePinOnStart;

  static const AppSettings defaults = AppSettings();

  AppSettings copyWith({ThemeMode? themeMode, bool? requirePinOnStart}) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      requirePinOnStart: requirePinOnStart ?? this.requirePinOnStart,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.themeMode == themeMode &&
      other.requirePinOnStart == requirePinOnStart;

  @override
  int get hashCode => Object.hash(themeMode, requirePinOnStart);
}

/// Ключи настроек в таблице `app_settings`.
abstract final class SettingsKeys {
  static const String themeMode = 'ui.themeMode';
  static const String requirePinOnStart = 'security.requirePinOnStart';
}
