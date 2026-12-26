import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'strings_en.dart';
import 'strings_ru.dart';

/// Локализация OmniForge: русский (по умолчанию) и английский.
///
/// Архитектурная поддержка i18n: строки хранятся в словарях
/// [kStringsRu] / [kStringsEn], доступ — через `context.tr('key')` или
/// `AppLocalizations.of(context).tr('key')`. Недостающие ключи переводятся
/// фолбэком на русский, затем на сам ключ.
class AppLocalizations {
  const AppLocalizations(this.locale);

  final Locale locale;

  static const Locale russian = Locale('ru');
  static const Locale english = Locale('en');

  static const List<Locale> supportedLocales = <Locale>[russian, english];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static AppLocalizations of(BuildContext context) {
    final value = Localizations.of<AppLocalizations>(context, AppLocalizations);
    return value ?? const AppLocalizations(russian);
  }

  Map<String, String> get _primary =>
      locale.languageCode == 'en' ? kStringsEn : kStringsRu;

  String tr(String key, {Map<String, String>? params}) {
    var value = _primary[key] ?? kStringsRu[key] ?? key;
    if (params != null) {
      for (final entry in params.entries) {
        value = value.replaceAll('{${entry.key}}', entry.value);
      }
    }
    return value;
  }
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'ru' || locale.languageCode == 'en';

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(AppLocalizations(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

/// Удобное расширение для виджетов: `context.tr('nav.home')`.
extension AppLocalizationsContext on BuildContext {
  String tr(String key, {Map<String, String>? params}) =>
      AppLocalizations.of(this).tr(key, params: params);
}
