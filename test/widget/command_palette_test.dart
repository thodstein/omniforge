import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/features/shell/command_palette.dart';
import 'package:omniforge/features/shell/shell_tab_provider.dart';

class _PaletteHost extends ConsumerStatefulWidget {
  const _PaletteHost();

  @override
  ConsumerState<_PaletteHost> createState() => _PaletteHostState();
}

class _PaletteHostState extends ConsumerState<_PaletteHost> {
  @override
  Widget build(BuildContext context) {
    final selectedTab = ref.watch(selectedTabProvider);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('selected-tab:$selectedTab'),
            FilledButton(
              key: const ValueKey<String>('open-palette'),
              onPressed: () => showCommandPalette(context, ref),
              child: const Text('Открыть палитру'),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _app() {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: const _PaletteHost(),
    ),
  );
}

Future<void> _openPalette(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey<String>('open-palette')));
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey<String>('command-palette-dialog')),
    findsOneWidget,
  );
}

void main() {
  testWidgets('Палитра команд: вкладки, инструменты, поиск и переход', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text('selected-tab:0'), findsOneWidget);

    await _openPalette(tester);
    expect(
      find.byKey(const ValueKey<String>('command-palette-tab-home')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('command-palette-input')),
      findsOneWidget,
    );

    // Поиск фильтрует список и находит инструмент PDF.
    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'pdf',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('command-palette-tool-pdf')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'задачи',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('command-palette-tab-jobs')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('command-palette-tool-pdf')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('command-palette-tab-jobs')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    expect(find.text('selected-tab:2'), findsOneWidget);

    // Поиск по ключевым словам находит инструмент OCR.
    await _openPalette(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'распознавание',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('command-palette-tool-ocr')),
      findsOneWidget,
    );

    // Пустой результат показывает подсказку.
    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'несуществующий запрос xyz',
    );
    await tester.pump();
    expect(
      find.text('Ничего не найдено. Попробуйте другой запрос.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('command-palette-tool-ocr')),
      findsNothing,
    );

    // Esc закрывает палитру без смены вкладки.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    expect(find.text('selected-tab:2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
