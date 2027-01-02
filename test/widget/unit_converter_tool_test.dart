import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/text/unit_converter.dart';
import 'package:omniforge/features/utilities/unit_converter_screen.dart';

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

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 400,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump();
  }
  fail(reason);
}

Future<void> _dismissSnacks(WidgetTester tester) async {
  for (final state in tester.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    if (state.mounted) state.removeCurrentSnackBar();
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 50));
}

String? _selectableText(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<SelectableText>(finder).data;
}

String _unitLabel(String categoryId, String unitId) {
  const l10n = AppLocalizations(Locale('ru'));
  final unit = UnitConverter.unitById(categoryId, unitId);
  final name = l10n.tr(unit.labelKey);
  if (name == unit.labelKey || name.isEmpty) return unit.symbol;
  return '$name (${unit.symbol})';
}

Future<void> _selectDropdown(
  WidgetTester tester,
  String dropdownKey,
  String optionLabel,
) async {
  final dropdown = find.byKey(ValueKey<String>(dropdownKey));
  await tester.ensureVisible(dropdown);
  await tester.pump();
  await tester.tap(dropdown);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.text(optionLabel).last);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

class _ClipboardMock {
  final List<String> writes = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments;
            if (args is Map) {
              final text = args['text'];
              if (text is String) writes.add(text);
            }
          }
          return null;
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const l10n = AppLocalizations(Locale('ru'));

  testWidgets('Конвертер единиц: категории, 0°C = 32°F = 273.15 K', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 1800));
    await tester.pumpWidget(_app(const UnitConverterScreen()));
    await tester.pump();

    for (final category in UnitConverter.categories) {
      expect(
        find.byKey(ValueKey<String>('unit-converter-category-${category.id}')),
        findsOneWidget,
      );
    }
    // По умолчанию: 1 м в км.
    expect(_selectableText(tester, 'unit-converter-result'), '0.001 км');

    await _tap(
      tester,
      find.byKey(const ValueKey('unit-converter-category-temperature')),
    );
    await _enterText(tester, 'unit-converter-input', '0');
    expect(_selectableText(tester, 'unit-converter-result'), '32 °F');

    await _selectDropdown(
      tester,
      'unit-converter-to',
      _unitLabel('temperature', 'k'),
    );
    expect(_selectableText(tester, 'unit-converter-result'), '273.15 K');

    await _selectDropdown(
      tester,
      'unit-converter-from',
      _unitLabel('temperature', 'f'),
    );
    await _selectDropdown(
      tester,
      'unit-converter-to',
      _unitLabel('temperature', 'c'),
    );
    await _enterText(tester, 'unit-converter-input', '32');
    expect(_selectableText(tester, 'unit-converter-result'), '0 °C');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Конвертер единиц: 1 км = 1000 м, swap, 1 ГБ = 1024 МБ', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 1800));
    await tester.pumpWidget(_app(const UnitConverterScreen()));
    await tester.pump();

    await _enterText(tester, 'unit-converter-input', '1');
    await _selectDropdown(
      tester,
      'unit-converter-from',
      _unitLabel('length', 'km'),
    );
    await _selectDropdown(
      tester,
      'unit-converter-to',
      _unitLabel('length', 'm'),
    );
    expect(_selectableText(tester, 'unit-converter-result'), '1000 м');

    await _tap(tester, find.byKey(const ValueKey('unit-converter-swap')));
    expect(_selectableText(tester, 'unit-converter-result'), '0.001 км');

    await _tap(
      tester,
      find.byKey(const ValueKey('unit-converter-category-data')),
    );
    await _enterText(tester, 'unit-converter-input', '1');
    expect(_selectableText(tester, 'unit-converter-result'), '1024 МБ');

    await _enterText(tester, 'unit-converter-input', '2.5');
    expect(_selectableText(tester, 'unit-converter-result'), '2560 МБ');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Конвертер единиц: копирование, пустое значение и ошибка', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 1800));
    final clipboard = _ClipboardMock();
    clipboard.install();
    addTearDown(clipboard.uninstall);

    await tester.pumpWidget(
      _app(
        const UnitConverterScreen(
          initialCategory: 'temperature',
          initialFrom: 'c',
          initialTo: 'f',
          initialValue: '0',
        ),
      ),
    );
    await tester.pump();
    expect(_selectableText(tester, 'unit-converter-result'), '32 °F');

    await _tap(tester, find.byKey(const ValueKey('unit-converter-copy')));
    await _waitFor(
      tester,
      () => clipboard.writes.isNotEmpty,
      reason: 'копирование результата конвертера',
    );
    expect(clipboard.writes.single, '32 °F');
    await _dismissSnacks(tester);

    await _enterText(tester, 'unit-converter-input', '');
    expect(find.byKey(const ValueKey('unit-converter-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('unit-converter-result')), findsNothing);

    await _enterText(tester, 'unit-converter-input', 'abc');
    expect(find.byKey(const ValueKey('unit-converter-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('unit-converter-result')), findsNothing);

    // Запятая как десятичный разделитель.
    await _enterText(tester, 'unit-converter-input', '36,6');
    expect(
      _selectableText(tester, 'unit-converter-result'),
      UnitConverter.formatResult('temperature', 'c', 'f', 36.6),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'Конвертер единиц: один заголовок и отсутствие переполнений 430/2.0',
    (tester) async {
      _setSurface(tester, const Size(430, 900));
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;

      await tester.pumpWidget(
        _app(
          const UnitConverterScreen(
            initialCategory: 'data',
            initialFrom: 'tb',
            initialTo: 'mb',
            initialValue: '1.5',
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.text(l10n.tr('utilities.unitConverter.title')),
        findsOneWidget,
      );
      expect(find.byType(AppBar), findsNothing);
      expect(
        _selectableText(tester, 'unit-converter-result'),
        UnitConverter.formatResult('data', 'tb', 'mb', 1.5),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
