import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/features/utilities/markdown_editor_screen.dart';
import 'package:path/path.dart' as p;

const String _sampleMarkdown = '''# Заголовок

Текст с **жирным**, *курсивом*, `кодом` и [ссылкой](https://example.com).

- пункт один
- пункт два

1. первый
2. второй

> цитата строки

```dart
final x = 42;
```

| Имя | Значение |
| --- | --- |
| A | 1 |

![Схема](https://example.com/schema.png)
''';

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

String? _textByKey(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Text>(finder).data;
}

String? _textFieldText(WidgetTester tester, String key) {
  final finder = find.byKey(ValueKey<String>(key));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<TextField>(finder).controller?.text;
}

bool _spanHasBold(InlineSpan span, String fragment) {
  if (span is! TextSpan) return false;
  final text = span.text ?? '';
  if (text.contains(fragment) && span.style?.fontWeight == FontWeight.bold) {
    return true;
  }
  for (final child in span.children ?? const <InlineSpan>[]) {
    if (_spanHasBold(child, fragment)) return true;
  }
  return false;
}

Text? _textWidgetContaining(WidgetTester tester, Finder scope, String text) {
  final finder = find.descendant(of: scope, matching: find.byType(Text));
  for (final widget in tester.widgetList<Text>(finder)) {
    final plain = widget.data ?? widget.textSpan?.toPlainText() ?? '';
    if (plain.contains(text)) return widget;
  }
  return null;
}

class _ClipboardMock {
  String? value;
  final List<String> writes = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          switch (call.method) {
            case 'Clipboard.setData':
              final args = call.arguments;
              if (args is Map) {
                final text = args['text'];
                if (text is String) {
                  writes.add(text);
                  value = text;
                }
              }
              return null;
            case 'Clipboard.getData':
              final current = value;
              if (current == null) return null;
              return <String, dynamic>{'text': current};
            default:
              return null;
          }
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

