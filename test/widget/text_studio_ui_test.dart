import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/features/utilities/text_tools_screen.dart';

Widget _app(Widget child) {
  return MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: <LocalizationsDelegate<dynamic>>[
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    theme: ThemeData(useMaterial3: true, splashFactory: NoSplash.splashFactory),
    home: child,
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _enterText(WidgetTester tester, String key, String text) async {
  final finder = find.byKey(ValueKey<String>(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.enterText(finder, text);
  await tester.pump();
}

String? _selectableText(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<SelectableText>(finder).data;
}

String? _textByKey(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Text>(finder).data;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const l10n = AppLocalizations(Locale('ru'));

  testWidgets('Regex: поиск совпадений, замена, флаги и ошибка шаблона', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2600));
    await tester.pumpWidget(
      _app(const TextToolsScreen(initialInput: 'Привет 123, мир 456')),
    );
    await tester.pump();

    await _enterText(tester, 'texttools-regex-pattern', r'([А-Яа-я]+)\s+(\d+)');
    await _tap(tester, find.byKey(const ValueKey('texttools-regex-find')));
    final found = _selectableText(tester, 'texttools-output')!;
    expect(found, contains('1. [0..10] Привет 123'));
    expect(found, contains('1=Привет'));
    expect(found, contains('2=123'));
    expect(found, contains('2. [12..19] мир 456'));

    await _enterText(tester, 'texttools-regex-replacement', r'$2:$1');
    await _tap(tester, find.byKey(const ValueKey('texttools-regex-replace')));
    expect(_selectableText(tester, 'texttools-output'), '123:Привет, 456:мир');

    // Регистр: без флага шаблон не находит совпадений.
    await _enterText(tester, 'texttools-regex-pattern', 'привет');
    await _enterText(tester, 'texttools-regex-replacement', 'X');
    await _tap(tester, find.byKey(const ValueKey('texttools-regex-replace')));
    expect(_selectableText(tester, 'texttools-output'), 'Привет 123, мир 456');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-regex-ignore-case')),
    );
    await _tap(tester, find.byKey(const ValueKey('texttools-regex-replace')));
    expect(_selectableText(tester, 'texttools-output'), 'X 123, мир 456');

    // Некорректное выражение — понятная ошибка без результата.
    await _enterText(tester, 'texttools-regex-pattern', '(');
    await _tap(tester, find.byKey(const ValueKey('texttools-regex-find')));
    expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('texttools-output')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Парсинг и форматирование: JSON, YAML, XML и конвертации', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2600));
    await tester.pumpWidget(_app(const TextToolsScreen()));
    await tester.pump();

    await _enterText(tester, 'texttools-input', '{ "b": 1, "a": [2, 3] }');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-json-pretty')),
    );
    final pretty = _selectableText(tester, 'texttools-output')!;
    expect(pretty, contains('"a": ['));
    expect(pretty, contains('\n'));
    expect(find.byKey(const ValueKey('texttools-error')), findsNothing);

    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-json-minify')),
    );
    expect(_selectableText(tester, 'texttools-output'), '{"b":1,"a":[2,3]}');

    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-json-validate')),
    );
    expect(find.byKey(const ValueKey('texttools-error')), findsNothing);
    expect(
      _selectableText(tester, 'texttools-output'),
      l10n.tr('utilities.textTools.parseValidJson'),
    );

    await _enterText(tester, 'texttools-input', '{');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-json-validate')),
    );
    expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('texttools-output')), findsNothing);

    await _enterText(tester, 'texttools-input', 'b: 1\na:\n  - x\n  - y\n');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-yaml-pretty')),
    );
    expect(_selectableText(tester, 'texttools-output'), contains('a:\n  - x'));
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-yaml-validate')),
    );
    expect(
      _selectableText(tester, 'texttools-output'),
      l10n.tr('utilities.textTools.parseValidYaml'),
    );
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-yaml-to-json')),
    );
    expect(_selectableText(tester, 'texttools-output'), contains('"a": ['));

    await _enterText(tester, 'texttools-input', 'a: [1');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-yaml-validate')),
    );
    expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);

    await _enterText(tester, 'texttools-input', '<root><a>1</a></root>');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-xml-pretty')),
    );
    expect(
      _selectableText(tester, 'texttools-output'),
      '<root>\n  <a>1</a>\n</root>',
    );
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-xml-validate')),
    );
    expect(
      _selectableText(tester, 'texttools-output'),
      l10n.tr('utilities.textTools.parseValidXml'),
    );

    await _enterText(tester, 'texttools-input', '<root>');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-xml-validate')),
    );
    expect(find.byKey(const ValueKey('texttools-error')), findsOneWidget);

    await _enterText(tester, 'texttools-input', '{"a": 1, "b": [2, 3]}');
    await _tap(
      tester,
      find.byKey(const ValueKey('texttools-parse-json-to-yaml')),
    );
    final yaml = _selectableText(tester, 'texttools-output')!;
    expect(yaml, contains('a: 1'));
    expect(yaml, contains('- 2'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Сравнение: diff с +/−, статистика и обновление при вводе', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2600));
    await tester.pumpWidget(
      _app(const TextToolsScreen(initialInput: 'первая\nвторая\nтретья')),
    );
    await tester.pump();

    await _enterText(tester, 'texttools-diff-input', 'первая\nновая\nтретья');
    await _tap(tester, find.byKey(const ValueKey('texttools-diff-run')));

    final diff = _selectableText(tester, 'texttools-output')!;
    expect(diff, contains('  первая'));
    expect(diff, contains('- вторая'));
    expect(diff, contains('+ новая'));
    expect(diff, contains('  третья'));

    final stats = _textByKey(tester, 'texttools-diff-stats');
    expect(
      stats,
      l10n.tr(
        'utilities.textTools.diffStats',
        params: const <String, String>{
          'added': '1',
          'removed': '1',
          'changed': '1',
          'unchanged': '2',
        },
      ),
    );

    // Изменение исходного текста сбрасывает статистику и результат diff.
    await _enterText(tester, 'texttools-input', 'другое');
    expect(find.byKey(const ValueKey('texttools-diff-stats')), findsNothing);
    expect(
      find.byKey(const ValueKey('texttools-output-empty')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Текстовые инструменты: новые секции без переполнений 430/2.0', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 900));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    await tester.pumpWidget(
      _app(const TextToolsScreen(initialInput: 'Пример текста')),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text(l10n.tr('utilities.textTools.title')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
