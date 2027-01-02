import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/widgets/omni_components.dart';
import 'package:omniforge/features/shell/command_palette.dart';
import 'package:omniforge/features/shell/shell_tab_provider.dart';
import 'package:omniforge/features/tools/tool_catalog.dart';

class _PaletteHost extends ConsumerStatefulWidget {
  const _PaletteHost({this.withActions = false});

  final bool withActions;

  @override
  ConsumerState<_PaletteHost> createState() => _PaletteHostState();
}

class _PaletteHostState extends ConsumerState<_PaletteHost> {
  String _chosen = '-';
  String _last = '-';

  void _choose(String id) {
    setState(() => _chosen = id);
  }

  List<PaletteAction> _actions() {
    return <PaletteAction>[
      PaletteAction(
        id: 'alpha',
        title: 'Тестовая команда Альфа',
        subtitle: 'Первое действие',
        icon: Icons.play_arrow,
        keywords: 'zebra alpha',
        groupKey: 'settings.sections.title',
        onTap: () => _choose('alpha'),
      ),
      PaletteAction(
        id: 'beta',
        title: 'Тестовая команда Бета',
        subtitle: 'Второе действие',
        icon: Icons.pause,
        keywords: 'zebra beta',
        groupKey: 'settings.sections.title',
        onTap: () => _choose('beta'),
      ),
      PaletteAction(
        id: 'gamma',
        title: 'Тестовая команда Гамма',
        subtitle: 'Третье действие',
        icon: Icons.stop,
        keywords: 'zebra gamma',
        groupKey: 'settings.sections.title',
        onTap: () => _choose('gamma'),
      ),
    ];
  }

  List<PaletteAction> _recent() {
    return <PaletteAction>[
      PaletteAction(
        id: 'recent-one',
        title: 'Недавнее действие',
        subtitle: 'Подсказка',
        icon: Icons.history,
        keywords: 'recent недавнее',
        onTap: () => _choose('recent-one'),
      ),
    ];
  }

  Future<void> _open() async {
    final actions = widget.withActions ? _actions() : const <PaletteAction>[];
    final recent = widget.withActions ? _recent() : const <PaletteAction>[];
    final chosen = await showCommandPalette(
      context,
      ref,
      actions: actions,
      recent: recent,
    );
    if (!mounted || chosen == null) return;
    setState(() => _last = chosen.id);
  }

  @override
  Widget build(BuildContext context) {
    final selectedTab = ref.watch(selectedTabProvider);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('selected-tab:$selectedTab'),
            Text('chosen:$_chosen'),
            Text('last:$_last'),
            FilledButton(
              key: const ValueKey<String>('open-palette'),
              onPressed: _open,
              child: const Text('Открыть палитру'),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _app({bool withActions = false}) {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: _PaletteHost(withActions: withActions),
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

OmniSemantics _rowSemantics(WidgetTester tester, String key) {
  return tester.widget<OmniSemantics>(
    find.byKey(ValueKey<String>('command-palette-$key')),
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

  testWidgets('Палитра команд: клавиатура, секции «Недавние» и действия', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app(withActions: true));
    await tester.pumpAndSettle();
    await _openPalette(tester);

    // Начальное представление: «Недавние» и группа действий.
    expect(find.text('Недавние'), findsOneWidget);
    expect(find.text('Разделы настроек'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('command-palette-recent-recent-one')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('command-palette-action-alpha')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('command-palette-action-beta')),
      findsOneWidget,
    );

    // Первая выбранная строка — недавняя, а не «Главная».
    expect(_rowSemantics(tester, 'recent-recent-one').selected, isTrue);
    expect(_rowSemantics(tester, 'tab-home').selected, isFalse);
    final recentSemantics = _rowSemantics(tester, 'recent-recent-one');
    expect(recentSemantics.role, SemanticsRole.listItem);
    expect(recentSemantics.button, isTrue);
    expect(
      tester
          .widgetList<Semantics>(find.byType(Semantics))
          .any((widget) => widget.properties.role == SemanticsRole.list),
      isTrue,
    );

    // ArrowDown → вторая строка (действие «Альфа»), Enter открывает её.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_rowSemantics(tester, 'action-alpha').selected, isTrue);
    expect(_rowSemantics(tester, 'recent-recent-one').selected, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    expect(find.text('chosen:alpha'), findsOneWidget);
    expect(find.text('last:alpha'), findsOneWidget);

    // Поиск: смена запроса сбрасывает выбор на первую строку результата.
    await _openPalette(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'zebra',
    );
    await tester.pump();
    expect(_rowSemantics(tester, 'action-alpha').selected, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_rowSemantics(tester, 'action-beta').selected, isTrue);
    await tester.enterText(
      find.byKey(const ValueKey<String>('command-palette-input')),
      'zebra gamma',
    );
    await tester.pump();
    expect(_rowSemantics(tester, 'action-gamma').selected, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('chosen:gamma'), findsOneWidget);
    expect(find.text('last:gamma'), findsOneWidget);

    // Home/End перемещают выбор к краям списка.
    await _openPalette(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(
      _rowSemantics(tester, 'tool-${ToolCatalog.entries.last.id}').selected,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(_rowSemantics(tester, 'recent-recent-one').selected, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    expect(_rowSemantics(tester, 'tab-tools').selected, isTrue);

    // Esc закрывает палитру, не выполняя выбранное действие.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('command-palette-dialog')),
      findsNothing,
    );
    expect(find.text('chosen:gamma'), findsOneWidget);
    expect(find.text('last:gamma'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'Палитра команд: Enter на пустом запросе не открывает «Главную»',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await _openPalette(tester);

      // Без дополнительных действий выбор пуст: Enter ничего не запускает.
      expect(_rowSemantics(tester, 'tab-home').selected, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      expect(find.text('selected-tab:0'), findsOneWidget);

      // Явный ArrowDown выбирает первую строку, после чего Enter срабатывает.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(_rowSemantics(tester, 'tab-home').selected, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
      expect(find.text('selected-tab:0'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('Палитра команд: выбранная строка прокручивается в область', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 520);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app(withActions: true));
    await tester.pumpAndSettle();
    await _openPalette(tester);

    final scrollFinder = find.descendant(
      of: find.byKey(const ValueKey<String>('command-palette-dialog')),
      matching: find.byType(SingleChildScrollView),
    );
    expect(scrollFinder, findsOneWidget);
    final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
    expect(scrollView.controller?.offset ?? 0, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(scrollView.controller!.offset, greaterThan(0));
    expect(
      _rowSemantics(tester, 'tool-${ToolCatalog.entries.last.id}').selected,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
