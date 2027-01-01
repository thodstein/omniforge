import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/features/tools/format_catalog_sheet.dart';

Widget _app() {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: <LocalizationsDelegate<dynamic>>[
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: FilledButton(
            key: const ValueKey<String>('open-formats'),
            onPressed: () => showFormatCatalogSheet(context),
            child: const Text('Открыть'),
          ),
        ),
      ),
    ),
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Справочник форматов: широкий экран — боковая диалоговая панель с изменяемой шириной',
    (tester) async {
      _setSurface(tester, const Size(1200, 900));
      await tester.pumpWidget(_app());
      await tester.tap(find.byKey(const ValueKey<String>('open-formats')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('format-catalog-dialog')),
        findsOneWidget,
      );
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsOneWidget,
      );
      // Источники доноров убраны из рабочего UI (перенесены в «О программе»).
      expect(find.textContaining('Источник'), findsNothing);
      expect(find.textContaining('ConvertX'), findsNothing);

      // Поиск по источнику больше не находит семейства.
      await tester.enterText(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        'ConvertX',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-catalog-reset')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('format-catalog-reset')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsOneWidget,
      );

      // Поиск по расширению.
      await tester.enterText(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        'svg',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-family-images')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsNothing,
      );

      // Панель можно расширить перетаскиванием левого края.
      final panel = find.byKey(const ValueKey<String>('format-catalog-panel'));
      final before = tester.getSize(panel).width;
      await tester.drag(
        find.byKey(const ValueKey<String>('format-catalog-resize-handle')),
        const Offset(-90, 0),
      );
      await tester.pumpAndSettle();
      final after = tester.getSize(panel).width;
      expect(after, greaterThan(before));

      await tester.tap(
        find.byKey(const ValueKey<String>('format-catalog-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('format-catalog-dialog')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Справочник форматов: узкий экран — нижний лист без переполнений',
    (tester) async {
      _setSurface(tester, const Size(430, 900));
      await tester.pumpWidget(_app());
      await tester.tap(find.byKey(const ValueKey<String>('open-formats')));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('format-catalog-dialog')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsOneWidget,
      );
      expect(find.textContaining('Источник'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        'svg',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-family-images')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('format-catalog-close')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    },
  );
}
