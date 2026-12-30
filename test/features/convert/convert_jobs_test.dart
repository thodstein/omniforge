import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/data/text_encoding.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

import 'convert_job_harness.dart';

Uint8List _zipBytes(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _epubBytes() {
  const container =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>';
  const opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
      'unique-identifier="uid">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:title>Тестовая книга</dc:title>'
      '<dc:creator>Иван Автор</dc:creator>'
      '<dc:language>ru</dc:language></metadata>'
      '<manifest><item id="ch1" href="chapter1.xhtml" '
      'media-type="application/xhtml+xml"/></manifest>'
      '<spine><itemref idref="ch1"/></spine></package>';
  const chapter =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml">'
      '<head><title>Глава</title></head><body>'
      '<h1>Глава первая</h1><p>Текст <strong>книги</strong>.</p>'
      '</body></html>';
  return _zipBytes(<String, List<int>>{
    'mimetype': utf8.encode('application/epub+zip'),
    'META-INF/container.xml': utf8.encode(container),
    'OEBPS/content.opf': utf8.encode(opf),
    'OEBPS/chapter1.xhtml': utf8.encode(chapter),
  });
}

const String _fb2Xml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
    '<description><title-info><book-title>FB2 Книга</book-title>'
    '<author><first-name>Пётр</first-name><last-name>Писатель</last-name>'
    '</author><lang>ru</lang></title-info></description>'
    '<body><section><title><p>Глава FB2</p></title>'
    '<p>Текст FB2.</p></section></body></FictionBook>';

String _eml({
  required String bodyContentType,
  required String bodyText,
  List<({String filename, String content, String contentType})> attachments =
      const <({String filename, String content, String contentType})>[],
}) {
  final subjectB64 = base64.encode(utf8.encode('Отчёт'));
  if (attachments.isEmpty) {
    return 'From: Ivan <ivan@example.ru>\r\n'
        'To: Maria <maria@example.ru>\r\n'
        'Subject: =?UTF-8?B?$subjectB64?=\r\n'
        'Date: Mon, 27 Dec 2026 10:15:00 +0300\r\n'
        'Content-Type: $bodyContentType; charset=utf-8\r\n'
        '\r\n'
        '$bodyText\r\n';
  }
  final buffer = StringBuffer()
    ..write('From: Ivan <ivan@example.ru>\r\n')
    ..write('To: Maria <maria@example.ru>\r\n')
    ..write('Subject: =?UTF-8?B?$subjectB64?=\r\n')
    ..write('Date: Mon, 27 Dec 2026 10:15:00 +0300\r\n')
    ..write('MIME-Version: 1.0\r\n')
    ..write('Content-Type: multipart/mixed; boundary="MIX"\r\n')
    ..write('\r\n')
    ..write('--MIX\r\n')
    ..write('Content-Type: $bodyContentType; charset=utf-8\r\n')
    ..write('\r\n')
    ..write('$bodyText\r\n')
    ..write('--MIX\r\n');
  for (final attachment in attachments) {
    final encoded = base64.encode(utf8.encode(attachment.content));
    buffer
      ..write(
        'Content-Type: ${attachment.contentType}; '
        'name="${attachment.filename}"\r\n',
      )
      ..write(
        'Content-Disposition: attachment; '
        'filename="${attachment.filename}"\r\n',
      )
      ..write('Content-Transfer-Encoding: base64\r\n')
      ..write('\r\n')
      ..write('$encoded\r\n')
      ..write('--MIX\r\n');
  }
  buffer.write('--MIX--\r\n');
  return buffer.toString();
}

const String _vcfSample =
    'BEGIN:VCARD\r\n'
    'VERSION:3.0\r\n'
    'FN:Иванов Иван\r\n'
    'N:Иванов;Иван;Иванович;;\r\n'
    'ORG:ООО Ромашка\r\n'
    'TEL:+7 999 123-45-67\r\n'
    'EMAIL:ivan@example.ru\r\n'
    'END:VCARD\r\n';

const String _icsSample =
    'BEGIN:VCALENDAR\r\n'
    'VERSION:2.0\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:event-1@example.ru\r\n'
    'DTSTART:20261231T100000Z\r\n'
    'DTEND:20261231T110000Z\r\n'
    'SUMMARY:Новогодняя встреча\r\n'
    'LOCATION:Офис\r\n'
    'END:VEVENT\r\n'
    'END:VCALENDAR\r\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
    h = await ConvertJobHarness.create();
  });

  tearDown(() async {
    PdfFonts.resetCache();
    await h.dispose();
  });

  group('convert.file: данные и контакты', () {
    test('JSON → YAML: реальная конвертация, уникальные имена, неизменный исходник', () async {
      const jsonText = '{"name":"Иван","items":[1,2],"active":true}';
      final source = await h.writeText('data.json', jsonText);
      final original = await source.readAsBytes();

      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'data.yaml');
      final yamlText = await File(outputs.single).readAsString();
      final decoded = StructuredDataCodec.decode(
        utf8.encode(yamlText),
        StructuredFormat.yaml,
      );
      expect(decoded, <String, Object?>{
        'name': 'Иван',
        'items': <Object?>[1, 2],
        'active': true,
      });
      expect(await source.readAsBytes(), original);
      final metrics = jobMetrics(job);
      expect(metrics['input_format'], 'json');
      expect(metrics['output_format'], 'yaml');
      expect(metrics['converter'], 'data');
      expect(metrics['bytes'], await File(outputs.single).length());
      expect(job.bytesIn, original.length);
      expect(job.bytesOut, await File(outputs.single).length());

      final second = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'yaml',
      });
      expect(p.basename(jobOutputs(second).single), 'data_2.yaml');
      expect(await File(outputs.single).exists(), isTrue);
      expect(await File(jobOutputs(second).single).exists(), isTrue);
      h.expectTempCleaned();
    });

    test('CSV → XLSX и XLSX → CSV/JSON: листы, allSheets, outputDir', () async {
      final csv = await h.writeText(
        'table.csv',
        'Имя,Сумма\r\nИван,10\r\nПётр,20\r\n',
      );
      final csvBytes = await csv.readAsBytes();
      final toXlsx = await h.runJob('convert.file', <String, Object?>{
        'source': csv.path,
        'targetFormat': 'xlsx',
      });
      final xlsxPath = jobOutputs(toXlsx).single;
      expect(p.basename(xlsxPath), 'table.xlsx');
      final workbook = XlsxReader.read(await File(xlsxPath).readAsBytes());
      expect(workbook.sheets, hasLength(1));
      expect(workbook.sheets.single.name, 'Sheet1');
      expect(workbook.sheets.single.rows, <List<Object?>>[
        <Object?>['Имя', 'Сумма'],
        <Object?>['Иван', '10'],
        <Object?>['Пётр', '20'],
      ]);
      expect(await csv.readAsBytes(), csvBytes);
      expect(jobMetrics(toXlsx)['converter'], 'data');

      final multi = await h.writeFile(
        'book.xlsx',
        XlsxWriter.write(
          sheets: <XlsxSheet>[
            XlsxSheet(
              name: 'Первый',
              rows: <List<Object?>>[
                <Object?>['Ключ', 'Значение'],
                <Object?>['А', 1],
              ],
            ),
            XlsxSheet(
              name: 'Второй',
              rows: <List<Object?>>[
                <Object?>['Ключ', 'Значение'],
                <Object?>['Б', 2],
              ],
            ),
          ],
        ),
      );
      final outDir = p.join(h.inputDir.path, 'out');
      final toJson = await h.runJob('convert.file', <String, Object?>{
        'source': multi.path,
        'targetFormat': 'json',
        'outputDir': outDir,
        'allSheets': true,
      });
      final jsonPath = jobOutputs(toJson).single;
      expect(p.dirname(jsonPath), outDir);
      expect(p.basename(jsonPath), 'book.json');
      final json = jsonDecode(await File(jsonPath).readAsString()) as Map;
      expect(json.keys, containsAll(<String>['Первый', 'Второй']));
      final secondSheet = json['Второй'] as List;
      expect((secondSheet.first as Map)['Ключ'], 'Б');

      final toCsv = await h.runJob('convert.file', <String, Object?>{
        'source': multi.path,
        'targetFormat': 'csv',
        'sheetName': 'Второй',
      });
      final csvOut = jobOutputs(toCsv).single;
      expect(p.basename(csvOut), 'book.csv');
      final csvOutBytes = await File(csvOut).readAsBytes();
      expect(csvOutBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final csvOutText = utf8.decode(csvOutBytes.sublist(3));
      expect(csvOutText, contains('Ключ,Значение'));
      expect(csvOutText, contains('Б,2'));
      expect(csvOutText, isNot(contains('А,1')));
      final badSheet = await h.runJob('convert.file', <String, Object?>{
        'source': multi.path,
        'targetFormat': 'csv',
        'sheetName': 'Нет такого',
      }, expectDone: false);
      expect(badSheet.status, JobStatus.failed);
      expect(badSheet.error ?? '', contains('Нет такого'));
      h.expectTempCleaned();
    });

    test('VCF/ICS → CSV и XLSX: реальные парсеры и BOM', () async {
      final vcf = await h.writeText('contacts.vcf', _vcfSample);
      final vcfCsv = await h.runJob('convert.file', <String, Object?>{
        'source': vcf.path,
        'targetFormat': 'csv',
      });
      final vcfCsvPath = jobOutputs(vcfCsv).single;
      expect(p.basename(vcfCsvPath), 'contacts.csv');
      final csvBytes = await File(vcfCsvPath).readAsBytes();
      expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final csvText = utf8.decode(csvBytes.sublist(3));
      expect(csvText, contains('ФИО'));
      expect(csvText, contains('Иванов Иван'));
      expect(jobMetrics(vcfCsv)['converter'], 'vcard');

      final vcfXlsx = await h.runJob('convert.file', <String, Object?>{
        'source': vcf.path,
        'targetFormat': 'xlsx',
      });
      final vcfXlsxPath = jobOutputs(vcfXlsx).single;
      expect(p.basename(vcfXlsxPath), 'contacts.xlsx');
      final contactsBook = XlsxReader.read(
        await File(vcfXlsxPath).readAsBytes(),
      );
      expect(contactsBook.sheets.single.name, 'Контакты');
      expect(contactsBook.sheets.single.rows.first.first, 'ФИО');
      expect(contactsBook.sheets.single.rows[1], contains('Иванов Иван'));

      final ics = await h.writeText('calendar.ics', _icsSample);
      final icsCsv = await h.runJob('convert.file', <String, Object?>{
        'source': ics.path,
        'targetFormat': 'csv',
      });
      final icsCsvPath = jobOutputs(icsCsv).single;
      expect(p.basename(icsCsvPath), 'calendar.csv');
      final icsText = utf8.decode(
        (await File(icsCsvPath).readAsBytes()).sublist(3),
      );
      expect(icsText, contains('Тема'));
      expect(icsText, contains('Новогодняя встреча'));
      expect(jobMetrics(icsCsv)['converter'], 'ics');

      final icsXlsx = await h.runJob('convert.file', <String, Object?>{
        'source': ics.path,
        'targetFormat': 'xlsx',
      });
      final eventsBook = XlsxReader.read(
        await File(jobOutputs(icsXlsx).single).readAsBytes(),
      );
      expect(eventsBook.sheets.single.name, 'События');
      expect(eventsBook.sheets.single.rows.first.first, 'Тема');
      h.expectTempCleaned();
    });
  });

  group('convert.file: книги', () {
    test('EPUB → Markdown/PDF, FB2 → TXT с настоящими ридерами', () async {
      final epub = await h.writeFile('book.epub', _epubBytes());
      final epubBytes = await epub.readAsBytes();
      final toMd = await h.runJob('convert.file', <String, Object?>{
        'source': epub.path,
        'targetFormat': 'md',
      });
      final mdPath = jobOutputs(toMd).single;
      expect(p.basename(mdPath), 'book.md');
      final markdown = await File(mdPath).readAsString();
      expect(markdown, contains('# Тестовая книга'));
      expect(markdown, contains('Иван Автор'));
      expect(markdown, contains('Текст **книги**.'));
      expect(jobMetrics(toMd)['converter'], 'book');
      expect(await epub.readAsBytes(), epubBytes);

      final toPdf = await h.runJob('convert.file', <String, Object?>{
        'source': epub.path,
        'targetFormat': 'pdf',
      });
      final pdfPath = jobOutputs(toPdf).single;
      expect(p.basename(pdfPath), 'book.pdf');
      final pdfBytes = await File(pdfPath).readAsBytes();
      expect(String.fromCharCodes(pdfBytes.sublist(0, 5)), '%PDF-');
      expect(jobMetrics(toPdf)['output_format'], 'pdf');

      final fb2 = await h.writeText('story.fb2', _fb2Xml);
      final toTxt = await h.runJob('convert.file', <String, Object?>{
        'source': fb2.path,
        'targetFormat': 'txt',
      });
      final txtPath = jobOutputs(toTxt).single;
      expect(p.basename(txtPath), 'story.txt');
      final text = await File(txtPath).readAsString();
      expect(text, contains('FB2 Книга'));
      expect(text, contains('Пётр Писатель'));
      expect(text, contains('Текст FB2.'));
      h.expectTempCleaned();
    });

    test(
      'битый EPUB: BookFormatException → EngineException, статус failed',
      () async {
        final broken = await h.writeText('broken.epub', 'не архив');
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': broken.path,
          'targetFormat': 'md',
        }, expectDone: false);
        expect(job.status, JobStatus.failed);
        expect(job.error ?? '', contains('EPUB'));
        expect(
          Directory(p.join(h.inputDir.path, 'broken.md')).existsSync(),
          false,
        );
        h.expectTempCleaned();
      },
    );
  });

  group('convert.file: почта', () {
    test('EML → PDF с вложениями: основной файл и каталог вложений', () async {
      final emlText = _eml(
        bodyContentType: 'text/plain',
        bodyText: 'Привет из письма',
        attachments:
            const <({String filename, String content, String contentType})>[
              (
                filename: 'notes.txt',
                content: 'Заметка',
                contentType: 'text/plain',
              ),
            ],
      );
      final source = await h.writeText('mail.eml', emlText);
      final original = await source.readAsBytes();
      final outDir = p.join(h.inputDir.path, 'out');
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'pdf',
        'outputDir': outDir,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(2));
      expect(p.basename(outputs.first), 'mail.pdf');
      expect(p.dirname(outputs.first), outDir);
      expect(
        String.fromCharCodes(
          (await File(outputs.first).readAsBytes()).sublist(0, 5),
        ),
        '%PDF-',
      );
      expect(outputs[1], p.join(outDir, 'mail_attachments', 'notes.txt'));
      expect(await File(outputs[1]).readAsString(), 'Заметка');
      expect(await source.readAsBytes(), original);
      final metrics = jobMetrics(job);
      expect(metrics['converter'], 'email');
      expect(metrics['attachments'], 1);
      expect(metrics['output_format'], 'pdf');
      expect(
        job.bytesOut,
        await File(outputs[0]).length() + await File(outputs[1]).length(),
      );
      final logs = await h.logsOf(job.id);
      expect(
        logs.any((log) => log.message.contains('Сохранено вложений письма: 1')),
        isTrue,
      );

      final second = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'pdf',
        'outputDir': outDir,
      });
      final secondOutputs = jobOutputs(second);
      expect(p.basename(secondOutputs.first), 'mail_2.pdf');
      expect(
        secondOutputs[1],
        p.join(outDir, 'mail_attachments', 'notes_2.txt'),
      );
      expect(await File(outputs[1]).readAsString(), 'Заметка');
      h.expectTempCleaned();
    });

    test(
      'EML → HTML/TXT: htmlBody, fallback с экранированием, plain-текст',
      () async {
        const htmlBody = '<html><body><p>Привет <b>мир</b></p></body></html>';
        final htmlSource = await h.writeText(
          'html.eml',
          _eml(bodyContentType: 'text/html', bodyText: htmlBody),
        );
        final toHtml = await h.runJob('convert.file', <String, Object?>{
          'source': htmlSource.path,
          'targetFormat': 'html',
        });
        final htmlPath = jobOutputs(toHtml).single;
        expect(p.basename(htmlPath), 'html.html');
        final builtHtml = await File(htmlPath).readAsString();
        expect(builtHtml, contains('<!DOCTYPE html>'));
        expect(builtHtml, contains('Привет'));
        expect(builtHtml, contains('<strong>'));
        expect(builtHtml, contains('мир'));
        expect(builtHtml, contains('Отчёт'));
        expect(builtHtml, isNot(contains('<script')));

        final toTxtFromHtml = await h.runJob('convert.file', <String, Object?>{
          'source': htmlSource.path,
          'targetFormat': 'txt',
        });
        final txtFromHtml = await File(jobOutputs(toTxtFromHtml).single)
            .readAsString();
        expect(txtFromHtml, contains('Привет мир'));

        final plainSource = await h.writeText(
          'plain.eml',
          _eml(bodyContentType: 'text/plain', bodyText: 'Тег <b> & "кавычки"'),
        );
        final fallback = await h.runJob('convert.file', <String, Object?>{
          'source': plainSource.path,
          'targetFormat': 'html',
        });
        final fallbackHtml = await File(jobOutputs(fallback).single)
            .readAsString();
        expect(
          fallbackHtml,
          contains('Тег &lt;b&gt; &amp; &quot;кавычки&quot;'),
        );
        expect(fallbackHtml, contains('Отчёт'));
        expect(fallbackHtml, isNot(contains('<b> &')));

        final plainTxt = await h.runJob('convert.file', <String, Object?>{
          'source': plainSource.path,
          'targetFormat': 'txt',
        });
        expect(
          (await File(jobOutputs(plainTxt).single).readAsString()).trim(),
          'Тег <b> & "кавычки"',
        );
        h.expectTempCleaned();
      },
    );

    test('extractAttachments=false и ошибки разбора EML/MSG', () async {
      final emlText = _eml(
        bodyContentType: 'text/plain',
        bodyText: 'Тело письма',
        attachments:
            const <({String filename, String content, String contentType})>[
              (
                filename: 'file.txt',
                content: 'содержимое',
                contentType: 'text/plain',
              ),
            ],
      );
      final source = await h.writeText('noattach.eml', emlText);
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'txt',
        'extractAttachments': false,
      });
      final outputs = jobOutputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'noattach.txt');
      expect(jobMetrics(job)['attachments'], 1);
      expect(
        Directory(p.join(h.inputDir.path, 'noattach_attachments')).existsSync(),
        isFalse,
      );

      final emptyEml = await h.writeText('empty.eml', '');
      final badEml = await h.runJob('convert.file', <String, Object?>{
        'source': emptyEml.path,
        'targetFormat': 'pdf',
      }, expectDone: false);
      expect(badEml.status, JobStatus.failed);
      expect(badEml.error ?? '', contains('EML'));

      final badMsg = await h.writeFile('broken.msg', <int>[1, 2, 3, 4]);
      final badMsgJob = await h.runJob('convert.file', <String, Object?>{
        'source': badMsg.path,
        'targetFormat': 'pdf',
      }, expectDone: false);
      expect(badMsgJob.status, JobStatus.failed);
      expect(badMsgJob.error ?? '', contains('MSG'));
      h.expectTempCleaned();
    });
  });

  group('convert.file: офис, DjVu, медиа и выбор конвертера', () {
    test(
      'LibreOffice приоритетнее Pandoc; fallback на Pandoc при недоступном LO',
      () async {
        final docx = await h.writeFile('doc.docx', <int>[1, 2, 3]);
        final first = await h.runJob('convert.file', <String, Object?>{
          'source': docx.path,
          'targetFormat': 'html',
        });
        final firstOutput = jobOutputs(first).single;
        expect(p.basename(firstOutput), 'doc.html');
        expect(h.libreOffice.calls, hasLength(1));
        expect(h.pandoc.calls, isEmpty);
        expect(
          await File(firstOutput).readAsString(),
          'fake-convert:libreoffice:html:doc.docx',
        );
        final loCall = h.libreOffice.calls.single;
        expect(loCall['targetFormat'], 'html');
        expect(loCall['sourceFormat'], 'docx');
        expect(p.basename(loCall['target']! as String), 'staged.html');
        expect(jobMetrics(first)['converter'], 'libreoffice');

        h.libreOffice.calls.clear();
        h.libreOffice.installed = false;
        final second = await h.runJob('convert.file', <String, Object?>{
          'source': docx.path,
          'targetFormat': 'html',
        });
        final secondOutput = jobOutputs(second).single;
        expect(p.basename(secondOutput), 'doc_2.html');
        expect(h.libreOffice.calls, isEmpty);
        expect(h.pandoc.calls, hasLength(1));
        expect(h.pandoc.calls.single['targetFormat'], 'html');
        expect(h.pandoc.calls.single['sourceFormat'], 'docx');
        expect(
          await File(secondOutput).readAsString(),
          'fake-convert:pandoc:html:doc.docx',
        );
        expect(jobMetrics(second)['converter'], 'pandoc');

        h.libreOffice.installed = false;
        h.pandoc.calls.clear();
        final toMd = await h.runJob('convert.file', <String, Object?>{
          'source': docx.path,
          'targetFormat': 'md',
        });
        expect(p.basename(jobOutputs(toMd).single), 'doc.md');
        expect(h.pandoc.calls, hasLength(1));
        expect(jobMetrics(toMd)['converter'], 'pandoc');
        h.expectTempCleaned();
      },
    );

    test('нет доступного конвертера: понятные ошибки про движки', () async {
      final docx = await h.writeFile('doc2.docx', <int>[4, 5, 6]);
      h.libreOffice.installed = false;
      final noPdf = await h.runJob('convert.file', <String, Object?>{
        'source': docx.path,
        'targetFormat': 'pdf',
      }, expectDone: false);
      expect(noPdf.status, JobStatus.failed);
      expect(noPdf.error ?? '', contains('LibreOffice'));
      expect(noPdf.error ?? '', contains('недоступен'));

      h.pandoc.installed = false;
      final none = await h.runJob('convert.file', <String, Object?>{
        'source': docx.path,
        'targetFormat': 'html',
      }, expectDone: false);
      expect(none.status, JobStatus.failed);
      expect(none.error ?? '', contains('LibreOffice'));
      expect(none.error ?? '', contains('Pandoc'));

      h.libreOffice.installed = true;
      h.libreOffice.failWith = const EngineException(
        'Тестовый сбой LibreOffice',
      );
      final failed = await h.runJob('convert.file', <String, Object?>{
        'source': docx.path,
        'targetFormat': 'pdf',
      }, expectDone: false);
      expect(failed.status, JobStatus.failed);
      expect(failed.error ?? '', contains('Тестовый сбой LibreOffice'));
      h.expectTempCleaned();
    });

    test(
      'DjVuLibre и FFmpeg: псевдо-цели и сообщения об отсутствии движка',
      () async {
        final djvu = await h.writeFile('scan.djvu', <int>[7, 8, 9]);
        final toTiff = await h.runJob('convert.file', <String, Object?>{
          'source': djvu.path,
          'targetFormat': 'tiff',
        });
        final tiffPath = jobOutputs(toTiff).single;
        expect(p.basename(tiffPath), 'scan.tiff');
        expect(h.djvuLibre.calls, hasLength(1));
        expect(h.djvuLibre.calls.single['targetFormat'], 'tiff');
        expect(
          p.basename(h.djvuLibre.calls.single['target']! as String),
          'staged.tiff',
        );
        expect(jobMetrics(toTiff)['converter'], 'djvulibre');

        h.djvuLibre.installed = false;
        final noDjvu = await h.runJob('convert.file', <String, Object?>{
          'source': djvu.path,
          'targetFormat': 'pdf',
        }, expectDone: false);
        expect(noDjvu.status, JobStatus.failed);
        expect(noDjvu.error ?? '', contains('DjVuLibre'));

        final mov = await h.writeFile('clip.mov', <int>[1, 2, 3, 4]);
        final toH265 = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'h265.mp4',
        });
        final h265Path = jobOutputs(toH265).single;
        expect(p.basename(h265Path), 'clip.h265.mp4');
        final convertCall = h.media.calls.lastWhere(
          (call) => call['operation'] == 'convert',
        );
        expect(convertCall['targetBasename'], 'staged.h265.mp4');
        expect(convertCall['pseudoCodec'], 'h265');
        expect(convertCall['extension'], 'mp4');
        expect(convertCall['is3cx'], false);
        expect(jobMetrics(toH265)['converter'], 'ffmpeg');
        expect(jobMetrics(toH265)['output_format'], 'h265.mp4');
        expect(await File(h265Path).readAsString(), 'fake-media:convert:mp4');

        final wav = await h.writeFile('call.wav', <int>[5, 6]);
        final to3cx = await h.runJob('convert.file', <String, Object?>{
          'source': wav.path,
          'targetFormat': '3cx.wav',
        });
        expect(p.basename(jobOutputs(to3cx).single), 'call.3cx.wav');
        final call3cx = h.media.calls.lastWhere(
          (call) => call['operation'] == 'convert',
        );
        expect(call3cx['targetBasename'], 'staged.3cx.wav');
        expect(call3cx['is3cx'], true);

        h.media.installed = false;
        final noMedia = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'mp3',
        }, expectDone: false);
        expect(noMedia.status, JobStatus.failed);
        expect(noMedia.error ?? '', contains('FFmpeg'));
        h.expectTempCleaned();
      },
    );

    test('валидация convert.file: нет файла, неподдерживаемая пара, нет targetFormat', () async {
      final missing = await h.runJob('convert.file', <String, Object?>{
        'source': p.join(h.inputDir.path, 'nope.json'),
        'targetFormat': 'yaml',
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));

      final rtf = await h.writeText('note.rtf', '{\\rtf1 текст}');
      final unsupported = await h.runJob('convert.file', <String, Object?>{
        'source': rtf.path,
        'targetFormat': 'mp3',
      }, expectDone: false);
      expect(unsupported.status, JobStatus.failed);
      expect(
        unsupported.error ?? '',
        'Конвертация «rtf → mp3» не поддерживается.',
      );

      final noTarget = await h.runJob('convert.file', <String, Object?>{
        'source': rtf.path,
      }, expectDone: false);
      expect(noTarget.status, JobStatus.failed);
      expect(noTarget.error ?? '', contains('targetFormat'));
      h.expectTempCleaned();
    });
  });

  group('convert.file: медиа-опции FFmpeg', () {
    Map<String, Object?> lastConvertCall() =>
        h.media.calls.lastWhere((call) => call['operation'] == 'convert');

    test(
      'кодеки, CRF, пресет, масштаб, битрейт и контейнеры пробрасываются',
      () async {
        final mov = await h.writeFile('video.mov', <int>[1, 2, 3]);
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'mp4',
          'videoCodec': 'h265',
          'audioCodec': 'aac',
          'crf': 24,
          'preset': 'fast',
          'width': 1280,
          'height': 720,
          'audioBitrateKbps': 128,
          'fastStart': true,
        });
        expect(p.basename(jobOutputs(job).single), 'video.mp4');
        final call = lastConvertCall();
        expect(call['videoCodec'], 'libx265');
        expect(call['audioCodec'], 'aac');
        expect(call['crf'], 24);
        expect(call['preset'], 'fast');
        expect(call['width'], 1280);
        expect(call['height'], 720);
        expect(call['audioBitrateKbps'], 128);
        expect(call['copyVideo'], false);
        expect(call['copyAudio'], false);
        expect(call['fastStart'], true);
        final metrics = jobMetrics(job);
        expect(metrics['converter'], 'ffmpeg');
        expect(metrics['video_codec'], 'libx265');
        expect(metrics['audio_codec'], 'aac');
        expect(metrics['crf'], 24);
        expect(metrics['preset'], 'fast');
        expect(metrics['audio_bitrate_kbps'], 128);
        expect(metrics['width'], 1280);
        expect(metrics['height'], 720);
        expect(metrics['copy_video'], false);
        expect(metrics['copy_audio'], false);
        expect(metrics['fast_start'], true);

        // Псевдо-цель h266.mp4: числовой пресет нормализуется под libvvenc.
        final h266 = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'h266.mp4',
          'preset': '2',
          'crf': 30,
          'audioCodec': 'aac',
          'audioBitrateKbps': 64,
        });
        expect(p.basename(jobOutputs(h266).single), 'video.h266.mp4');
        final h266Call = lastConvertCall();
        expect(h266Call['pseudoCodec'], 'h266');
        expect(h266Call['preset'], 'medium');
        expect(h266Call['crf'], 30);
        expect(h266Call['audioCodec'], 'aac');
        expect(h266Call['audioBitrateKbps'], 64);

        // Новые аудио/видео контейнеры из реестра доходят до движка.
        final wav = await h.writeFile('call.wav', <int>[4, 5]);
        final aiff = await h.runJob('convert.file', <String, Object?>{
          'source': wav.path,
          'targetFormat': 'aiff',
        });
        expect(p.basename(jobOutputs(aiff).single), 'call.aiff');
        expect(lastConvertCall()['extension'], 'aiff');
        expect(lastConvertCall()['is3cx'], false);
        final wma = await h.runJob('convert.file', <String, Object?>{
          'source': wav.path,
          'targetFormat': 'wma',
          'audioBitrateKbps': 128,
        });
        expect(p.basename(jobOutputs(wma).single), 'call.wma');
        expect(lastConvertCall()['extension'], 'wma');
        expect(lastConvertCall()['audioBitrateKbps'], 128);
        final wmv = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'wmv',
        });
        expect(p.basename(jobOutputs(wmv).single), 'video.wmv');
        expect(lastConvertCall()['extension'], 'wmv');
        h.expectTempCleaned();
      },
    );

    test('копирование потоков, fastStart=false и start/duration', () async {
      final mov = await h.writeFile('copy.mov', <int>[1, 2, 3]);
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': mov.path,
        'targetFormat': 'mkv',
        'copyVideo': true,
        'copyAudio': true,
        'fastStart': false,
        'startSeconds': 1.5,
        'durationSeconds': 2,
      });
      expect(p.basename(jobOutputs(job).single), 'copy.mkv');
      final call = lastConvertCall();
      expect(call['copyVideo'], true);
      expect(call['copyAudio'], true);
      expect(call['fastStart'], false);
      expect(call['startMs'], 1500);
      expect(call['durationMs'], 2000);
      expect(call['videoCodec'], isNull);
      expect(call['audioCodec'], isNull);
      expect(call['crf'], isNull);
      expect(call['preset'], isNull);
      final metrics = jobMetrics(job);
      expect(metrics['start_ms'], 1500);
      expect(metrics['duration_ms'], 2000);
      expect(metrics['copy_video'], true);
      expect(metrics['copy_audio'], true);
      expect(metrics['fast_start'], false);
      h.expectTempCleaned();
    });

    test(
      'frameRate и sampleRate пробрасываются и попадают в метрики',
      () async {
        final mov = await h.writeFile('fps.mov', <int>[1, 2, 3]);
        final videoJob = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'mp4',
          'frameRate': 29.97,
          'sampleRate': 48000,
        });
        expect(p.basename(jobOutputs(videoJob).single), 'fps.mp4');
        final videoCall = lastConvertCall();
        expect(videoCall['frameRate'], 29.97);
        expect(videoCall['sampleRate'], 48000);
        final videoMetrics = jobMetrics(videoJob);
        expect(videoMetrics['frame_rate'], 29.97);
        expect(videoMetrics['sample_rate'], 48000);

        final wav = await h.writeFile('rate.wav', <int>[4, 5]);
        final audioJob = await h.runJob('convert.file', <String, Object?>{
          'source': wav.path,
          'targetFormat': 'mp3',
          'sampleRate': 44100,
        });
        expect(p.basename(jobOutputs(audioJob).single), 'rate.mp3');
        final audioCall = lastConvertCall();
        expect(audioCall['sampleRate'], 44100);
        expect(audioCall['frameRate'], isNull);
        final audioMetrics = jobMetrics(audioJob);
        expect(audioMetrics['frame_rate'], isNull);
        expect(audioMetrics['sample_rate'], 44100);
        h.expectTempCleaned();
      },
    );

    test('ошибки валидации frameRate и sampleRate до запуска движка', () async {
      final mov = await h.writeFile('bad_rate.mov', <int>[1, 2, 3]);
      final wav = await h.writeFile('bad_rate.wav', <int>[1, 2]);
      Future<String> failMessage(
        String source,
        String targetFormat,
        Map<String, Object?> extra,
      ) async {
        final convertsBefore = h.media.calls
            .where((call) => call['operation'] == 'convert')
            .length;
        final job = await h.runJob('convert.file', <String, Object?>{
          'source': source,
          'targetFormat': targetFormat,
          ...extra,
        }, expectDone: false);
        expect(job.status, JobStatus.failed);
        expect(
          h.media.calls.where((call) => call['operation'] == 'convert').length,
          convertsBefore,
          reason: 'валидация должна происходить до запуска движка',
        );
        return job.error ?? '';
      }

      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{'frameRate': 0.5}),
        contains('Частота кадров'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{'frameRate': 241}),
        contains('Частота кадров'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'frameRate': 'abc',
        }),
        contains('frameRate'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'sampleRate': 7999,
        }),
        contains('Частота дискретизации'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'sampleRate': 192001,
        }),
        contains('Частота дискретизации'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'sampleRate': '44100.5',
        }),
        contains('sampleRate'),
      );
      expect(
        await failMessage(wav.path, 'mp3', <String, Object?>{'frameRate': 24}),
        contains('не применим'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'copyVideo': true,
          'frameRate': 24,
        }),
        contains('copyVideo'),
      );
      expect(
        await failMessage(mov.path, 'mp4', <String, Object?>{
          'copyAudio': true,
          'sampleRate': 44100,
        }),
        contains('copyAudio'),
      );
      expect(
        await failMessage(wav.path, 'amr', <String, Object?>{
          'sampleRate': 44100,
        }),
        contains('8000'),
      );
      expect(
        await failMessage(wav.path, '3cx.wav', <String, Object?>{
          'sampleRate': 44100,
        }),
        contains('8000'),
      );
      // Валидные граничные значения проходят валидацию.
      final minJob = await h.runJob('convert.file', <String, Object?>{
        'source': mov.path,
        'targetFormat': 'mp4',
        'frameRate': 1,
        'sampleRate': 8000,
      });
      expect(lastConvertCall()['frameRate'], 1.0);
      expect(lastConvertCall()['sampleRate'], 8000);
      final maxJob = await h.runJob('convert.file', <String, Object?>{
        'source': mov.path,
        'targetFormat': 'mp4',
        'frameRate': 240,
        'sampleRate': 192000,
      });
      expect(lastConvertCall()['frameRate'], 240.0);
      expect(lastConvertCall()['sampleRate'], 192000);
      expect(minJob.status, JobStatus.done);
      expect(maxJob.status, JobStatus.done);
      h.expectTempCleaned();
    });

    test(
      'ошибки валидации опций: CRF, пресет, кодеки, масштаб, конфликты',
      () async {
        final mov = await h.writeFile('bad.mov', <int>[1, 2, 3]);
        Future<String> failMessage(Map<String, Object?> extra) async {
          final job = await h.runJob('convert.file', <String, Object?>{
            'source': mov.path,
            'targetFormat': 'mp4',
            ...extra,
          }, expectDone: false);
          expect(job.status, JobStatus.failed);
          return job.error ?? '';
        }

        expect(
          await failMessage(<String, Object?>{'crf': 52}),
          contains('CRF'),
        );
        expect(
          await failMessage(<String, Object?>{'preset': 'turbo'}),
          contains('пресет'),
        );
        expect(
          await failMessage(<String, Object?>{
            'videoCodec': 'h266',
            'preset': 'veryfast',
          }),
          contains('пресет'),
        );
        expect(
          await failMessage(<String, Object?>{'videoCodec': 'copy'}),
          contains('copyVideo'),
        );
        expect(
          await failMessage(<String, Object?>{'width': 0}),
          contains('Ширина'),
        );
        expect(
          await failMessage(<String, Object?>{'audioBitrateKbps': 4}),
          contains('Битрейт аудио'),
        );
        expect(
          await failMessage(<String, Object?>{'copyVideo': true, 'crf': 20}),
          contains('copyVideo'),
        );
        expect(
          await failMessage(<String, Object?>{
            'copyAudio': true,
            'audioCodec': 'aac',
          }),
          contains('copyAudio'),
        );
        expect(
          await failMessage(<String, Object?>{
            'copyAudio': true,
            'audioBitrateKbps': 128,
          }),
          contains('copyAudio'),
        );
        expect(
          await failMessage(<String, Object?>{
            'videoCodec': 'nonsense123',
            'crf': 'abc',
          }),
          contains('crf'),
        );
        expect(
          await failMessage(<String, Object?>{'startSeconds': -1}),
          contains('отрицательным'),
        );
        expect(
          await failMessage(<String, Object?>{'durationSeconds': 0}),
          contains('больше нуля'),
        );

        final h265 = await h.runJob('convert.file', <String, Object?>{
          'source': mov.path,
          'targetFormat': 'h265.mp4',
          'videoCodec': 'h264',
        }, expectDone: false);
        expect(h265.status, JobStatus.failed);
        expect(h265.error ?? '', contains('конфликтует'));

        final wav = await h.writeFile('audio.wav', <int>[1, 2]);
        final audioBad = await h.runJob('convert.file', <String, Object?>{
          'source': wav.path,
          'targetFormat': 'mp3',
          'videoCodec': 'h264',
        }, expectDone: false);
        expect(audioBad.status, JobStatus.failed);
        expect(audioBad.error ?? '', contains('не применимы'));
        h.expectTempCleaned();
      },
    );
  });

  group('convert.file: изображения', () {
    Map<String, Object?> lastConvertCall() =>
        h.image.calls.lastWhere((call) => call['operation'] == 'convert');

    test('JPEG → PNG/WebP: опции качества, масштаба, метаданных и grayscale', () async {
      final source = await h.writeFile('photo.jpeg', <int>[1, 2, 3, 4]);
      final original = await source.readAsBytes();
      final toPng = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'png',
        'quality': 80,
        'maxWidth': 800,
        'maxHeight': 600,
        'stripMetadata': true,
        'grayscale': true,
      });
      final pngPath = jobOutputs(toPng).single;
      expect(p.basename(pngPath), 'photo.png');
      expect(await File(pngPath).exists(), isTrue);
      expect(await source.readAsBytes(), original);
      final pngCall = lastConvertCall();
      expect(pngCall['maxWidth'], 800);
      expect(pngCall['maxHeight'], 600);
      expect(pngCall['quality'], 80);
      expect(pngCall['strip'], true);
      expect(pngCall['grayscale'], true);
      expect(pngCall['autoOrient'], true);
      expect(pngCall['target'], endsWith('staged.png'));
      final metrics = jobMetrics(toPng);
      expect(metrics['converter'], 'image');
      expect(metrics['input_format'], 'jpg');
      expect(metrics['output_format'], 'png');
      expect(metrics['quality'], 80);
      expect(metrics['max_width'], 800);
      expect(metrics['max_height'], 600);
      expect(metrics['strip_metadata'], true);
      expect(metrics['grayscale'], true);

      // width/height — алиасы maxWidth/maxHeight, strip — алиас stripMetadata.
      final toWebp = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'WEBP',
        'quality': 65,
        'width': 640,
        'height': 480,
        'strip': true,
        'autoOrient': false,
      });
      final webpPath = jobOutputs(toWebp).single;
      expect(p.basename(webpPath), 'photo.webp');
      final webpCall = lastConvertCall();
      expect(webpCall['maxWidth'], 640);
      expect(webpCall['maxHeight'], 480);
      expect(webpCall['quality'], 65);
      expect(webpCall['strip'], true);
      expect(webpCall['grayscale'], false);
      expect(webpCall['autoOrient'], false);
      expect(webpCall['target'], endsWith('staged.webp'));
      h.expectTempCleaned();
    });

    test(
      'неподдерживаемый формат, ошибки опций и недоступный движок',
      () async {
        final source = await h.writeFile('photo.jpg', <int>[1, 2, 3]);

        // Цель есть в реестре (TIFF), но тестовый движок умеет только jpg/png/webp.
        final unsupportedTarget = await h.runJob(
          'convert.file',
          <String, Object?>{'source': source.path, 'targetFormat': 'tiff'},
          expectDone: false,
        );
        expect(unsupportedTarget.status, JobStatus.failed);
        expect(unsupportedTarget.error ?? '', contains('Движок изображений'));
        expect(unsupportedTarget.error ?? '', contains('tiff'));

        final badQuality = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'png',
          'quality': 0,
        }, expectDone: false);
        expect(badQuality.status, JobStatus.failed);
        expect(badQuality.error ?? '', contains('Качество'));

        final badWidth = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'png',
          'width': 0,
        }, expectDone: false);
        expect(badWidth.status, JobStatus.failed);
        expect(badWidth.error ?? '', contains('Ширина'));

        final badHeight = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'png',
          'maxHeight': -5,
        }, expectDone: false);
        expect(badHeight.status, JobStatus.failed);
        expect(badHeight.error ?? '', contains('Высота'));

        final badNumber = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'png',
          'quality': 'высокое',
        }, expectDone: false);
        expect(badNumber.status, JobStatus.failed);
        expect(badNumber.error ?? '', contains('Некорректное целое'));

        h.image.installed = false;
        final noEngine = await h.runJob('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': 'png',
        }, expectDone: false);
        expect(noEngine.status, JobStatus.failed);
        expect(noEngine.error ?? '', contains('Движок изображений'));
        expect(noEngine.error ?? '', contains('недоступен'));
        expect(
          File(p.join(h.inputDir.path, 'photo.png')).existsSync(),
          isFalse,
        );
        h.expectTempCleaned();
      },
    );
  });

  group('text.encoding', () {
    test(
      'UTF-8 → Windows-1251 + CRLF, уникализация и неизменный исходник',
      () async {
        const text = 'Привет, мир!\nВторая строка';
        final source = await h.writeText('note.txt', text);
        final original = await source.readAsBytes();
        final job = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'windows1251',
          'lineEnding': 'crlf',
        });
        final output = jobOutputs(job).single;
        expect(p.basename(output), 'note_cp1251.txt');
        final bytes = await File(output).readAsBytes();
        expect(
          decodeBytes(bytes, encoding: TextEncodingKind.windows1251).text,
          'Привет, мир!\r\nВторая строка',
        );
        expect(
          encodeText(
            'Привет, мир!\r\nВторая строка',
            TextEncodingKind.windows1251,
          ),
          bytes,
        );
        expect(await source.readAsBytes(), original);
        final metrics = jobMetrics(job);
        expect(metrics['detected_encoding'], 'utf-8');
        expect(metrics['target_encoding'], 'windows-1251');
        expect(metrics['line_ending'], 'crlf');
        expect(job.bytesIn, original.length);
        expect(job.bytesOut, bytes.length);

        final second = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'windows1251',
          'lineEnding': 'crlf',
        });
        expect(p.basename(jobOutputs(second).single), 'note_cp1251_2.txt');
        h.expectTempCleaned();
      },
    );

    test(
      'автоопределение CP1251 → UTF-8 и явная CP866 → UTF-16LE с LF',
      () async {
        const text = 'Русский текст для проверки кодировки';
        final cp1251 = encodeText(text, TextEncodingKind.windows1251);
        final source = await h.writeFile('auto.txt', cp1251);
        final job = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'utf8',
        });
        final output = jobOutputs(job).single;
        expect(p.basename(output), 'auto_utf8.txt');
        expect(await File(output).readAsString(), text);
        final metrics = jobMetrics(job);
        expect(metrics['detected_encoding'], 'windows-1251');
        expect(metrics['target_encoding'], 'utf-8');
        expect(metrics['line_ending'], 'keep');

        final cp866 = encodeText(text, TextEncodingKind.cp866);
        final source866 = await h.writeFile('dos.txt', cp866);
        final toUtf16 = await h.runJob('text.encoding', <String, Object?>{
          'source': source866.path,
          'sourceEncoding': 'cp866',
          'targetEncoding': 'utf16Le',
          'lineEnding': 'lf',
        });
        final utf16Path = jobOutputs(toUtf16).single;
        expect(p.basename(utf16Path), 'dos_utf16le.txt');
        final utf16Bytes = await File(utf16Path).readAsBytes();
        expect(utf16Bytes.sublist(0, 2), <int>[0xFF, 0xFE]);
        expect(
          decodeBytes(utf16Bytes, encoding: TextEncodingKind.utf16Le).text,
          text,
        );
        expect(jobMetrics(toUtf16)['detected_encoding'], 'cp866');

        final bom = encodeText('Строка\nЕщё', TextEncodingKind.utf8Bom);
        final bomSource = await h.writeFile('bom.txt', bom);
        final fromBom = await h.runJob('text.encoding', <String, Object?>{
          'source': bomSource.path,
          'targetEncoding': 'utf8',
          'lineEnding': 'crlf',
        });
        expect(jobMetrics(fromBom)['detected_encoding'], 'utf-8-bom');
        expect(
          await File(jobOutputs(fromBom).single).readAsString(),
          'Строка\r\nЕщё',
        );
        h.expectTempCleaned();
      },
    );

    test(
      'strict, ошибки кодировок/окончаний строк и файл без расширения',
      () async {
        final source = await h.writeText('replace.txt', 'Привет 😀1');
        final nonStrict = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'iso88595',
        });
        expect(
          decodeBytes(
            await File(jobOutputs(nonStrict).single).readAsBytes(),
            encoding: TextEncodingKind.iso88595,
          ).text,
          'Привет ?1',
        );
        final strict = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'iso88595',
          'strict': true,
        }, expectDone: false);
        expect(strict.status, JobStatus.failed);
        expect(strict.error ?? '', contains('не представим'));

        final badTarget = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'cp1252',
        }, expectDone: false);
        expect(badTarget.status, JobStatus.failed);
        expect(badTarget.error ?? '', contains('Неизвестная кодировка'));

        final badLine = await h.runJob('text.encoding', <String, Object?>{
          'source': source.path,
          'targetEncoding': 'utf8',
          'lineEnding': 'cr',
        }, expectDone: false);
        expect(badLine.status, JobStatus.failed);
        expect(badLine.error ?? '', contains('окончаний строк'));

        final invalidUtf8 = await h.writeFile('bad.txt', <int>[
          0xD0,
          0x20,
          0xD0,
          0x21,
        ]);
        final badSource = await h.runJob('text.encoding', <String, Object?>{
          'source': invalidUtf8.path,
          'sourceEncoding': 'utf8',
          'targetEncoding': 'utf8',
        }, expectDone: false);
        expect(badSource.status, JobStatus.failed);
        expect(badSource.error ?? '', contains('UTF-8'));

        final noExt = await h.writeText('README', 'Строка\nТекст');
        final noExtJob = await h.runJob('text.encoding', <String, Object?>{
          'source': noExt.path,
          'targetEncoding': 'utf8',
          'lineEnding': 'lf',
        });
        final noExtOut = jobOutputs(noExtJob).single;
        expect(p.basename(noExtOut), 'README_utf8.txt');
        expect(await File(noExtOut).readAsString(), 'Строка\nТекст');
        h.expectTempCleaned();
      },
    );
  });
}
