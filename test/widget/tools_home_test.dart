import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/content/donor_content.dart';
import 'package:omniforge/core/deps/dependency_catalog.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/widgets/omni_components.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/preview/safe_preview_screen.dart';
import 'package:omniforge/features/tools/tool_catalog.dart';
import 'package:omniforge/features/tools/tool_readiness.dart';
import 'package:omniforge/features/tools/tool_search.dart';
import 'package:omniforge/features/tools/tools_home_screen.dart';
import 'package:path/path.dart' as p;

List<EngineHealth> _healths({Set<String> missing = const <String>{}}) {
  final ids = <String>{
    for (final package in kDependencyPackages) ...package.engineIds,
  };
  return <EngineHealth>[
    for (final id in ids)
      missing.contains(id)
          ? EngineHealth.unavailable(id)
          : EngineHealth(engineId: id, available: true, version: '1.0'),
  ];
}

class _ToolsHarness {
  _ToolsHarness(this.sandbox, this.db);

  final Directory sandbox;
  final AppDatabase db;

  static _ToolsHarness create() {
    final sandbox = Directory.systemTemp.createTempSync('omniforge_tools_ui_');
    return _ToolsHarness(sandbox, AppDatabase.memory());
  }

  Widget app({List<EngineHealth>? healths}) {
    final engines = Directory(p.join(sandbox.path, 'engines'));
    final models = Directory(p.join(sandbox.path, 'models'));
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engines, modelsDir: models),
        ),
        engineHealthProvider.overrideWith((ref) async => healths ?? _healths()),
      ],
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: <LocalizationsDelegate<dynamic>>[
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        home: const Scaffold(body: ToolsHomeScreen()),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => db.close());
    await tester.pump(const Duration(milliseconds: 10));
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpAsync(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 40)),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ru = AppLocalizations(Locale('ru'));

  group('Логика каталога инструментов', () {
    test('поиск нормализует ё → е и взвешивает совпадения в названии', () {
      expect(normalizeToolSearchText('Ёжик ЁЛКА'), 'ежик елка');
      expect(toolSearchTokens('  Ёж   и  ёлка '), <String>['еж', 'и', 'елка']);

      final byPdf = filterToolEntries(
        entries: ToolCatalog.entries,
        query: 'pdf',
        titleOf: (tool) => ru.tr(tool.titleKey),
        descriptionOf: (tool) => ru.tr(tool.descriptionKey),
      );
      expect(byPdf, isNotEmpty);
      expect(byPdf.first.id, 'pdf');
      expect(byPdf.map((tool) => tool.id), contains('ocr'));
      expect(byPdf.map((tool) => tool.id), contains('preview'));

      final byYo = filterToolEntries(
        entries: ToolCatalog.entries,
        query: 'ё',
        titleOf: (tool) => ru.tr(tool.titleKey),
        descriptionOf: (tool) => ru.tr(tool.descriptionKey),
      );
      expect(byYo.map((tool) => tool.id), contains('scanner'));
    });

    test('категории отражают пользовательские задачи', () {
      expect(ToolCatalog.byId('archives')!.category, ToolCategory.archives);
      expect(ToolCatalog.byId('scanner')!.category, ToolCategory.documents);
      expect(ToolCatalog.byId('preview')!.category, ToolCategory.security);
      expect(
        ToolCatalog.entries
            .where((tool) => tool.category == ToolCategory.archives)
            .map((tool) => tool.id),
        <String>['archives'],
      );
      expect(
        ToolCatalog.entries
            .where((tool) => tool.category == ToolCategory.documents)
            .map((tool) => tool.id),
        containsAll(<String>['ocr', 'documents', 'scanner']),
      );
    });

    test('подборки дедуплицируют инструменты и не считают отсутствующие', () {
      const collection = ToolCollection(
        id: 'dup',
        titleRu: 'Дубль',
        titleEn: 'Dup',
        descriptionRu: '',
        descriptionEn: '',
        toolIds: <String>['pdf', 'pdf', 'missing', 'images', 'pdf'],
        source: 'test',
      );
      expect(
        ToolCatalog.entriesForCollection(collection)
            .map((tool) => tool.id)
            .toList(),
        <String>['pdf', 'images'],
      );
      final pdfCount = ToolCatalog.entriesForCollection(
        kToolCollections.firstWhere((item) => item.id == 'pdf-suite'),
      ).length;
      expect(pdfCount, 3);
    });

    test('готовность инструментов учитывает пакеты компонентов и Android', () {
      expect(
        requiredPackagesForTool(ToolCatalog.byId('documents')!)
            .map((package) => package.id),
        containsAll(<String>['documents', 'markup', 'graphics', 'djvu']),
      );
      expect(requiredPackagesForTool(ToolCatalog.byId('checksum')!), isEmpty);

      final noHealth = ToolReadinessResolver(healths: const <EngineHealth>[]);
      expect(
        noHealth.readinessFor(ToolCatalog.byId('checksum')!),
        ToolReadiness.ready,
      );
      expect(
        noHealth.readinessFor(ToolCatalog.byId('pdf')!),
        ToolReadiness.missing,
      );
      expect(
        noHealth.readinessFor(ToolCatalog.byId('archives')!),
        ToolReadiness.missing,
      );

      final allReady = ToolReadinessResolver(healths: _healths());
      expect(
        allReady.readinessFor(ToolCatalog.byId('documents')!),
        ToolReadiness.ready,
      );
      expect(
        allReady.readinessFor(ToolCatalog.byId('archives')!),
        ToolReadiness.ready,
      );

      expect(
        ToolReadinessResolver(
          healths: <EngineHealth>[
            const EngineHealth(engineId: 'android_pdfbox', available: true),
          ],
          isAndroid: true,
        ).readinessFor(ToolCatalog.byId('pdf')!),
        ToolReadiness.ready,
      );
      expect(
        ToolReadinessResolver(
          healths: const <EngineHealth>[],
          isAndroid: false,
        ).readinessFor(ToolCatalog.byId('pdf')!),
        ToolReadiness.missing,
      );
    });
  });

  testWidgets(
    'Хаб инструментов: поиск, категории, фильтры и пустой результат',
    (tester) async {
      _setSurface(tester, const Size(900, 1600));
      final harness = _ToolsHarness.create();
      addTearDown(() async {
        await tester.runAsync(() async {
          if (harness.sandbox.existsSync()) {
            harness.sandbox.deleteSync(recursive: true);
          }
        });
      });

      await tester.pumpWidget(harness.app());
      await _pumpAsync(tester);

      for (final tool in ToolCatalog.entries) {
        expect(
          find.byKey(ValueKey<String>('tool-card-${tool.id}')),
          findsOneWidget,
          reason: tool.id,
        );
      }
      expect(find.text('Избранное'), findsNothing);
      expect(find.text('Недавние'), findsNothing);
      expect(find.byKey(const ValueKey('tools-active-filters')), findsNothing);
      expect(
        find.byKey(const ValueKey('tools-collection-pdf-suite')),
        findsOneWidget,
      );

      // Поиск по русскому названию/ключевым словам скрывает подборки и
      // показывает чип активного фильтра.
      await tester.enterText(
        find.byKey(const ValueKey<String>('tools-search-field')),
        'сканер',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-scanner')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('tool-card-ocr')), findsNothing);
      expect(find.byKey(const ValueKey<String>('tool-card-pdf')), findsNothing);
      expect(
        find.byKey(const ValueKey('tools-collection-pdf-suite')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('tools-filter-query')), findsOneWidget);

      // Нормализация ё → е: запрос «ё» находит инструменты с буквой «е».
      await tester.enterText(
        find.byKey(const ValueKey<String>('tools-search-field')),
        'ё',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-scanner')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('tools-search-field')),
        'pdf',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-pdf')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsNothing,
      );

      // Сброс всех фильтров возвращает подборки.
      await tester.tap(find.byKey(const ValueKey('tools-clear-filters')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tools-active-filters')), findsNothing);
      expect(
        find.byKey(const ValueKey('tools-collection-pdf-suite')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsOneWidget,
      );

      // Категория фильтрует карточки.
      await tester.tap(
        find.byKey(const ValueKey<String>('tools-category-pdf')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-pdf')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey<String>('tool-card-ocr')), findsNothing);
      expect(
        find.byKey(const ValueKey('tools-filter-category')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tools-collection-pdf-suite')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('tools-category-archives')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-archives')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey<String>('tool-card-pdf')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey<String>('tools-category-all')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsOneWidget,
      );

      // Подборка: активный фильтр, сброс только подборки.
      await tester.tap(
        find.byKey(const ValueKey<String>('tools-collection-pdf-suite')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-pdf')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tools-filter-collection')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('tools-collection-reset')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tools-collection-pdf-suite')),
        findsOneWidget,
      );

      // Неизвестный запрос показывает пустое состояние и сброс.
      await tester.enterText(
        find.byKey(const ValueKey<String>('tools-search-field')),
        'нет такого инструмента zzz',
      );
      await tester.pumpAndSettle();
      expect(find.text('Инструменты не найдены'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('tools-reset-filters')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('tools-reset-filters')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsOneWidget,
      );

      await harness.dispose(tester);
    },
  );

  testWidgets('Хаб инструментов: избранное и недавние сохраняются в Drift', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final harness = _ToolsHarness.create();
    addTearDown(() async {
      await tester.runAsync(() async {
        if (harness.sandbox.existsSync()) {
          harness.sandbox.deleteSync(recursive: true);
        }
      });
    });

    await tester.pumpWidget(harness.app());
    await _pumpAsync(tester);

    // Добавление в избранное.
    final favoriteButton = find.byKey(
      const ValueKey<String>('tool-favorite-images'),
    );
    await tester.ensureVisible(favoriteButton);
    await tester.pumpAndSettle();
    await tester.tap(favoriteButton);
    await tester.pumpAndSettle();
    expect(find.text('Избранное'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tools-favorite-chip-images')),
      findsOneWidget,
    );
    final favoritesRaw = await tester.runAsync(
      () => harness.db.getSetting('ui.favoriteTools'),
    );
    expect(favoritesRaw, contains('images'));

    // Снятие из избранного убирает секцию.
    await tester.tap(favoriteButton);
    await tester.pumpAndSettle();
    expect(find.text('Избранное'), findsNothing);
    final afterToggle = await tester.runAsync(
      () => harness.db.getSetting('ui.favoriteTools'),
    );
    expect(afterToggle, isNot(contains('images')));

    // Открытие инструмента добавляет его в недавние и сохраняет настройку.
    final previewCard = find.byKey(const ValueKey<String>('tool-card-preview'));
    await tester.ensureVisible(previewCard);
    await tester.pumpAndSettle();
    await tester.tap(previewCard);
    await tester.pumpAndSettle();
    expect(find.byType(SafePreviewScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(SafePreviewScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Недавние'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tools-recent-chip-preview')),
      findsOneWidget,
    );
    final recentRaw = await tester.runAsync(
      () => harness.db.getSetting('ui.recentTools'),
    );
    expect(recentRaw, contains('preview'));

    await harness.dispose(tester);
  });

  testWidgets(
    'Хаб инструментов: готовность компонентов, компактные карточки и сетка',
    (tester) async {
      _setSurface(tester, const Size(1200, 1800));
      final harness = _ToolsHarness.create();
      addTearDown(() async {
        await tester.runAsync(() async {
          if (harness.sandbox.existsSync()) {
            harness.sandbox.deleteSync(recursive: true);
          }
        });
      });

      await tester.pumpWidget(
        harness.app(healths: _healths(missing: <String>{'imagemagick'})),
      );
      await _pumpAsync(tester);

      final readyText = ru.tr('tools.readiness.ready');
      final missingText = ru.tr('tools.readiness.missing');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-readiness-pdf')),
          matching: find.text(readyText),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-readiness-images')),
          matching: find.text(missingText),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-readiness-checksum')),
          matching: find.text(readyText),
        ),
        findsOneWidget,
      );

      // Компактные карточки: без строки «Открыть →», описание ≤ 2 строк.
      expect(find.text(ru.tr('tools.open')), findsNothing);
      final imagesDescription = tester.widget<Text>(
        find.text(ru.tr('tools.images.desc')),
      );
      expect(imagesDescription.maxLines, 2);
      final icons = tester.widgetList<IconTile>(
        find.descendant(
          of: find.byKey(const ValueKey('tool-card-images')),
          matching: find.byType(IconTile),
        ),
      );
      expect(icons, isNotEmpty);
      expect(icons.first.size, lessThanOrEqualTo(36));

      // 4 колонки на ширине 1200: первые четыре карточки на одной строке.
      final firstRow = <Offset>[
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-images'))),
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-pdf'))),
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-ocr'))),
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-documents'))),
      ];
      for (final offset in firstRow.skip(1)) {
        expect(offset.dy, firstRow.first.dy);
      }
      expect(firstRow.map((offset) => offset.dx).toSet().length, 4);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-media'))).dy,
        greaterThan(firstRow.first.dy),
      );

      await harness.dispose(tester);
    },
  );

  testWidgets(
    'Хаб инструментов: 430 px и масштаб текста 2.0 без переполнений',
    (tester) async {
      _setSurface(tester, const Size(430, 1400));
      final harness = _ToolsHarness.create();
      addTearDown(() async {
        await tester.runAsync(() async {
          if (harness.sandbox.existsSync()) {
            harness.sandbox.deleteSync(recursive: true);
          }
        });
      });
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;

      await tester.pumpWidget(harness.app());
      await _pumpAsync(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('tool-card-images')), findsOneWidget);
      // На узком экране карточки идут в одну колонку.
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('tool-card-pdf'))).dy,
        greaterThan(
          tester.getTopLeft(find.byKey(const ValueKey('tool-card-images'))).dy,
        ),
      );
      await harness.dispose(tester);
    },
  );

  testWidgets(
    'Хаб инструментов: 1400 px и масштаб текста 2.0 без переполнений',
    (tester) async {
      _setSurface(tester, const Size(1400, 1000));
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      final harness = _ToolsHarness.create();
      addTearDown(() async {
        await tester.runAsync(() async {
          if (harness.sandbox.existsSync()) {
            harness.sandbox.deleteSync(recursive: true);
          }
        });
      });
      await tester.pumpWidget(harness.app());
      await _pumpAsync(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('tool-card-pdf')), findsOneWidget);
      await harness.dispose(tester);
    },
  );

  testWidgets('Хаб инструментов: прогресс-индикатор HoverSurface на карточке', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1400));
    final harness = _ToolsHarness.create();
    addTearDown(() async {
      await tester.runAsync(() async {
        if (harness.sandbox.existsSync()) {
          harness.sandbox.deleteSync(recursive: true);
        }
      });
    });
    await tester.pumpWidget(harness.app());
    await _pumpAsync(tester);
    final surface = tester.widget<HoverSurface>(
      find.byKey(const ValueKey('tool-card-pdf')),
    );
    expect(surface.onTap, isNotNull);
    expect(surface.selected, isFalse);
    await harness.dispose(tester);
  });
}
