import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/preview/safe_preview_service.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:path/path.dart' as p;

import '../support/fake_pdf_engine.dart';
import 'mail_msg_parser_test.dart' as msg_fixtures;

const List<int> _pngSignature = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

class _ThrowingPdfEngine extends FakePdfEngine {
  _ThrowingPdfEngine({super.pageCount});

  @override
  Future<File> renderPage(
    File source,
    int pageIndex,
    File targetPng, {
    int dpi = 96,
    String? password,
    CancellationToken? cancel,
  }) async {
    throw const EngineException('Тестовый сбой рендера.');
  }
}

class _CancellingPdfEngine extends FakePdfEngine {
  _CancellingPdfEngine(this.token, {super.pageCount});

  final CancellationToken token;

  @override
  Future<File> renderPage(
    File source,
    int pageIndex,
    File targetPng, {
    int dpi = 96,
    String? password,
    CancellationToken? cancel,
  }) async {
    final result = await super.renderPage(
      source,
      pageIndex,
      targetPng,
      dpi: dpi,
      password: password,
      cancel: cancel,
    );
    token.cancel('остановлено тестом');
    return result;
  }
}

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
  Map<String, List<int>> extra = const <String, List<int>>{},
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
  for (final entry in extra.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

String _encodedWord(String value) =>
    '=?UTF-8?B?${base64.encode(utf8.encode(value))}?=';

String _buildHtmlEml() {
  final html =
      '<html><body><p>Привет из HTML</p>'
      '<script>alert("вредный скрипт")</script>'
      '<p>Вторая строка</p></body></html>';
  final attachmentBytes = utf8.encode('%PDF-1.4 тестовое вложение');
  return 'From: Иван Петров <ivan@example.ru>\r\n'
      'To: Мария Сидорова <maria@example.ru>\r\n'
      'Cc: Пётр Козлов <petr@example.ru>\r\n'
      'Date: Sun, 27 Dec 2026 10:15:00 +0300\r\n'
      'Subject: ${_encodedWord('Письмо с HTML')}\r\n'
      'MIME-Version: 1.0\r\n'
      'Content-Type: multipart/mixed; boundary="mix-boundary"\r\n'
      '\r\n'
      '--mix-boundary\r\n'
      'Content-Type: text/html; charset=UTF-8\r\n'
      'Content-Transfer-Encoding: base64\r\n'
      '\r\n'
      '${base64.encode(utf8.encode(html))}\r\n'
      '--mix-boundary\r\n'
      'Content-Type: application/pdf; name="${_encodedWord('отчёт.pdf')}"\r\n'
      'Content-Disposition: attachment; '
      'filename="${_encodedWord('отчёт.pdf')}"\r\n'
      'Content-Transfer-Encoding: base64\r\n'
      '\r\n'
      '${base64.encode(attachmentBytes)}\r\n'
      '--mix-boundary--\r\n';
}

void main() {
  group('PDF', () {
    test('рендерит страницы в PNG, чистит временный каталог', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final workDir = Directory(p.join(temp.path, 'work'));
      await workDir.create();
      final pdf = File(p.join(temp.path, 'doc.pdf'));
      await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);

      final engine = FakePdfEngine(pageCount: 3);
      final doc = await SafePreviewService.open(
        pdf,
        pdfEngine: engine,
        maxPdfPages: 5,
        dpi: 72,
        workDir: workDir,
      );

      expect(doc.kind, SafePreviewKind.pdf);
      expect(doc.sourceName, 'doc.pdf');
      expect(doc.title, 'doc.pdf');
      expect(doc.text, isNull);
      expect(doc.pageImages, hasLength(3));
      for (final bytes in doc.pageImages) {
        expect(bytes.sublist(0, 8), _pngSignature);
      }
      expect(doc.pageCount, 3);
      expect(doc.renderedPages, 3);
      expect(doc.warnings, isEmpty);
      expect(doc.attachments, isEmpty);
      expect(doc.attachmentSizes, isEmpty);
      final renderCalls = engine.calls
          .where((call) => call['operation'] == 'renderPage')
          .toList(growable: false);
      expect(renderCalls, hasLength(3));
      expect(
        renderCalls.map((call) => call['pageIndex']).toList(growable: false),
        <int>[0, 1, 2],
      );
      expect(
        renderCalls.map((call) => call['dpi']).toList(growable: false),
        <int>[72, 72, 72],
      );
      expect(await workDir.list().toList(), isEmpty);
    });

    test('лимит maxPdfPages и предупреждение о неполном показе', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final workDir = Directory(p.join(temp.path, 'work'));
      await workDir.create();
      final pdf = File(p.join(temp.path, 'doc.pdf'));
      await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);

      final engine = FakePdfEngine(pageCount: 3);
      final doc = await SafePreviewService.open(
        pdf,
        pdfEngine: engine,
        maxPdfPages: 2,
        workDir: workDir,
      );

      expect(doc.pageImages, hasLength(2));
      expect(doc.pageCount, 3);
      expect(doc.renderedPages, 2);
      expect(doc.warnings, hasLength(1));
      expect(doc.warnings.single, contains('2'));
      expect(doc.warnings.single, contains('3'));
      expect(doc.warnings.single, contains('Показаны первые'));
      expect(await workDir.list().toList(), isEmpty);
    });

    test(
      'ошибка рендера оборачивается в SafePreviewException и чистит temp',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'omniforge_preview_test_',
        );
        addTearDown(() async {
          if (await temp.exists()) await temp.delete(recursive: true);
        });
        final workDir = Directory(p.join(temp.path, 'work'));
        await workDir.create();
        final pdf = File(p.join(temp.path, 'doc.pdf'));
        await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);

        await expectLater(
          SafePreviewService.open(
            pdf,
            pdfEngine: _ThrowingPdfEngine(pageCount: 2),
            workDir: workDir,
          ),
          throwsA(
            isA<SafePreviewException>().having(
              (error) => error.message,
              'message',
              contains('страницу 1'),
            ),
          ),
        );
        expect(await workDir.list().toList(), isEmpty);
      },
    );

    test('отмена между страницами: CancelledException и чистый temp', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final workDir = Directory(p.join(temp.path, 'work'));
      await workDir.create();
      final pdf = File(p.join(temp.path, 'doc.pdf'));
      await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);

      final token = CancellationToken();
      final engine = _CancellingPdfEngine(token, pageCount: 3);
      await expectLater(
        SafePreviewService.open(
          pdf,
          pdfEngine: engine,
          cancel: token,
          workDir: workDir,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(await workDir.list().toList(), isEmpty);
    });

    test('движок не установлен → понятная ошибка', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final pdf = File(p.join(temp.path, 'doc.pdf'));
      await pdf.writeAsString('%PDF-1.7\nтестовый файл', flush: true);

      await expectLater(
        SafePreviewService.open(
          pdf,
          pdfEngine: FakePdfEngine(installed: false),
        ),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('не установлен'),
          ),
        ),
      );
    });
  });

  group('DOCX', () {
    test('извлекает абзацы, табы, переносы и таблицы', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final body =
          '<w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="720"/></w:tabs>'
          '</w:pPr><w:r><w:t>Привет, мир!</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>Вторая </w:t></w:r><w:r><w:t>строка</w:t></w:r>'
          '<w:r><w:tab/><w:t>таб</w:t><w:br/><w:t>перенос</w:t></w:r></w:p>'
          '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr>'
          '<w:tr>'
          '<w:tc><w:tcPr><w:tcW w:w="100" w:type="dxa"/></w:tcPr>'
          '<w:p><w:r><w:t>Ячейка 1</w:t></w:r></w:p></w:tc>'
          '<w:tc><w:p><w:r><w:t>Ячейка 2</w:t></w:r></w:p></w:tc>'
          '</w:tr>'
          '<w:tr>'
          '<w:tc><w:p><w:r><w:t>Ячейка 3</w:t></w:r></w:p></w:tc>'
          '<w:tc><w:p><w:r><w:t>Ячейка 4</w:t></w:r></w:p></w:tc>'
          '</w:tr></w:tbl>';
      final file = File(p.join(temp.path, 'документ.docx'));
      await file.writeAsBytes(
        _buildDocx(documentXml: _docxXml(body)),
        flush: true,
      );

      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.docx);
      expect(doc.sourceName, 'документ.docx');
      expect(doc.title, 'документ.docx');
      final text = doc.text!;
      expect(text, contains('Привет, мир!'));
      expect(text, contains('Вторая строка'));
      expect(text, contains('\t'));
      expect(text, contains('таб'));
      expect(text, contains('перенос'));
      expect(text, contains('Ячейка 1 | Ячейка 2'));
      expect(text, contains('Ячейка 3 | Ячейка 4'));
      expect(doc.warnings, isEmpty);
      expect(doc.attachments, isEmpty);
      expect(doc.pageImages, isEmpty);
    });

    test('предупреждения о макросах и внешних ссылках', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final body = '<w:p><w:r><w:t>Текст документа</w:t></w:r></w:p>';
      final file = File(p.join(temp.path, 'macros.docx'));
      await file.writeAsBytes(
        _buildDocx(
          documentXml: _docxXml(body),
          macros: true,
          externalLinks: true,
        ),
        flush: true,
      );

      final doc = await SafePreviewService.open(file);
      expect(doc.text, contains('Текст документа'));
      expect(
        doc.warnings.any((warning) => warning.contains('макросы')),
        isTrue,
      );
      expect(
        doc.warnings.any((warning) => warning.contains('не выполняются')),
        isTrue,
      );
      expect(
        doc.warnings.any((warning) => warning.contains('внешние ссылки')),
        isTrue,
      );
      expect(
        doc.warnings.any((warning) => warning.contains('не открываются')),
        isTrue,
      );
    });

    test(
      'пустой document.xml даёт предупреждение «Текст не извлечён»',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'omniforge_preview_test_',
        );
        addTearDown(() async {
          if (await temp.exists()) await temp.delete(recursive: true);
        });
        final file = File(p.join(temp.path, 'empty.docx'));
        await file.writeAsBytes(
          _buildDocx(
            documentXml: _docxXml('<w:p><w:r><w:t>   </w:t></w:r></w:p>'),
          ),
          flush: true,
        );
        final doc = await SafePreviewService.open(file);
        expect(doc.text, isEmpty);
        expect(doc.warnings, contains('Текст не извлечён.'));
      },
    );

    test('битый ZIP, отсутствие document.xml и битый XML', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });

      final brokenZip = File(p.join(temp.path, 'broken.docx'));
      await brokenZip.writeAsString('это не zip-архив', flush: true);
      await expectLater(
        SafePreviewService.open(brokenZip),
        throwsA(isA<SafePreviewException>()),
      );

      final archive = Archive()
        ..add(ArchiveFile.string('[Content_Types].xml', '<Types/>'));
      final withoutDocument = File(p.join(temp.path, 'nodoc.docx'));
      await withoutDocument.writeAsBytes(
        ZipEncoder().encodeBytes(archive),
        flush: true,
      );
      await expectLater(
        SafePreviewService.open(withoutDocument),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('word/document.xml'),
          ),
        ),
      );

      final brokenXml = File(p.join(temp.path, 'broken_xml.docx'));
      await brokenXml.writeAsBytes(
        _buildDocx(documentXml: '<w:document><w:body><w:p>'),
        flush: true,
      );
      await expectLater(
        SafePreviewService.open(brokenXml),
        throwsA(isA<SafePreviewException>()),
      );
    });
  });

  group('EML и MSG', () {
    test(
      'EML: HTML переводится в текст, вложения только метаданными',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'omniforge_preview_test_',
        );
        addTearDown(() async {
          if (await temp.exists()) await temp.delete(recursive: true);
        });
        final file = File(p.join(temp.path, 'letter.eml'));
        await file.writeAsString(_buildHtmlEml(), flush: true);

        final doc = await SafePreviewService.open(file);
        expect(doc.kind, SafePreviewKind.eml);
        expect(doc.sourceName, 'letter.eml');
        expect(doc.title, 'Письмо с HTML');
        final text = doc.text!;
        expect(text, contains('От: Иван Петров <ivan@example.ru>'));
        expect(text, contains('Кому: Мария Сидорова <maria@example.ru>'));
        expect(text, contains('Копия: Пётр Козлов <petr@example.ru>'));
        expect(text, contains('Тема: Письмо с HTML'));
        expect(text, contains('Привет из HTML'));
        expect(text, contains('Вторая строка'));
        expect(text, isNot(contains('alert')));
        expect(text, isNot(contains('вредный скрипт')));
        expect(doc.attachments, <String>['отчёт.pdf']);
        expect(doc.attachmentSizes, hasLength(1));
        expect(
          doc.attachmentSizes.single,
          utf8.encode('%PDF-1.4 тестовое вложение').length,
        );
        expect(doc.warnings.any((warning) => warning.contains('HTML')), isTrue);
        expect(
          doc.warnings.any(
            (warning) => warning.contains('скрипты не выполняются'),
          ),
          isTrue,
        );
      },
    );

    test('EML: обычное текстовое письмо без предупреждений', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final file = File(p.join(temp.path, 'plain.eml'));
      await file.writeAsString(
        'From: Иван <ivan@example.ru>\r\n'
        'To: Мария <maria@example.ru>\r\n'
        'Subject: Простое письмо\r\n'
        'Content-Type: text/plain; charset=UTF-8\r\n'
        '\r\n'
        'Привет!\r\n'
        'Это обычное письмо.\r\n',
        flush: true,
      );

      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.eml);
      expect(doc.title, 'Простое письмо');
      final text = doc.text!;
      expect(text, contains('От: Иван <ivan@example.ru>'));
      expect(text, contains('Тема: Простое письмо'));
      expect(text, contains('Привет!\nЭто обычное письмо.'));
      expect(doc.warnings, isEmpty);
      expect(doc.attachments, isEmpty);
      expect(doc.attachmentSizes, isEmpty);
    });

    test('MSG: синтетический CFB разбирается в текст и вложения', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final file = File(p.join(temp.path, 'letter.msg'));
      await file.writeAsBytes(msg_fixtures.buildSyntheticMsg(), flush: true);

      final doc = await SafePreviewService.open(file);
      expect(doc.kind, SafePreviewKind.msg);
      expect(doc.sourceName, 'letter.msg');
      expect(doc.title, 'Отчёт за декабрь');
      final text = doc.text!;
      expect(text, contains('От: Иван Петров <ivan@example.ru>'));
      expect(text, contains('Тема: Отчёт за декабрь'));
      expect(text, contains('Здравствуйте!'));
      expect(doc.attachments, contains('Отчёт.pdf'));
      expect(doc.attachments, contains('заметка.txt'));
      expect(doc.attachmentSizes, contains(5000));
      expect(doc.warnings.any((warning) => warning.contains('HTML')), isTrue);
      expect(
        doc.warnings.any(
          (warning) => warning.contains('скрипты не выполняются'),
        ),
        isTrue,
      );
    });

    test('битые EML и MSG дают SafePreviewException', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final brokenEml = File(p.join(temp.path, 'broken.eml'));
      await brokenEml.writeAsString('   \r\n', flush: true);
      await expectLater(
        SafePreviewService.open(brokenEml),
        throwsA(isA<SafePreviewException>()),
      );
      final brokenMsg = File(p.join(temp.path, 'broken.msg'));
      await brokenMsg.writeAsBytes(<int>[1, 2, 3, 4], flush: true);
      await expectLater(
        SafePreviewService.open(brokenMsg),
        throwsA(isA<SafePreviewException>()),
      );
    });
  });

  group('Валидация входа', () {
    test('отсутствие, пустой файл, каталог, формат и размер', () async {
      final temp = await Directory.systemTemp.createTemp(
        'omniforge_preview_test_',
      );
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });

      await expectLater(
        SafePreviewService.open(File(p.join(temp.path, 'missing.pdf'))),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('не найден'),
          ),
        ),
      );

      final empty = File(p.join(temp.path, 'empty.pdf'));
      await empty.writeAsBytes(const <int>[], flush: true);
      await expectLater(
        SafePreviewService.open(empty),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('пуст'),
          ),
        ),
      );

      final directory = Directory(p.join(temp.path, 'folder.pdf'));
      await directory.create();
      await expectLater(
        SafePreviewService.open(File(directory.path)),
        throwsA(isA<SafePreviewException>()),
      );

      final unsupported = File(p.join(temp.path, 'note.txt'));
      await unsupported.writeAsString('текст', flush: true);
      await expectLater(
        SafePreviewService.open(unsupported),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('не поддерживается безопасным просмотром'),
          ),
        ),
      );

      final big = File(p.join(temp.path, 'big.pdf'));
      await big.writeAsBytes(List<int>.filled(64, 0x20), flush: true);
      await expectLater(
        SafePreviewService.open(big, pdfEngine: FakePdfEngine(), maxBytes: 16),
        throwsA(
          isA<SafePreviewException>().having(
            (error) => error.message,
            'message',
            contains('слишком большой'),
          ),
        ),
      );

      final pdf = File(p.join(temp.path, 'doc.pdf'));
      await pdf.writeAsString('%PDF-1.7', flush: true);
      await expectLater(
        SafePreviewService.open(
          pdf,
          pdfEngine: FakePdfEngine(),
          maxPdfPages: 0,
        ),
        throwsA(isA<SafePreviewException>()),
      );
    });
  });
}
