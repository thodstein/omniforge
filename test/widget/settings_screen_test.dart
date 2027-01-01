import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/content/donor_content.dart';
import 'package:omniforge/core/deps/dependency_catalog.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/core/widgets/omni_components.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/features/settings/about_section.dart';
import 'package:omniforge/features/settings/engines_section.dart';
import 'package:omniforge/features/settings/settings_screen.dart';
import 'package:path/path.dart' as p;

const List<String> _sectionIds = <String>[
  'appearance',
  'updates',
  'engines',
  'watch',
  'integration',
  'api',
  'webhooks',
  'profile',
  'security',
  'data',
  'about',
];

List<EngineHealth> _healths() {
  final ids = <String>{
    for (final package in kDependencyPackages) ...package.engineIds,
  };
  return <EngineHealth>[
    for (final id in ids)
      EngineHealth(engineId: id, available: true, version: '1.0'),
  ];
}

class _SettingsHarness {
  _SettingsHarness(this.sandbox, this.db);

  final Directory sandbox;
  final AppDatabase db;

  static _SettingsHarness create() {
    final sandbox = Directory.systemTemp.createTempSync(
      'omniforge_settings_ui_',
    );
    return _SettingsHarness(sandbox, AppDatabase.memory());
  }

  Widget app() {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        appPathsProvider.overrideWithValue(
          AppPaths.create(
            dataDir: Directory(p.join(sandbox.path, 'data')),
            systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
          ),
        ),
        currentVersionProvider.overrideWithValue(
          const AppVersion(0, 1, 0, build: 7),
        ),
        httpClientProvider.overrideWithValue(
          MockClient((request) async => http.Response('offline', 503)),
        ),
        engineHealthProvider.overrideWith((ref) async => _healths()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: <LocalizationsDelegate<dynamic>>[
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        home: const Scaffold(body: SettingsScreen()),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
      for (final state in tester.stateList<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      )) {
        if (state.mounted) state.removeCurrentSnackBar();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _navItem(String id) => find.byKey(ValueKey<String>('settings-nav-$id'));

HoverSurface _navSurface(WidgetTester tester, String id) {
  return tester.widget<HoverSurface>(
    find.descendant(of: _navItem(id), matching: find.byType(HoverSurface)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Настройки (широкий экран): мастер-деталь, ленивая сборка, поиск и «О программе»',
    (tester) async {
      _setSurface(tester, const Size(1400, 1100));
      final h = _SettingsHarness.create();
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();

      // Все разделы есть в навигации; по умолчанию открыты «Обновления».
      for (final id in _sectionIds) {
        expect(_navItem(id), findsOneWidget, reason: id);
      }
      expect(
        find.byKey(const ValueKey<String>('settings-section-updates')),
        findsOneWidget,
      );
      expect(find.text('Текущая версия: 0.1.0 (сборка 7)'), findsOneWidget);
      expect(find.byType(EnginesSection), findsNothing);
      expect(find.byType(AboutSection), findsNothing);
      expect(find.textContaining('ConvertX'), findsNothing);
      expect(_navSurface(tester, 'updates').selected, isTrue);
      expect(_navSurface(tester, 'engines').selected, isFalse);

      // Семантика выбранного раздела.
      final updatesSemantics = tester.widget<OmniSemantics>(
        find
            .descendant(
              of: _navItem('updates'),
              matching: find.byType(OmniSemantics),
            )
            .first,
      );
      expect(updatesSemantics.selected, isTrue);
      expect(updatesSemantics.button, isTrue);

      // Переход по ключу навигации: собирается только выбранный раздел.
      await tester.tap(_navItem('engines'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('settings-section-engines')),
        findsOneWidget,
      );
      expect(find.byType(EnginesSection), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('settings-section-updates')),
        findsNothing,
      );
      expect(_navSurface(tester, 'engines').selected, isTrue);
      expect(_navSurface(tester, 'updates').selected, isFalse);
      final enginesSemantics = tester.widget<OmniSemantics>(
        find
            .descendant(
              of: _navItem('engines'),
              matching: find.byType(OmniSemantics),
            )
            .first,
      );
      expect(enginesSemantics.selected, isTrue);

      // Поиск разделов: фильтрует список навигации по названию и ключевым словам.
      await tester.enterText(
        find.byKey(const ValueKey<String>('settings-search-field')),
        'обновл',
      );
      await tester.pump();
      expect(_navItem('updates'), findsOneWidget);
      expect(_navItem('engines'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey<String>('settings-search-field')),
        'компонент',
      );
      await tester.pump();
      expect(_navItem('engines'), findsOneWidget);
      expect(_navItem('updates'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey<String>('settings-search-field')),
        'zzz',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('settings-search-empty')),
        findsOneWidget,
      );
      expect(_navItem('engines'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-search-clear')),
      );
      await tester.pump();
      for (final id in _sectionIds) {
        expect(_navItem(id), findsOneWidget, reason: id);
      }

      // Оформление: селектор языка доступен по ключу settings-language.
      await tester.tap(_navItem('appearance'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('settings-language')),
        findsOneWidget,
      );

      // «О программе»: версия/сборка, офлайн-заметка, доноры и docs/09_DONORS.md.
      await tester.tap(_navItem('about'));
      await tester.pumpAndSettle();
      expect(find.byType(AboutSection), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('settings-section-about')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('settings-section-about')),
          matching: find.text('0.1.0'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('settings-section-about')),
          matching: find.text('7'),
        ),
        findsOneWidget,
      );
      const ru = AppLocalizations(Locale('ru'));
      expect(find.text(ru.tr('settings.about.offlineNote')), findsOneWidget);
      expect(find.text(ru.tr('settings.about.donorsNote')), findsOneWidget);
      for (var index = 0; index < kDonorSources.length; index++) {
        final donor = kDonorSources[index];
        final card = find.byKey(ValueKey<String>('about-donor-$index'));
        expect(card, findsOneWidget);
        expect(
          find.descendant(of: card, matching: find.text(donor.project)),
          findsOneWidget,
          reason: donor.project,
        );
        expect(
          find.descendant(
            of: card,
            matching: find.textContaining(donor.repository),
          ),
          findsOneWidget,
          reason: donor.repository,
        );
        expect(
          find.descendant(
            of: card,
            matching: find.textContaining(donor.license),
          ),
          findsOneWidget,
          reason: donor.license,
        );
        expect(
          find.descendant(of: card, matching: find.textContaining(donor.what)),
          findsOneWidget,
          reason: donor.what,
        );
      }
      expect(find.textContaining('ConvertX'), findsWidgets);
    },
  );

  testWidgets(
    'Настройки (широкий экран): масштаб текста 2.0 без переполнений',
    (tester) async {
      _setSurface(tester, const Size(1400, 1000));
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      final h = _SettingsHarness.create();
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('settings-nav-updates')),
        findsOneWidget,
      );
      await tester.ensureVisible(_navItem('about'));
      await tester.pumpAndSettle();
      await tester.tap(_navItem('about'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(AboutSection), findsOneWidget);
      await tester.ensureVisible(_navItem('appearance'));
      await tester.pumpAndSettle();
      await tester.tap(_navItem('appearance'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Настройки (узкий экран): выбранный раздел и выбор через лист с поиском',
    (tester) async {
      _setSurface(tester, const Size(430, 1000));
      final h = _SettingsHarness.create();
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();

      // Стартовый экран — «Обновления»; стены навигации на мобильном нет.
      expect(
        find.byKey(const ValueKey<String>('settings-section-picker')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('settings-section-updates')),
        findsOneWidget,
      );
      expect(find.text('Текущая версия: 0.1.0 (сборка 7)'), findsOneWidget);
      expect(_navItem('updates'), findsNothing);
      expect(_navItem('engines'), findsNothing);
      expect(find.text('Проверить обновления'), findsOneWidget);

      // Открываем лист выбора раздела и ищем «Компоненты».
      await tester.tap(
        find.byKey(const ValueKey<String>('settings-section-picker')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(_navItem('updates'), findsOneWidget);
      expect(_navItem('about'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey<String>('settings-search-field')),
        'компонент',
      );
      await tester.pump();
      expect(_navItem('engines'), findsOneWidget);
      expect(_navItem('updates'), findsNothing);
      await tester.tap(_navItem('engines'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('settings-section-engines')),
        findsOneWidget,
      );
      expect(find.byType(EnginesSection), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('settings-section-picker')),
          matching: find.text('Компоненты'),
        ),
        findsOneWidget,
      );

      // Скрытый список разделов позволяет палитре команд открыть раздел.
      final hiddenAbout = find.byKey(
        const ValueKey<String>('settings-nav-about'),
        skipOffstage: false,
      );
      expect(hiddenAbout, findsOneWidget);
      final aboutNav = tester.widget<InkWell>(hiddenAbout);
      aboutNav.onTap?.call();
      await tester.pumpAndSettle();
      expect(find.byType(AboutSection), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('settings-section-about')),
        findsOneWidget,
      );
    },
  );
}
