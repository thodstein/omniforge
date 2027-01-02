import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/markdown/markdown_converter.dart';
import 'package:omniforge/core/markdown/odf_reader.dart';
import 'package:omniforge/core/markdown/rtf_reader.dart';
import 'package:omniforge/core/preview/safe_preview_service.dart';
import 'package:path/path.dart' as p;

Uint8List _zip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _textEntry(String value) => Uint8List.fromList(utf8.encode(value));

Uint8List _buildXlsx() {
  return MarkdownConverter.toXlsx(
    '# Отчёт\n\n'
    '| Товар | Цена |\n'
    '| --- | --- |\n'
    '| Хлеб | 42 |\n',
  );
}

Uint8List _buildPptx() {
  return MarkdownConverter.toPptx('# Первый слайд\n\n- Пункт A\n');
}

const String _odtContent = '''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content
 xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"
 office:version="1.3">
 <office:body><office:text>
   <text:h text:outline-level="1">Заголовок ODT</text:h>
   <text:p>Первый <text:span>абзац</text:span>.<text:s text:c="2"/>Пробел<text:line-break/>Перенос</text:p>
   <text:list><text:list-item><text:p>Пункт списка</text:p></text:list-item></text:list>
   <table:table>
     <table:table-row>
       <table:table-cell><text:p>Ячейка A</text:p></table:table-cell>
       <table:table-cell><text:p>Ячейка B</text:p></table:table-cell>
     </table:table-row>
   </table:table>
 </office:text></office:body>
</office:document-content>''';

const String _odsContent = '''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content
 xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"
 office:version="1.3">
 <office:body><office:spreadsheet>
   <table:table table:name="Отчёт">
     <table:table-row>
       <table:table-cell><text:p>Товар</text:p></table:table-cell>
       <table:table-cell><text:p>Цена</text:p></table:table-cell>
     </table:table-row>
     <table:table-row>
       <table:table-cell><text:p>Хлеб</text:p></table:table-cell>
       <table:table-cell office:value-type="float" office:value="42"><text:p>42</text:p></table:table-cell>
     </table:table-row>
   </table:table>
 </office:spreadsheet></office:body>
</office:document-content>''';

const String _odpContent = '''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content
 xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"
 xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0"
 office:version="1.3">
 <office:body><office:presentation>
   <draw:page draw:name="page1">
     <draw:frame><draw:text-box>
       <text:p>Заголовок слайда</text:p>
       <text:p>Тезис первый</text:p>
     </draw:text-box></draw:frame>
   </draw:page>
   <draw:page draw:name="page2">
     <draw:frame><draw:text-box>
       <text:list><text:list-item><text:p>Пункт</text:p></text:list-item></text:list>
     </draw:text-box></draw:frame>
   </draw:page>
 </office:presentation></office:body>
</office:document-content>''';

/// RTF с кириллицей в hex CP1251, \uN, \par/\line и \tab.
Uint8List _buildRtf() {
  final source =
      r"{\rtf1\ansi\ansicpg1251\deff0"
      r"{\fonttbl{\f0\fnil Times New Roman;}}"
      r"\pard "
      r"\'cf\'f0\'e8\'e2\'e5\'f2"
      r"\par "
      r"\'ec\'e8\'f0"
      r"\line "
      r"\u1055?\u1091?\u1085?\u1082?\u1090?"
      r"\tab "
      r"\b Bold\b0"
      r"\par}";
  return Uint8List.fromList(latin1.encode(source));
}

const String _epubContainer = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

const String _epubOpf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Тестовая книга</dc:title>
    <dc:creator>Иван Автор</dc:creator>
    <dc:language>ru</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="text/chapter1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/chapter2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>''';

const String _epubChapter1 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Глава 1</title></head>
  <body>
    <h1>Заголовок главы</h1>
    <p>Текст <strong>первой</strong> главы.</p>
    <script>alert("bad")</script>
  </body>
</html>''';

const String _epubChapter2 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body><p>Вторая глава и <em>курсив</em>.</p></body>
</html>''';

