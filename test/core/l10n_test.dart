import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/l10n/strings_en.dart';
import 'package:omniforge/core/l10n/strings_ru.dart';

void main() {
  group('AppLocalizations', () {
    test(
      'словари ru и en содержат одинаковый набор ключей и непустые значения',
      () {
        expect(kStringsRu.keys.toSet(), kStringsEn.keys.toSet());
        for (final entry in kStringsRu.entries) {
          expect(entry.value.trim(), isNotEmpty, reason: 'ru:${entry.key}');
        }
        for (final entry in kStringsEn.entries) {
          expect(entry.value.trim(), isNotEmpty, reason: 'en:${entry.key}');
        }
      },
    );

    test('выбор языка, фолбэк на русский и подстановка параметров', () {
      const ru = AppLocalizations(Locale('ru'));
      const en = AppLocalizations(Locale('en'));
      const other = AppLocalizations(Locale('de'));
      expect(ru.tr('nav.home'), 'Главная');
      expect(en.tr('nav.home'), 'Home');
      expect(other.tr('nav.home'), 'Главная');
      expect(
        ru.tr('updates.current', params: <String, String>{'version': '1.2.3'}),
        contains('1.2.3'),
      );
      expect(
        en.tr('updates.current', params: <String, String>{'version': '1.2.3'}),
        contains('1.2.3'),
      );
      expect(ru.tr('nonexistent.key'), 'nonexistent.key');
      expect(
        ru.tr(
          'updates.available',
          params: <String, String>{'version': '0.2.0'},
        ),
        'Доступна версия 0.2.0',
      );
    });

    test('delegate поддерживает ru/en и загружает перевод синхронно', () async {
      expect(AppLocalizations.supportedLocales, const <Locale>[
        Locale('ru'),
        Locale('en'),
      ]);
      expect(AppLocalizations.delegate.isSupported(const Locale('ru')), isTrue);
      expect(AppLocalizations.delegate.isSupported(const Locale('en')), isTrue);
      expect(
        AppLocalizations.delegate.isSupported(const Locale('fr')),
        isFalse,
      );
      final loaded = await AppLocalizations.delegate.load(const Locale('en'));
      expect(loaded.tr('nav.settings'), 'Settings');
    });
  });
}
