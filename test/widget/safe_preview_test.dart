import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/markdown/markdown_converter.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/features/preview/safe_preview_screen.dart';
import 'package:omniforge/features/tools/tools_home_screen.dart';
import 'package:path/path.dart' as p;

import '../support/fake_pdf_engine.dart';

const String _docNs =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

String _docxXml(String body) {
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="$_docNs"><w:body>$body</w:body></w:document>';
}

Uint8List _buildDocx({
  required String documentXml,
  bool macros = false,
  bool externalLinks = false,
}) {
  final archive = Archive();
  archive.add(
    ArchiveFile.string(
      '[Content_Types].xml',
      '<?xml version="1.0" encoding="UTF-8"?>'
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="xml" ContentType="application/xml"/>'
          '<Default Extension="rels" '
          'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '</Types>',
    ),
  );
  archive.add(ArchiveFile.string('word/document.xml', documentXml));
  if (macros) {
    archive.add(ArchiveFile.bytes('word/vbaProject.bin', <int>[1, 2, 3, 4]));
  }
  if (externalLinks) {
    archive.add(
      ArchiveFile.string(
        'word/_rels/document.xml.rels',
        '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" '
            'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" '
            'Target="https://example.com/" TargetMode="External"/>'
            '</Relationships>',
      ),
    );
  }
  return ZipEncoder().encodeBytes(archive);
}

String _encodedWord(String value) =>
    '=?UTF-8?B?${base64.encode(utf8.encode(value))}?=';

String _buildEml() {
  return 'From: Иван Петров <ivan@example.ru>\r\n'
      'To: Мария Сидорова <maria@example.ru>\r\n'
      'Date: Sun, 27 Dec 2026 10:15:00 +0300\r\n'
      'Subject: ${_encodedWord('Тестовое письмо')}\r\n'
      'MIME-Version: 1.0\r\n'
      'Content-Type: multipart/mixed; boundary="mix-boundary"\r\n'
      '\r\n'
      '--mix-boundary\r\n'
      'Content-Type: text/plain; charset=UTF-8\r\n'
      'Content-Transfer-Encoding: base64\r\n'
      '\r\n'
      '${base64.encode(utf8.encode('Привет из EML'))}\r\n'
      '--mix-boundary\r\n'
      'Content-Type: text/plain; name="file.txt"\r\n'
      'Content-Disposition: attachment; filename="file.txt"\r\n'
      'Content-Transfer-Encoding: base64\r\n'
      '\r\n'
      '${base64.encode(utf8.encode('attachment data'))}\r\n'
      '--mix-boundary--\r\n';
}

Uint8List _buildXlsx() {
  return MarkdownConverter.toXlsx(
    '# Отчёт\n\n| Товар | Цена |\n| --- | --- |\n| Хлеб | 42 |\n',
  );
}

Uint8List _buildOdt() {
  const content = '''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content
 xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0">
 <office:body><office:text>
   <text:h text:outline-level="1">Заголовок ODT</text:h>
   <text:p>Текст из ODT-документа</text:p>
 </office:text></office:body>
</office:document-content>''';
  final archive = Archive()
    ..add(ArchiveFile.bytes('content.xml', utf8.encode(content)));
  return ZipEncoder().encodeBytes(archive);
}

List<int> _buildRtf() {
  final source =
      r"{\rtf1\ansi\ansicpg1251\deff0"
      r"\pard \'cf\'f0\'e8\'e2\'e5\'f2 \'e8\'e7 RTF\par}";
  return latin1.encode(source);
}

Uint8List _buildEpub() {
  const container =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>';
  const opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:title>Книга EPUB</dc:title></metadata>'
      '<manifest><item id="ch1" href="ch1.xhtml" '
      'media-type="application/xhtml+xml"/></manifest>'
      '<spine><itemref idref="ch1"/></spine></package>';
  const chapter =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
      '<h1>Глава книги</h1><p>Текст главы EPUB.</p>'
      '<script>alert("bad")</script></body></html>';
  final archive = Archive()
    ..add(ArchiveFile.bytes('mimetype', utf8.encode('application/epub+zip')))
    ..add(ArchiveFile.bytes('META-INF/container.xml', utf8.encode(container)))
    ..add(ArchiveFile.bytes('OEBPS/content.opf', utf8.encode(opf)))
    ..add(ArchiveFile.bytes('OEBPS/ch1.xhtml', utf8.encode(chapter)));
  return ZipEncoder().encodeBytes(archive);
}

class _PreviewHarness {
  _PreviewHarness({
    required this.sandbox,
    required this.paths,
    required this.pdfEngine,
  });

  final Directory sandbox;
  final AppPaths paths;
  final FakePdfEngine pdfEngine;
  bool _disposed = false;

