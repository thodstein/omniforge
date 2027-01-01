import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/features/shell/app_shell.dart';

const List<Widget> _testPages = <Widget>[
  Center(child: Text('Главная (тест)')),
  Center(child: Text('Инструменты (тест)')),
  Center(child: Text('Задачи (тест)')),
  Center(child: Text('Настройки (тест)')),
];

Widget _shellApp() {
  return ProviderScope(
    overrides: [
      currentVersionProvider.overrideWithValue(
        const AppVersion(0, 1, 0, build: 1),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(platform: TargetPlatform.android),
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: const AppShell(pages: _testPages),
    ),
  );
}

Future<void> _ctrlKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Оболочка: узкий экран (NavigationBar) при масштабе 2.0', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(_shellApp());
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(SafeArea), findsWidgets);
    expect(find.text('Главная (тест)'), findsOneWidget);

    // Переключение вкладок и палитра при крупном тексте не переполняются.
    await tester.tap(find.text('Инструменты'));
    await tester.pumpAndSettle();
    expect(find.text('Инструменты (тест)'), findsOneWidget);
    await _ctrlKey(tester, LogicalKeyboardKey.keyK);
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsOneWidget,
    );
    // В палитре доступны разделы настроек (дополнительные действия оболочки).
    expect(
      find.byKey(
        const ValueKey<String>('command-palette-action-settings-updates'),
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    await _ctrlKey(tester, LogicalKeyboardKey.digit4);
    expect(find.text('Настройки (тест)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Оболочка: компактный rail при масштабе 2.0 и кнопка палитры', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(_shellApp());
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('command-palette-button')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('command-palette-button')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'Оболочка: Ctrl+K открывает палитру повторно и Ctrl+K закрывает',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_shellApp());
      await tester.pumpAndSettle();
      await _ctrlKey(tester, LogicalKeyboardKey.keyK);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await _ctrlKey(tester, LogicalKeyboardKey.keyK);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );

      // Ctrl+3 переключает вкладку и при открытой палитре.
      await _ctrlKey(tester, LogicalKeyboardKey.keyK);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await _ctrlKey(tester, LogicalKeyboardKey.digit3);
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
      expect(find.text('Задачи (тест)'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AppShell)),
        listen: false,
      );
      expect(container.read(selectedTabProvider), 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