  testWidgets(
    'MarkdownPreview: заголовок, код, списки, цитата, ссылка, таблица',
    (tester) async {
      _setSurface(tester, const Size(1000, 2400));
      await tester.pumpWidget(
        _app(
          const Scaffold(
            body: SingleChildScrollView(
              child: MarkdownPreview(markdown: _sampleMarkdown),
            ),
          ),
        ),
      );
      await tester.pump();

      final scope = find.byType(MarkdownPreview);
      expect(find.textContaining('Заголовок'), findsOneWidget);
      expect(find.textContaining('жирным'), findsOneWidget);
      expect(find.textContaining('пункт один'), findsOneWidget);
      expect(find.textContaining('первый'), findsOneWidget);
      expect(find.textContaining('цитата строки'), findsOneWidget);
      expect(find.textContaining('Имя'), findsOneWidget);
      expect(find.textContaining('Значение'), findsOneWidget);
      expect(find.textContaining('Схема'), findsOneWidget);
      // Внешние изображения не загружаются — Image-виджетов нет.
      expect(find.byType(Image), findsNothing);

      final boldWidget = _textWidgetContaining(tester, scope, 'жирным');
      expect(boldWidget, isNotNull);
      final boldSpan = boldWidget!.textSpan!;
      expect(_spanHasBold(boldSpan, 'жирным'), isTrue);

      final codeWidget = _textWidgetContaining(tester, scope, 'final x = 42;');
      expect(codeWidget, isNotNull);
      expect(codeWidget!.style?.fontFamily, AppTheme.monoFont);

      // Жирный заголовок h1 использует крупный стиль и вес w700.
      final headingWidget = _textWidgetContaining(tester, scope, 'Заголовок');
      expect(headingWidget, isNotNull);
      expect(headingWidget!.style?.fontWeight, FontWeight.w700);
      expect(_spanHasBold(headingWidget.textSpan!, 'Заголовок'), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('MarkdownPreview: пустой текст показывает подсказку', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 600));
    await tester.pumpWidget(
      _app(const Scaffold(body: MarkdownPreview(markdown: '   \n  '))),
    );
    await tester.pump();
    expect(
      find.text(l10n.tr('utilities.markdownEditor.previewEmpty')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Редактор: моноширинный ввод, живой предпросмотр, статистика', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2000));
    await tester.pumpWidget(
      _app(
        const MarkdownEditorScreen(initialText: 'Привет мир\nвторая строка'),
      ),
    );
    await tester.pump();

    expect(_textByKey(tester, 'markdown-editor-stat-chars'), '24');
    expect(_textByKey(tester, 'markdown-editor-stat-words'), '4');
    expect(_textByKey(tester, 'markdown-editor-stat-lines'), '2');

    final editor = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('markdown-editor-input')),
    );
    expect(editor.style?.fontFamily, AppTheme.monoFont);
    expect(editor.controller?.text, 'Привет мир\nвторая строка');

    final previewKey = find.byKey(
      const ValueKey<String>('markdown-editor-preview'),
    );
    expect(
      find.descendant(
        of: previewKey,
        matching: find.textContaining('Привет мир'),
      ),
      findsOneWidget,
    );

    const updated = '# Заголовок\n\n- Пункт\n\n```dart\nfinal x = 42;\n```';
    await _enterText(tester, 'markdown-editor-input', updated);
    expect(_textByKey(tester, 'markdown-editor-stat-lines'), '7');
    expect(
      find.descendant(
        of: previewKey,
        matching: find.textContaining('Заголовок'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: previewKey, matching: find.textContaining('Пункт')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: previewKey,
        matching: find.textContaining('final x = 42;'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: previewKey, matching: find.textContaining('# ')),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Редактор: открытие файла, сохранение и копирование', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 2000));
    final sandbox = Directory.systemTemp.createTempSync('omniforge_md_editor_');
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    final source = File(p.join(sandbox.path, 'note.md'));
    const sourceText = '# Из файла\n\nТекст файла';
    source.writeAsStringSync(sourceText);

    final clipboard = _ClipboardMock();
    clipboard.install();
    addTearDown(clipboard.uninstall);

    final saved = File(p.join(sandbox.path, 'saved.md'));
    String? capturedName;
    Uint8List? capturedBytes;

    await tester.pumpWidget(
      _app(
        MarkdownEditorScreen(
          openFile: () async => source.path,
          saveFile: (fileName, bytes) async {
            capturedName = fileName;
            capturedBytes = Uint8List.fromList(bytes);
            saved.writeAsBytesSync(bytes);
            return saved.path;
          },
        ),
      ),
    );
    await tester.pump();

    await _tap(tester, find.byKey(const ValueKey('markdown-editor-open')));
    await _waitFor(
      tester,
      () => _textFieldText(tester, 'markdown-editor-input') == sourceText,
      reason: 'загрузка файла в редактор',
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('markdown-editor-preview')),
        matching: find.textContaining('Из файла'),
      ),
      findsOneWidget,
    );

    await _tap(tester, find.byKey(const ValueKey('markdown-editor-save')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('markdown-editor-saved-path'))
          .evaluate()
          .isNotEmpty,
      reason: 'сохранение Markdown',
    );
    expect(capturedName, 'note.md');
    expect(utf8.decode(capturedBytes!), sourceText);
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsStringSync(), sourceText);
    await _dismissSnacks(tester);

    await _tap(tester, find.byKey(const ValueKey('markdown-editor-copy')));
    await _waitFor(
      tester,
      () => clipboard.writes.isNotEmpty,
      reason: 'копирование Markdown',
    );
    expect(clipboard.writes.single, sourceText);
    await _dismissSnacks(tester);

    // Сохранение нового документа без открытого файла — имя document.md.
    capturedName = null;
    capturedBytes = null;
    await tester.pumpWidget(
      _app(
        MarkdownEditorScreen(
          key: UniqueKey(),
          initialText: '# Новый документ',
          saveFile: (fileName, bytes) async {
            capturedName = fileName;
            capturedBytes = Uint8List.fromList(bytes);
            return p.join(sandbox.path, fileName);
          },
        ),
      ),
    );
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey('markdown-editor-save')));
    await _waitFor(
      tester,
      () => capturedName != null,
      reason: 'сохранение нового документа',
    );
    expect(capturedName, 'document.md');
    expect(utf8.decode(capturedBytes!), '# Новый документ');
    await _dismissSnacks(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Редактор: ошибки открытия и сохранения', (tester) async {
    _setSurface(tester, const Size(1200, 2000));
    final sandbox = Directory.systemTemp.createTempSync(
      'omniforge_md_editor_err_',
    );
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      _app(
        MarkdownEditorScreen(
          initialText: 'текст',
          openFile: () async => p.join(sandbox.path, 'missing.md'),
          saveFile: (fileName, bytes) async {
            throw const FileSystemException('диск недоступен');
          },
        ),
      ),
    );
    await tester.pump();

    await _tap(tester, find.byKey(const ValueKey('markdown-editor-open')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('markdown-editor-error'))
          .evaluate()
          .isNotEmpty,
      reason: 'ошибка отсутствующего файла',
    );
    expect(_textFieldText(tester, 'markdown-editor-input'), 'текст');

    await _tap(tester, find.byKey(const ValueKey('markdown-editor-save')));
    await _waitFor(
      tester,
      () => find.byType(SnackBar).evaluate().isNotEmpty,
      reason: 'ошибка сохранения',
    );
    expect(find.byKey(const ValueKey('markdown-editor-error')), findsOneWidget);
    await _dismissSnacks(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Редактор: один заголовок и отсутствие переполнений 430/2.0', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 900));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    await tester.pumpWidget(
      _app(const MarkdownEditorScreen(initialText: _sampleMarkdown)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      find.text(l10n.tr('utilities.markdownEditor.title')),
      findsOneWidget,
    );
    expect(find.byType(AppBar), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
