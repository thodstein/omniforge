import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/convert/conversion_registry.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/markdown/markdown.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/office/libreoffice_engine.dart';
import 'package:omniforge/engines/office/pandoc_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/convert/convert_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_stage5_engines.dart';

Map<String, Object?> _result(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String, Object?>{};
  final decoded = jsonDecode(raw);
  return decoded is Map
      ? decoded.map((key, value) => MapEntry('$key', value))
      : const <String, Object?>{};
}

List<String> _outputs(Job job) {
  final raw = _result(job)['outputs'];
  return raw is List ? raw.map((item) => '$item').toList() : const <String>[];
}

Map<String, Object?> _metrics(Job job) {
  final raw = _result(job)['metrics'];
  return raw is Map
      ? raw.map((key, value) => MapEntry('$key', value))
      : const <String, Object?>{};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Реальные Pandoc и LibreOffice: Markdown в/из DOCX/PPTX/HTML, '
    'таблицы, legacy DOC/ODS/ODP',
    () async {
      PdfFonts.loader = (asset) async =>
          ByteData.sublistView(await File(asset).readAsBytes());
      PdfFonts.resetCache();
      final paths = SidecarPaths.locate();
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_md_real_',
      );
      final inputDir = Directory(p.join(sandbox.path, 'input'))
        ..createSync(recursive: true);
      final tempRoot = Directory(p.join(sandbox.path, 'tmp'))
        ..createSync(recursive: true);
      final database = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final pandoc = PandocEngine(paths: paths, tempRoot: tempRoot);
      final libreOffice = LibreOfficeEngine(paths: paths, tempRoot: tempRoot);
      final queue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      final enginesDir = Directory(p.join(sandbox.path, 'engines'))
        ..createSync(recursive: true);
      final modelsDir = Directory(p.join(sandbox.path, 'models'))
        ..createSync(recursive: true);
      registerStage5JobHandlers(
        queue,
        libreOffice: libreOffice,
        pandoc: pandoc,
        djvuLibre: FakeDocumentConvertEngine(
          id: 'djvulibre',
          targetFormats: const <String>['pdf', 'tiff'],
        ),
        mediaEngine: FakeMediaEngine(),
        archiveEngine: FakeArchiveEngine(),
        whisperEngine: FakeWhisperEngine(
          paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
        ),
      );
      addTearDown(() async {
        queue.dispose();
        await database.close();
        PdfFonts.resetCache();
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      if (!pandoc.isInstalled || !libreOffice.isInstalled) {
        // На Linux CI внешние движки отсутствуют — тест честно пропускается.
        return;
      }

      var counter = 0;
      Future<Job> run(String kind, Map<String, Object?> input) async {
        final id = await queue.enqueue(
          JobRequest(kind: kind, input: input, id: 'mdreal_${counter++}'),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (true) {
          final job = await database.jobById(id);
          if (job != null && JobStatus.finished.contains(job.status)) {
            return job;
          }
          if (DateTime.now().isAfter(deadline)) {
            fail('Задание $id не завершилось вовремя');
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }

      Future<Job> convert(File source, String targetFormat) {
        return run('convert.file', <String, Object?>{
          'source': source.path,
          'targetFormat': targetFormat,
        });
      }

      const markdown = '''
# Доклад OmniForge

Вводный абзац с **жирным** и *курсивом*.

## Список

- Пункт 1
- Пункт 2

## Таблица

| Имя | Сумма |
| --- | ---: |
| Иван | 100 |
| Пётр | 250 |
''';
      final mdFile = File(p.join(inputDir.path, 'report.md'))
        ..writeAsStringSync(markdown);

      // 1) Markdown → DOCX (реальный Pandoc) → Markdown (реальный Pandoc).
      final docxJob = await convert(mdFile, 'docx');
      expect(docxJob.status, JobStatus.done, reason: docxJob.error);
      expect(_metrics(docxJob)['converter'], ConverterIds.pandoc);
      final docxFile = File(_outputs(docxJob).first);
      expect(docxFile.lengthSync(), greaterThan(1000));
      final docxMdJob = await convert(docxFile, 'md');
      expect(docxMdJob.status, JobStatus.done, reason: docxMdJob.error);
      final docxMd = await File(_outputs(docxMdJob).first).readAsString();
      expect(docxMd, contains('Доклад OmniForge'));
      expect(docxMd, contains('жирным'));
      expect(docxMd, contains('Пункт 1'));
      expect(docxMd, contains('Иван'));

      // 2) Markdown → PPTX (реальный Pandoc) → Markdown (реальный Pandoc и
      // чистый Dart-ридер PPTX на тех же байтах).
      final pptxJob = await convert(mdFile, 'pptx');
      expect(pptxJob.status, JobStatus.done, reason: pptxJob.error);
      expect(_metrics(pptxJob)['converter'], ConverterIds.pandoc);
      final pptxFile = File(_outputs(pptxJob).first);
      expect(pptxFile.lengthSync(), greaterThan(1000));
      final pptxMdJob = await convert(pptxFile, 'md');
      expect(pptxMdJob.status, JobStatus.done, reason: pptxMdJob.error);
      final pptxMd = await File(_outputs(pptxMdJob).first).readAsString();
      expect(pptxMd, contains('Доклад OmniForge'));
      expect(pptxMd, contains('Пункт 1'));
      final dartPptxMd = PptxToMarkdown.convert(pptxFile.readAsBytesSync());
      expect(dartPptxMd, contains('Пункт 1'));
      expect(dartPptxMd, contains('Иван'));

      // 2b) Чистый Dart PPTX-писатель: реальные LibreOffice и Pandoc
      // открывают сгенерированную презентацию и читают содержимое.
      final dartPptxFile = File(p.join(inputDir.path, 'dart_slides.pptx'))
        ..writeAsBytesSync(
          MarkdownConverter.toPptx(markdown, title: 'Доклад OmniForge'),
        );
      final dartPptxPdf = File(p.join(inputDir.path, 'dart_slides.pdf'));
      await libreOffice.convert(
        dartPptxFile,
        dartPptxPdf,
        targetFormat: 'pdf',
        sourceFormat: 'pptx',
      );
      final dartPdfBytes = await dartPptxPdf.readAsBytes();
      expect(ascii.decode(dartPdfBytes.sublist(0, 5)), '%PDF-');
      expect(dartPdfBytes.length, greaterThan(1000));
      final dartPptxRead = await convert(dartPptxFile, 'md');
      expect(dartPptxRead.status, JobStatus.done, reason: dartPptxRead.error);
      final dartPptxReadMd = await File(_outputs(dartPptxRead).first)
          .readAsString();
      expect(dartPptxReadMd, contains('Доклад OmniForge'));
      expect(dartPptxReadMd, contains('Пункт 1'));

      // 3) HTML → Markdown (реальный Pandoc).
      final htmlFile = File(p.join(inputDir.path, 'page.html'))
        ..writeAsStringSync(
          '<html><body><h1>Веб</h1><p><strong>Жирный</strong> текст</p>'
          '<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>'
          '</body></html>',
        );
      final htmlMdJob = await convert(htmlFile, 'md');
      expect(htmlMdJob.status, JobStatus.done, reason: htmlMdJob.error);
      expect(_metrics(htmlMdJob)['converter'], ConverterIds.pandoc);
      final htmlMd = await File(_outputs(htmlMdJob).first).readAsString();
      expect(htmlMd, contains('Веб'));
      expect(htmlMd, contains('**Жирный**'));
      expect(htmlMd, contains('| 1'));

      // 4) XLSX → Markdown (чистый Dart, приоритетнее Pandoc).
      final xlsx = File(p.join(inputDir.path, 'table.xlsx'))
        ..writeAsBytesSync(
          XlsxWriter.write(
            sheets: <XlsxSheet>[
              XlsxSheet(
                name: 'Продажи',
                rows: <List<Object?>>[
                  <Object?>['Товар', 'Сумма'],
                  <Object?>['Альфа', 100],
                  <Object?>['Бета', 250],
                ],
              ),
            ],
          ),
        );
      final xlsxMdJob = await convert(xlsx, 'md');
      expect(xlsxMdJob.status, JobStatus.done, reason: xlsxMdJob.error);
      expect(_metrics(xlsxMdJob)['converter'], ConverterIds.markdown);
      final xlsxMd = await File(_outputs(xlsxMdJob).first).readAsString();
      expect(xlsxMd, contains('| Товар | Сумма |'));
      expect(xlsxMd, contains('| Альфа | 100 |'));

      // 5) Legacy DOC/ODS/ODP через LibreOffice → промежуточный формат →
      // чистый Dart-конвертер в Markdown.
      final docFile = File(p.join(inputDir.path, 'legacy.doc'));
      await libreOffice.convert(
        docxFile,
        docFile,
        targetFormat: 'doc',
        sourceFormat: 'docx',
      );
      final docJob = await convert(docFile, 'md');
      expect(docJob.status, JobStatus.done, reason: docJob.error);
      expect(_metrics(docJob)['converter'], ConverterIds.libreOfficeMarkdown);
      final docMd = await File(_outputs(docJob).first).readAsString();
      expect(docMd, contains('Доклад OmniForge'));
      expect(docMd, contains('жирным'));
      expect(docMd, contains('Пункт 1'));

      final odsFile = File(p.join(inputDir.path, 'legacy.ods'));
      await libreOffice.convert(
        xlsx,
        odsFile,
        targetFormat: 'ods',
        sourceFormat: 'xlsx',
      );
      final odsJob = await convert(odsFile, 'md');
      expect(odsJob.status, JobStatus.done, reason: odsJob.error);
      expect(_metrics(odsJob)['converter'], ConverterIds.libreOfficeMarkdown);
      final odsMd = await File(_outputs(odsJob).first).readAsString();
      expect(odsMd, contains('| Альфа | 100 |'));

      final odpFile = File(p.join(inputDir.path, 'legacy.odp'));
      await libreOffice.convert(
        pptxFile,
        odpFile,
        targetFormat: 'odp',
        sourceFormat: 'pptx',
      );
      final odpJob = await convert(odpFile, 'md');
      expect(odpJob.status, JobStatus.done, reason: odpJob.error);
      expect(_metrics(odpJob)['converter'], ConverterIds.libreOfficeMarkdown);
      final odpMd = await File(_outputs(odpJob).first).readAsString();
      expect(odpMd, contains('Доклад OmniForge'));
      expect(odpMd, contains('Пункт 1'));

      // Исходный Markdown не изменён.
      expect(mdFile.readAsStringSync(), markdown);
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