Uint8List _buildEpub() {
  return _zip(<String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': _textEntry(_epubContainer),
    'OEBPS/content.opf': _textEntry(_epubOpf),
    'OEBPS/text/chapter1.xhtml': _textEntry(_epubChapter1),
    'OEBPS/text/chapter2.xhtml': _textEntry(_epubChapter2),
  });
}

void main() {
  group('OdfToMarkdown', () {
    test('ODT: заголовки, абзацы, списки и таблицы', () async {
      final bytes = _zip(<String, List<int>>{
        'mimetype': utf8.encode('application/vnd.oasis.opendocument.text'),
        'content.xml': _textEntry(_odtContent),
      });
      final text = await OdfToMarkdown.convert(bytes);
      expect(text, contains('# Заголовок ODT'));
      expect(text, contains('Первый абзац. Пробел'));
      expect(text, contains('Перенос'));
      expect(text, contains('- Пункт списка'));
      expect(text, contains('Ячейка A | Ячейка B'));
    });

    test('ODS: листы и строки таблицы', () async {
      final bytes = _zip(<String, List<int>>{
        'content.xml': _textEntry(_odsContent),
      });
      final text = await OdfToMarkdown.convert(bytes);
      expect(text, contains('## Отчёт'));
      expect(text, contains('Товар | Цена'));
      expect(text, contains('Хлеб | 42'));
    });

    test('ODP: слайды, списки и пропуск заметок', () async {
      final bytes = _zip(<String, List<int>>{
        'content.xml': _textEntry(_odpContent),
      });
      final text = await OdfToMarkdown.convert(bytes);
      expect(text, contains('## Слайд 1'));
      expect(text, contains('Заголовок слайда'));
      expect(text, contains('Тезис первый'));
      expect(text, contains('## Слайд 2'));
      expect(text, contains('- Пункт'));
    });

    test('ошибки: отсутствует content.xml и повреждённый XML', () async {
      final noContent = _zip(<String, List<int>>{
        'styles.xml': _textEntry('<office:document/>'),
      });
      await expectLater(
        OdfToMarkdown.convert(noContent),
        throwsA(
          isA<OdfReadException>().having(
            (error) => error.message,
            'message',
            contains('content.xml'),
          ),
        ),
      );

      final brokenXml = _zip(<String, List<int>>{
        'content.xml': _textEntry('<office:document-content><oops>'),
      });
      await expectLater(
        OdfToMarkdown.convert(brokenXml),
        throwsA(isA<OdfReadException>()),
      );

      await expectLater(
        OdfToMarkdown.convert(Uint8List.fromList(<int>[1, 2, 3])),
        throwsA(
          isA<OdfReadException>().having(
            (error) => error.message,
            'message',
            contains('Недопустимый ODF'),
          ),
        ),
      );
    });
  });

  group('RtfReader', () {
    test('кириллица CP1251, \\uN, \\par, \\line, \\tab', () {
      final text = RtfReader.convert(_buildRtf());
      expect(text, contains('Привет'));
      expect(text, contains('мир'));
      expect(text, contains('Пункт'));
      expect(text, contains('\t'));
      expect(text, contains('Bold'));
    });

    test('ошибки: пустой, не-RTF и слишком большой файл', () {
      expect(
        () => RtfReader.convert(const <int>[]),
        throwsA(
          isA<RtfReadException>().having(
            (error) => error.message,
            'message',
            contains('пуст'),
          ),
        ),
      );
      expect(
        () => RtfReader.convert(utf8.encode('просто текст')),
        throwsA(
          isA<RtfReadException>().having(
            (error) => error.message,
            'message',
            contains('не является корректным RTF'),
          ),
        ),
      );
      final huge = Uint8List(RtfReader.maxBytes + 1);
      huge.setRange(0, 5, latin1.encode(r'{\rtf'));
      expect(
        () => RtfReader.convert(huge),
        throwsA(
          isA<RtfReadException>().having(
            (error) => error.message,
            'message',
            contains('слишком большой'),
          ),
        ),
      );
    });
  });

  group('SafePreviewService: новые форматы', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_preview_readers_',
      );
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    Future<File> writeFile(String name, List<int> bytes) async {
      final file = File(p.join(sandbox.path, name));
      await file.writeAsBytes(bytes, flush: true);
      return file;
    }

    test('XLSX → таблицы листов', () async {
      final file = await writeFile('report.xlsx', _buildXlsx());
      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.xlsx);
      expect(doc.sourceName, 'report.xlsx');
      expect(doc.text, contains('| Товар | Цена |'));
      expect(doc.text, contains('| Хлеб | 42 |'));
      expect(doc.warnings, isEmpty);
    });

    test('PPTX → слайды', () async {
      final file = await writeFile('slides.pptx', _buildPptx());
      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.pptx);
      expect(doc.text, contains('## Первый слайд'));
      expect(doc.text, contains('Пункт A'));
    });

    test('ODT/ODS/ODP → ODF-текст', () async {
      final odt = await writeFile(
        'doc.odt',
        _zip(<String, List<int>>{'content.xml': _textEntry(_odtContent)}),
      );
      final odtDoc = await SafePreviewService.open(odt);
      expect(odtDoc.kind, SafePreviewKind.odf);
      expect(odtDoc.text, contains('Заголовок ODT'));

      final ods = await writeFile(
        'sheet.ods',
        _zip(<String, List<int>>{'content.xml': _textEntry(_odsContent)}),
      );
      final odsDoc = await SafePreviewService.open(ods);
      expect(odsDoc.kind, SafePreviewKind.odf);
      expect(odsDoc.text, contains('Хлеб | 42'));

      final odp = await writeFile(
        'show.odp',
        _zip(<String, List<int>>{'content.xml': _textEntry(_odpContent)}),
      );
      final odpDoc = await SafePreviewService.open(odp);
      expect(odpDoc.kind, SafePreviewKind.odf);
      expect(odpDoc.text, contains('Заголовок слайда'));
    });

    test('RTF → простой текст', () async {
      final file = await writeFile('letter.rtf', _buildRtf());
      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.rtf);
      expect(doc.text, contains('Привет'));
      expect(doc.text, contains('мир'));
    });

    test('EPUB → главы без скриптов', () async {
      final file = await writeFile('book.epub', _buildEpub());
      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.epub);
      expect(doc.title, 'Тестовая книга');
      expect(doc.text, contains('Заголовок главы'));
      expect(doc.text, contains('Текст первой главы.'));
      expect(doc.text, contains('Вторая глава и курсив.'));
      expect(doc.text, isNot(contains('alert')));
      expect(doc.text, isNot(contains('bad')));
    });

    test('повреждённые файлы: понятные русские ошибки', () async {
      final badXlsx = await writeFile('bad.xlsx', utf8.encode('это не архив'));
      await expectLater(
        SafePreviewService.open(badXlsx),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Недопустимый XLSX'),
          ),
        ),
      );

      final badPptx = await writeFile('bad.pptx', utf8.encode('это не архив'));
      await expectLater(
        SafePreviewService.open(badPptx),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Недопустимый PPTX'),
          ),
        ),
      );

      final badOdt = await writeFile('bad.odt', utf8.encode('это не архив'));
      await expectLater(
        SafePreviewService.open(badOdt),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Не удалось прочитать ODF'),
          ),
        ),
      );

      final badRtf = await writeFile('bad.rtf', utf8.encode('просто текст'));
      await expectLater(
        SafePreviewService.open(badRtf),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Не удалось прочитать RTF'),
          ),
        ),
      );

      final badEpub = await writeFile('bad.epub', utf8.encode('это не архив'));
      await expectLater(
        SafePreviewService.open(badEpub),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Недопустимый EPUB'),
          ),
        ),
      );
    });

    test('битый ZIP ODT (обрезанный content.xml) → ошибка', () async {
      final file = await writeFile(
        'broken.odt',
        _zip(<String, List<int>>{
          'content.xml': _textEntry('<office:document-content>'),
        }),
      );
      await expectLater(
        SafePreviewService.open(file),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('Повреждённый XML'),
          ),
        ),
      );
    });
  });
}
