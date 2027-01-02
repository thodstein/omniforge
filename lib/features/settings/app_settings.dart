import 'package:material_ui/material_ui.dart';

import '../../core/theme/theme_studio.dart';

/// Переносимые настройки приложения (хранятся в Drift `app_settings`).
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.requirePinOnStart = false,
    this.languageCode = 'ru',
    this.amoledDark = false,
    this.accentId = kDefaultAccentId,
  });

  final ThemeMode themeMode;
  final bool requirePinOnStart;

  /// Код языка интерфейса (`ru` или `en`).
  final String languageCode;

  /// Чистый чёрный фон в тёмной теме (AMOLED/OLED).
  final bool amoledDark;

  /// Идентификатор акцента из [kThemeAccents].
  final String accentId;

  static const AppSettings defaults = AppSettings();

  AppSettings copyWith({
    ThemeMode? themeMode,
    bool? requirePinOnStart,
    String? languageCode,
    bool? amoledDark,
    String? accentId,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      requirePinOnStart: requirePinOnStart ?? this.requirePinOnStart,
      languageCode: languageCode ?? this.languageCode,
      amoledDark: amoledDark ?? this.amoledDark,
      accentId: accentId ?? this.accentId,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.themeMode == themeMode &&
      other.requirePinOnStart == requirePinOnStart &&
      other.languageCode == languageCode &&
      other.amoledDark == amoledDark &&
      other.accentId == accentId;

  @override
  int get hashCode => Object.hash(
    themeMode,
    requirePinOnStart,
    languageCode,
    amoledDark,
    accentId,
  );
}

/// Ключи настроек в таблице `app_settings`.
abstract final class SettingsKeys {
  static const String themeMode = 'ui.themeMode';
  static const String locale = 'ui.locale';
  static const String requirePinOnStart = 'security.requirePinOnStart';
  static const String amoledDark = 'ui.amoled';
  static const String accentId = 'ui.accent';
}