  static Future<_PreviewHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_preview_ui_',
    );
    final paths = AppPaths.create(
      dataDir: Directory(p.join(sandbox.path, 'data')),
      systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
    );
    await paths.ensureDirectories();
    return _PreviewHarness(
      sandbox: sandbox,
      paths: paths,
      pdfEngine: FakePdfEngine(pageCount: 2),
    );
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        pdfEngineProvider.overrideWithValue(pdfEngine),
        engineHealthProvider.overrideWith(
          (ref) async => const <EngineHealth>[],
        ),
      ],
      child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

bool _hasText(String text) {
  if (find.textContaining(text).evaluate().isNotEmpty) return true;
  return find
      .byWidgetPredicate(
        (widget) =>
            widget is SelectableText && (widget.data ?? '').contains(text),
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 300,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 8));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
  fail(reason);
}

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 300,
}) async {
  await _waitFor(
    tester,
    () => _hasText(text),
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 40));
  });
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Безопасный просмотр DOCX: баннер, текст, предупреждения, очистка temp',
    (tester) async {
      _setSurface(tester, const Size(800, 1400));
      _setSurface(tester, const Size(800, 1400));
      final h = (await tester.runAsync(_PreviewHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final docx = File(p.join(h.sandbox.path, 'report.docx'));
      await tester.runAsync(() async {
        await docx.writeAsBytes(
          _buildDocx(
            documentXml: _docxXml(
              '<w:p><w:r><w:t>Привет из DOCX</w:t></w:r></w:p>',
            ),
            macros: true,
            externalLinks: true,
          ),
          flush: true,
        );
      });

      await tester.pumpWidget(h.app(SafePreviewScreen(initialFile: docx.path)));
      await _waitForText(tester, 'Привет из DOCX');

      expect(
        find.text(
          'Безопасный просмотр: макросы, скрипты, внешние ссылки и сеть не выполняются',
        ),
        findsOneWidget,
      );
      expect(_hasText('Документ DOCX'), isTrue);
      expect(_hasText('report.docx'), isTrue);
      expect(
        _hasText('Документ содержит макросы — они не выполняются.'),
        isTrue,
      );
      expect(
        _hasText('Документ содержит внешние ссылки — они не открываются.'),
        isTrue,
      );
      expect(find.textContaining('Предупреждения'), findsOneWidget);
      expect(find.byType(SelectableText), findsWidgets);

      final tempRoot = h.paths.tempRoot;
      if (tempRoot.existsSync()) {
        expect(
          tempRoot.listSync(),
          isEmpty,
          reason: 'временные файлы предпросмотра не удалены',
        );
      }
      await h.dispose(tester);
    },
  );

  testWidgets('Безопасный просмотр EML: тема, текст и вложения', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1600));
    final h = (await tester.runAsync(_PreviewHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final eml = File(p.join(h.sandbox.path, 'letter.eml'));
    await tester.runAsync(() async {
      await eml.writeAsString(_buildEml(), flush: true);
    });

    await tester.pumpWidget(h.app(SafePreviewScreen(initialFile: eml.path)));
    await _waitForText(tester, 'Привет из EML');

    expect(_hasText('Письмо EML'), isTrue);
    expect(_hasText('Тестовое письмо'), isTrue);
    expect(_hasText('Вложения (1)'), isTrue);
    expect(_hasText('file.txt'), isTrue);
    expect(
      find.textContaining('Вложения показаны только списком'),
      findsOneWidget,
    );
    expect(find.textContaining('Привет из EML'), findsWidgets);
    await h.dispose(tester);
  });

  testWidgets('Безопасный просмотр PDF: страницы из PdfEngine и подписи', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 1600));
    final h = (await tester.runAsync(_PreviewHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final pdf = File(p.join(h.sandbox.path, 'doc.pdf'));
    await tester.runAsync(() async {
      await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);
    });

    await tester.pumpWidget(h.app(SafePreviewScreen(initialFile: pdf.path)));
    await _waitForText(tester, 'Страница 1');
    await _waitForText(tester, 'Страница 2');

    expect(find.text('Страница 1'), findsOneWidget);
    expect(find.text('Страница 2'), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(2));
    expect(_hasText('PDF-документ'), isTrue);
    expect(_hasText('Показано страниц: 2 из 2'), isTrue);
    expect(
      find.text(
        'Безопасный просмотр: макросы, скрипты, внешние ссылки и сеть не выполняются',
      ),
      findsOneWidget,
    );
    expect(
      h.pdfEngine.calls
          .where((call) => call['operation'] == 'renderPage')
          .length,
      2,
    );
    await h.dispose(tester);
  });

  testWidgets(
    'Безопасный просмотр: ошибки файла, «Повторить» и повторный выбор',
    (tester) async {
      _setSurface(tester, const Size(430, 1600));
      final h = (await tester.runAsync(_PreviewHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      // 1. Несуществующий файл: ошибка + «Повторить»; после создания файла
      // повтор открывает документ.
      final letter = File(p.join(h.sandbox.path, 'letter.eml'));
      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: letter.path)),
      );
      await _waitForText(tester, 'Файл не найден: letter.eml');
      expect(find.text('Не удалось открыть файл'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
      await tester.runAsync(() async {
        await letter.writeAsString(_buildEml(), flush: true);
      });
      await _tapAsync(tester, find.text('Повторить'));
      await _waitForText(tester, 'Привет из EML');
      expect(find.text('Повторить'), findsNothing);

      // 2. Пустой файл — понятная ошибка.
      final empty = File(p.join(h.sandbox.path, 'empty.eml'));
      await tester.runAsync(() async {
        await empty.writeAsBytes(const <int>[], flush: true);
      });
      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: empty.path)),
      );
      await _waitForText(tester, 'Файл пуст: empty.eml');
      expect(find.text('Повторить'), findsOneWidget);

      // 3. Неподдерживаемый формат.
      final txt = File(p.join(h.sandbox.path, 'note.txt'));
      await tester.runAsync(() async {
        await txt.writeAsString('просто текст', flush: true);
      });
      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: txt.path)),
      );
      await _waitForText(tester, 'не поддерживается безопасным просмотром');
      expect(find.text('Повторить'), findsOneWidget);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'Безопасный просмотр XLSX, ODT и RTF: извлечённый текст и подписи видов',
    (tester) async {
      _setSurface(tester, const Size(800, 1600));
      final h = (await tester.runAsync(_PreviewHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final l10n = const AppLocalizations(Locale('ru'));

      final xlsx = File(p.join(h.sandbox.path, 'report.xlsx'));
      final odt = File(p.join(h.sandbox.path, 'doc.odt'));
      final rtf = File(p.join(h.sandbox.path, 'letter.rtf'));
      await tester.runAsync(() async {
        await xlsx.writeAsBytes(_buildXlsx(), flush: true);
        await odt.writeAsBytes(_buildOdt(), flush: true);
        await rtf.writeAsBytes(_buildRtf(), flush: true);
      });

      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: xlsx.path)),
      );
      await _waitForText(tester, 'Хлеб');
      expect(_hasText(l10n.tr('preview.kind.xlsx')), isTrue);
      expect(_hasText('42'), isTrue);

      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: odt.path)),
      );
      await _waitForText(tester, 'Текст из ODT-документа');
      expect(_hasText(l10n.tr('preview.kind.odf')), isTrue);

      await tester.pumpWidget(
        h.app(SafePreviewScreen(key: UniqueKey(), initialFile: rtf.path)),
      );
      await _waitForText(tester, 'Привет из RTF');
      expect(_hasText(l10n.tr('preview.kind.rtf')), isTrue);
      await h.dispose(tester);
    },
  );

  testWidgets('Безопасный просмотр EPUB и ошибки повреждённых XLSX/ODT/RTF', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 1600));
    final h = (await tester.runAsync(_PreviewHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final l10n = const AppLocalizations(Locale('ru'));

    final epub = File(p.join(h.sandbox.path, 'book.epub'));
    final badXlsx = File(p.join(h.sandbox.path, 'broken.xlsx'));
    await tester.runAsync(() async {
      await epub.writeAsBytes(_buildEpub(), flush: true);
      await badXlsx.writeAsString('это не архив', flush: true);
    });

    await tester.pumpWidget(
      h.app(SafePreviewScreen(key: UniqueKey(), initialFile: epub.path)),
    );
    await _waitForText(tester, 'Текст главы EPUB.');
    expect(_hasText(l10n.tr('preview.kind.epub')), isTrue);
    expect(_hasText('Книга EPUB'), isTrue);
    expect(_hasText('alert'), isFalse);

    await tester.pumpWidget(
      h.app(SafePreviewScreen(key: UniqueKey(), initialFile: badXlsx.path)),
    );
    await _waitForText(tester, 'Недопустимый XLSX');
    expect(find.text('Повторить'), findsOneWidget);
    await h.dispose(tester);
  });

  testWidgets(
    'Хаб инструментов: карточка «Безопасный просмотр» открывает экран',
    (tester) async {
      _setSurface(tester, const Size(430, 1600));
      final h = (await tester.runAsync(_PreviewHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      await tester.pumpWidget(h.app(const Scaffold(body: ToolsHomeScreen())));
      await tester.pumpAndSettle();
      expect(find.text('Безопасный просмотр'), findsOneWidget);
      final card = find.text('Безопасный просмотр');
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();

      expect(find.byType(SafePreviewScreen), findsOneWidget);
      expect(find.text('Файл не выбран'), findsOneWidget);
      expect(find.text('Выбрать файл'), findsOneWidget);
      await h.dispose(tester);
    },
  );
}
