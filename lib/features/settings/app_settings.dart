import 'package:material_ui/material_ui.dart';

/// Переносимые настройки приложения (хранятся в Drift `app_settings`).
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.requirePinOnStart = false,
    this.languageCode = 'ru',
  });

  final ThemeMode themeMode;
  final bool requirePinOnStart;

  /// Код языка интерфейса (`ru` или `en`).
  final String languageCode;

  static const AppSettings defaults = AppSettings();

  AppSettings copyWith({
    ThemeMode? themeMode,
    bool? requirePinOnStart,
    String? languageCode,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      requirePinOnStart: requirePinOnStart ?? this.requirePinOnStart,
      languageCode: languageCode ?? this.languageCode,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.themeMode == themeMode &&
      other.requirePinOnStart == requirePinOnStart &&
      other.languageCode == languageCode;

  @override
  int get hashCode => Object.hash(themeMode, requirePinOnStart, languageCode);
}

/// Ключи настроек в таблице `app_settings`.
abstract final class SettingsKeys {
  static const String themeMode = 'ui.themeMode';
  static const String locale = 'ui.locale';
  static const String requirePinOnStart = 'security.requirePinOnStart';
}
