import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/convert/conversion_registry.dart';
import 'package:omniforge/core/markdown/markdown.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

import 'convert_job_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;

  setUp(() async {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
    h = await ConvertJobHarness.create();
    // Отключаем внешние движки, чтобы проверить чистый Dart-маршрут
    // (в приложении на Android/Linux он также доступен без Pandoc/LO).
    h.pandoc.installed = false;
    h.libreOffice.installed = false;
  });

  tearDown(() async {
    PdfFonts.resetCache();
    await h.dispose();
  });

  Future<String> outputText(Job job) async {
    final outputs = jobOutputs(job);
    expect(outputs, isNotEmpty, reason: job.error);
    return File(outputs.first).readAsString();
  }

  Future<Job> convert(File source, String targetFormat) {
    return h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': targetFormat,
    });
  }

  test('HTML → Markdown (чистый Dart, без Pandoc)', () async {
    final source = await h.writeText(
      'page.html',
      '<html><body><h1>Заголовок</h1>'
          '<p>Текст с <strong>жирным</strong> и <a href="https://example.com">ссылкой</a>.</p>'
          '<ul><li>Пункт</li></ul></body></html>',
    );
    final original = await source.readAsBytes();
    final job = await convert(source, 'md');
    expect(jobMetrics(job)['converter'], ConverterIds.markdown);
    final md = await outputText(job);
    expect(md, contains('# Заголовок'));
    expect(md, contains('**жирным**'));
    expect(md, contains('[ссылкой](https://example.com)'));
    expect(md, contains('- Пункт'));
    expect(await source.readAsBytes(), original);
    h.expectTempCleaned();
  });

  test('DOCX → Markdown → DOCX: чистый Dart, исходник не изменён', () async {
    const markdown = '''
# Доклад

Абзац с **жирным** и *курсивом*.

- Пункт 1
- Пункт 2

| Имя | Оценка |
| --- | ---: |
| Иван | 5 |
''';
    final docxBytes = MarkdownConverter.toDocx(markdown, title: 'Доклад');
    final source = await h.writeFile('report.docx', docxBytes);

    final toMd = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'md',
    });
    expect(jobMetrics(toMd)['converter'], ConverterIds.markdown);
    final md = await outputText(toMd);
    expect(md, contains('# Доклад'));
    expect(md, contains('**жирным**'));
    expect(md, contains('- Пункт 1'));
    expect(md, contains('| Иван | 5 |'));

    final mdFile = await h.writeText('from_docx.md', md);
    final toDocx = await convert(mdFile, 'docx');
    expect(jobMetrics(toDocx)['converter'], ConverterIds.markdown);
    final outDocx = await File(jobOutputs(toDocx).first).readAsBytes();
    expect(String.fromCharCodes(outDocx.sublist(0, 2)), 'PK');
    final back = DocxToMarkdown.convert(outDocx);
    expect(back, contains('Доклад'));
    expect(back, contains('**жирным**'));
    h.expectTempCleaned();
  });

  test('PPTX → Markdown (чистый Dart PPTX reader)', () async {
    final source = await h.writeFile('slides.pptx', _minimalPptx());
    final job = await convert(source, 'md');
    expect(jobMetrics(job)['converter'], ConverterIds.markdown);
    final md = await outputText(job);
    expect(md, contains('## Презентация'));
    expect(md, contains('Пункт A'));
  });

  test('XLSX/CSV/JSON/TXT → Markdown (чистый Dart)', () async {
    const tableMd = '# Таблица\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n';
    final xlsxSource = await h.writeFile(
      'book.xlsx',
      MarkdownConverter.toXlsx(tableMd),
    );
    final xlsxJob = await convert(xlsxSource, 'md');
    expect(jobMetrics(xlsxJob)['converter'], ConverterIds.markdown);
    final xlsxMd = await outputText(xlsxJob);
    expect(xlsxMd, contains('| A | B |'));
    expect(xlsxMd, contains('| 1 | 2 |'));

    final csvSource = await h.writeText('data.csv', 'Имя,Сумма\r\nИван,10\r\n');
    final csvMd = await outputText(await convert(csvSource, 'md'));
    expect(csvMd, contains('| Имя | Сумма |'));
    expect(csvMd, contains('| Иван | 10 |'));

    final jsonSource = await h.writeText(
      'data.json',
      '{"Отдел":"Продажи","Сотрудники":[{"Имя":"Анна","Баллы":7}]}',
    );
    final jsonMd = await outputText(await convert(jsonSource, 'md'));
    expect(jsonMd, contains('## Отдел'));
    expect(jsonMd, contains('Продажи'));
    expect(jsonMd, contains('| Имя | Баллы |'));

    final txtSource = await h.writeText(
      'notes.txt',
      'Строка 1\r\nСтрока 2\r\n',
    );
    final txtMd = await outputText(await convert(txtSource, 'md'));
    expect(txtMd, contains('Строка 1'));
    expect(txtMd, contains('Строка 2'));
  });

  test('EML → Markdown: шапка и HTML-тело, вложения извлекаются', () async {
    final eml =
        'From: Иван <ivan@example.ru>\r\n'
        'To: Мария <maria@example.ru>\r\n'
        'Subject: =?UTF-8?B?${base64.encode(utf8.encode('Отчёт'))}?=\r\n'
        'Date: Mon, 27 Dec 2026 10:15:00 +0300\r\n'
        'MIME-Version: 1.0\r\n'
        'Content-Type: multipart/mixed; boundary="MIX"\r\n'
        '\r\n'
        '--MIX\r\n'
        'Content-Type: text/html; charset=utf-8\r\n'
        '\r\n'
        '<html><body><h1>Привет</h1><p>Текст <strong>письма</strong></p></body></html>\r\n'
        '--MIX\r\n'
        'Content-Type: text/plain; name="note.txt"\r\n'
        'Content-Disposition: attachment; filename="note.txt"\r\n'
        'Content-Transfer-Encoding: base64\r\n'
        '\r\n'
        '${base64.encode(utf8.encode('вложение'))}\r\n'
        '--MIX--\r\n';
    final source = await h.writeText('mail.eml', eml);
    final job = await convert(source, 'md');
    expect(jobMetrics(job)['converter'], ConverterIds.email);
    final outputs = jobOutputs(job);
    final md = await File(outputs.first).readAsString();
    expect(md, contains('# Отчёт'));
    expect(md, contains('**От:** Иван <ivan@example.ru>'));
    expect(md, contains('# Привет'));
    expect(md, contains('**письма**'));
    expect(md, contains('note.txt'));
    expect(outputs.length, 2);
    expect(p.basename(outputs[1]), 'note.txt');
  });

  test(
    'Markdown → HTML/TXT/PDF/DOCX/EPUB/FB2/XLSX/CSV/TSV (чистый Dart)',
    () async {
      const markdown = '''
# Отчёт

Абзац с **жирным** и [ссылкой](https://example.com).

- Пункт 1
- Пункт 2

| Имя | Сумма |
| --- | ---: |
| Иван | 100 |
| Пётр | 250 |
''';
      final source = await h.writeText('document.md', markdown);
      final original = await source.readAsBytes();

      final htmlJob = await convert(source, 'html');
      expect(jobMetrics(htmlJob)['converter'], ConverterIds.markdown);
      final html = await outputText(htmlJob);
      expect(html, contains('<!DOCTYPE html>'));
      expect(html, contains('<h1>Отчёт</h1>'));
      expect(html, contains('<table>'));

      final txtJob = await convert(source, 'txt');
      final txt = await outputText(txtJob);
      expect(txt, contains('жирным'));
      expect(txt, isNot(contains('**')));

      final pdfJob = await convert(source, 'pdf');
      final pdfBytes = await File(jobOutputs(pdfJob).first).readAsBytes();
      expect(
        latin1.decode(pdfBytes.sublist(0, 5), allowInvalid: true),
        '%PDF-',
      );

      final docxJob = await convert(source, 'docx');
      final docxBytes = await File(jobOutputs(docxJob).first).readAsBytes();
      expect(String.fromCharCodes(docxBytes.sublist(0, 2)), 'PK');
      expect(DocxToMarkdown.convert(docxBytes), contains('Отчёт'));

      final pptxJob = await convert(source, 'pptx');
      expect(jobMetrics(pptxJob)['converter'], ConverterIds.markdown);
      final pptxBytes = await File(jobOutputs(pptxJob).first).readAsBytes();
      expect(String.fromCharCodes(pptxBytes.sublist(0, 2)), 'PK');
      final pptxBack = PptxToMarkdown.convert(pptxBytes);
      expect(pptxBack, contains('## Отчёт'));
      expect(pptxBack, contains('Пункт 1'));
      expect(pptxBack, contains('| Иван | 100 |'));

      final epubJob = await convert(source, 'epub');
      final epubBytes = await File(jobOutputs(epubJob).first).readAsBytes();
      final epub = await convert(
        await h.writeFile('back.epub', epubBytes),
        'md',
      );
      expect(await outputText(epub), contains('Пункт 1'));

      final fb2Job = await convert(source, 'fb2');
      final fb2Bytes = await File(jobOutputs(fb2Job).first).readAsBytes();
      final fb2 = await convert(await h.writeFile('back.fb2', fb2Bytes), 'md');
      expect(await outputText(fb2), contains('Пункт 1'));

      final xlsxJob = await convert(source, 'xlsx');
      final xlsxMd = await convert(
        await h.writeFile(
          'back.xlsx',
          await File(jobOutputs(xlsxJob).first).readAsBytes(),
        ),
        'md',
      );
      expect(await outputText(xlsxMd), contains('| Иван | 100 |'));

      final csvJob = await convert(source, 'csv');
      final csv = await outputText(csvJob);
      expect(csv, contains('Имя,Сумма'));
      expect(csv, contains('Иван,100'));

      final tsvJob = await convert(source, 'tsv');
      final tsv = await outputText(tsvJob);
      expect(tsv, contains('Имя\tСумма'));

      expect(await source.readAsBytes(), original);
      h.expectTempCleaned();
    },
  );

  test('LibreOffice → Markdown: выбор запасного маршрута для .doc', () async {
    h.libreOffice.installed = true;
    final source = await h.writeText('legacy.doc', 'old-doc-bytes');
    final job = await convert(source, 'md');
    expect(jobMetrics(job)['converter'], ConverterIds.libreOfficeMarkdown);
    final call = h.libreOffice.calls.single;
    expect(call['targetFormat'], 'html');
    expect(call['sourceFormat'], 'doc');
    final md = await outputText(job);
    expect(md, contains('fake-convert:libreoffice:html:legacy.doc'));
  });

  test('Pandoc недоступен и LO недоступен: ошибка для .doc понятна', () async {
    final source = await h.writeText('legacy.doc', 'old-doc-bytes');
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'md',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('LibreOffice'));
  });

  test('Markdown-таблица без таблиц: xlsx/csv дают понятную ошибку', () async {
    final source = await h.writeText('plain.md', '# Текст\n\nБез таблиц.\n');
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'xlsx',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('не найдены таблицы'));
  });
}

Uint8List _minimalPptx() {
  const presentation =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst>'
      '</p:presentation>';
  const rels =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>'
      '</Relationships>';
  const slide1 =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
      '<p:cSld><p:spTree>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>'
      '<p:txBody><a:p><a:r><a:t>Презентация</a:t></a:r></a:p></p:txBody></p:sp>'
      '<p:sp><p:nvSpPr><p:nvPr><p:ph type="body"/></p:nvPr></p:nvSpPr>'
      '<p:txBody><a:p><a:pPr lvl="0"><a:buChar char="•"/></a:pPr><a:r><a:t>Пункт A</a:t></a:r></a:p></p:txBody></p:sp>'
      '</p:spTree></p:cSld></p:sld>';
  final archive = Archive()
    ..add(ArchiveFile.string('ppt/presentation.xml', presentation))
    ..add(ArchiveFile.string('ppt/_rels/presentation.xml.rels', rels))
    ..add(ArchiveFile.string('ppt/slides/slide1.xml', slide1));
  return ZipEncoder().encodeBytes(archive);
}
