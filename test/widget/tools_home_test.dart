import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/preview/safe_preview_screen.dart';
import 'package:omniforge/features/tools/tool_catalog.dart';
import 'package:omniforge/features/tools/tools_home_screen.dart';
import 'package:path/path.dart' as p;

class _ToolsHarness {
  _ToolsHarness(this.sandbox, this.db);

  final Directory sandbox;
  final AppDatabase db;

  static _ToolsHarness create() {
    final sandbox = Directory.systemTemp.createTempSync('omniforge_tools_ui_');
    return _ToolsHarness(sandbox, AppDatabase.memory());
  }

  Widget app() {
    final engines = Directory(p.join(sandbox.path, 'engines'));
    final models = Directory(p.join(sandbox.path, 'models'));
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engines, modelsDir: models),
        ),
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

  testWidgets('Хаб инструментов: поиск, категории и пустой результат', (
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

    for (final tool in ToolCatalog.entries) {
      expect(
        find.byKey(ValueKey<String>('tool-card-${tool.id}')),
        findsOneWidget,
        reason: tool.id,
      );
    }
    expect(find.text('Избранное'), findsNothing);
    expect(find.text('Недавние'), findsNothing);

    // Поиск по русскому названию/ключевым словам.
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

    await tester.enterText(
      find.byKey(const ValueKey<String>('tools-search-field')),
      'pdf',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('tool-card-pdf')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tool-card-images')),
      findsNothing,
    );

    // Категория фильтрует карточки.
    await tester.enterText(
      find.byKey(const ValueKey<String>('tools-search-field')),
      '',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('tools-category-pdf')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('tool-card-pdf')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tool-card-images')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey<String>('tool-card-ocr')), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('tools-category-all')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('tool-card-images')),
      findsOneWidget,
    );

    // Неизвестный запрос показывает пустое состояние.
    await tester.enterText(
      find.byKey(const ValueKey<String>('tools-search-field')),
      'нет такого инструмента zzz',
    );
    await tester.pumpAndSettle();
    expect(find.text('Инструменты не найдены'), findsOneWidget);

    await harness.dispose(tester);
  });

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
}
