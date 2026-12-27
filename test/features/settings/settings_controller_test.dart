import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/settings/app_settings.dart';
import 'package:omniforge/features/settings/settings_controller.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase.memory();
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWith((ref) async => db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  test('настройки по умолчанию: системная тема и русский язык', () async {
    final settings = await container.read(settingsProvider.future);
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.requirePinOnStart, isFalse);
    expect(settings.languageCode, 'ru');
  });

  test('setLanguage сохраняет ui.locale и обновляет состояние', () async {
    await container.read(settingsProvider.future);
    await container.read(settingsProvider.notifier).setLanguage('en');
    expect(await db.getSetting(SettingsKeys.locale), 'en');
    expect((await container.read(settingsProvider.future)).languageCode, 'en');
    // Неизвестный код нормализуется к русскому.
    await container.read(settingsProvider.notifier).setLanguage('de');
    expect(await db.getSetting(SettingsKeys.locale), 'ru');
    expect((await container.read(settingsProvider.future)).languageCode, 'ru');
  });

  test('setThemeMode и setRequirePinOnStart обновляют настройки', () async {
    await container.read(settingsProvider.future);
    final notifier = container.read(settingsProvider.notifier);
    await notifier.setThemeMode(ThemeMode.dark);
    await notifier.setRequirePinOnStart(true);
    final settings = await container.read(settingsProvider.future);
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.requirePinOnStart, isTrue);
    expect(await db.getSetting(SettingsKeys.themeMode), 'dark');
    expect(await db.getSetting(SettingsKeys.requirePinOnStart), 'true');
  });
}
