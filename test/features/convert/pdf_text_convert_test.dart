import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:archive/archive.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/markdown/markdown.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/convert/convert_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_pdf_engine.dart';
import '../../support/fake_stage5_engines.dart';
import 'convert_job_harness.dart';

class _TextFakePdfEngine extends FakePdfEngine {
  _TextFakePdfEngine({required this.text});

  String text;
  String? lastPassword;

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    lastPassword = password;
    await super.extractText(
      source,
      password: password,
      pageIndex: pageIndex,
      cancel: cancel,
    );
    return text;
  }
}

class _PdfConvertHarness {
  _PdfConvertHarness._({
    required this.sandbox,
    required this.inputDir,
    required this.tempManager,
    required this.database,
    required this.queue,
  });

  final Directory sandbox;
  final Directory inputDir;
  final TempFileManager tempManager;
  final AppDatabase database;
  final JobQueueService queue;
  int _counter = 0;

  static Future<_PdfConvertHarness> create({PdfEngine? pdfEngine}) async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_pdf_convert_',
    );
    final inputDir = Directory(p.join(sandbox.path, 'input'));
    await inputDir.create(recursive: true);
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final database = AppDatabase.memory();
    final enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    final modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    final queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerStage5JobHandlers(
      queue,
      libreOffice: FakeDocumentConvertEngine(id: 'libreoffice'),
      pandoc: FakeDocumentConvertEngine(id: 'pandoc'),
      djvuLibre: FakeDocumentConvertEngine(id: 'djvulibre'),
      mediaEngine: FakeMediaEngine(),
      archiveEngine: FakeArchiveEngine(),
      whisperEngine: FakeWhisperEngine(
        paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
      ),
      pdfEngine: pdfEngine,
    );
    return _PdfConvertHarness._(
      sandbox: sandbox,
      inputDir: inputDir,
      tempManager: tempManager,
      database: database,
      queue: queue,
    );
  }

  Future<File> writeFile(String name, List<int> bytes) async {
    final file = File(p.join(inputDir.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
  }) async {
    final id = await queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'pdfconvert_${_counter++}'),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      final job = await database.jobById(id);
      if (job != null && JobStatus.finished.contains(job.status)) {
        if (expectDone) {
          expect(job.status, JobStatus.done, reason: job.error);
        }
        return job;
      }
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $id не завершилось вовремя');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  void expectTempCleaned() {
    final entries = tempManager.rootDir.existsSync()
        ? tempManager.rootDir.listSync()
        : const <FileSystemEntity>[];
    expect(entries, isEmpty, reason: 'Временный каталог задания не очищен');
  }

  Future<void> dispose() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  }
}

void main() {
  late _PdfConvertHarness h;
  late _TextFakePdfEngine engine;
  late File source;
  var harnessDisposed = false;

  setUp(() async {
    harnessDisposed = false;
    engine = _TextFakePdfEngine(
      text:
          'Первая <строка> & "цитата"\r\nВторая строка\r\n\f\r\nТретья строка',
    );
    h = await _PdfConvertHarness.create(pdfEngine: engine);
    source = await h.writeFile('report.pdf', <int>[0x25, 0x50, 0x44, 0x46]);
  });

  tearDown(() async {
    if (!harnessDisposed) await h.dispose();
  });

  test('convert.file: PDF → TXT (страницы через form feed)', () async {
    final original = await source.readAsBytes();
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'txt',
    });
    final output = jobOutputs(job).single;
    expect(p.basename(output), 'report.txt');
    expect(
      await File(output).readAsString(),
      'Первая <строка> & "цитата"\nВторая строка\n\f\nТретья строка\n',
    );
    expect(await source.readAsBytes(), original);
    expect(jobMetrics(job)['input_format'], 'pdf');
    expect(jobMetrics(job)['output_format'], 'txt');
    expect(jobMetrics(job)['converter'], 'pdf-text');
    expect(job.bytesIn, original.length);
    expect(job.bytesOut, await File(output).length());
    expect(
      engine.calls.any((call) => call['operation'] == 'extractText'),
      isTrue,
    );
    h.expectTempCleaned();
  });

  test('convert.file: PDF → MD (заголовок и разделитель страниц)', () async {
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'md',
    });
    final output = File(jobOutputs(job).single);
    expect(p.basename(output.path), 'report.md');
    expect(
      await output.readAsString(),
      '# report\n\nПервая <строка> & "цитата"\nВторая строка\n\n---\n\n'
      'Третья строка\n',
    );
    expect(jobMetrics(job)['output_format'], 'md');
    h.expectTempCleaned();
  });

  test('convert.file: PDF → HTML (экранирование и <hr>)', () async {
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'html',
      'password': 'secret-password',
    });
    final output = File(jobOutputs(job).single);
    expect(p.basename(output.path), 'report.html');
    final html = utf8.decode(await output.readAsBytes());
    expect(html, startsWith('<!doctype html>\n<html lang="ru">\n'));
    expect(html, contains('<meta charset="utf-8">'));
    expect(html, contains('<title>report</title>'));
    expect(
      html,
      contains(
        '<pre>Первая &lt;строка&gt; &amp; &quot;цитата&quot;\n'
        'Вторая строка</pre>',
      ),
    );
    expect(html, contains('<hr>'));
    expect(html, contains('<pre>Третья строка</pre>'));
    expect(html, isNot(contains('<строка>')));
    expect(engine.lastPassword, 'secret-password');
    expect(jobMetrics(job)['converter'], 'pdf-text');
    h.expectTempCleaned();
  });

  test(
    'convert.file: PDF → DOCX (Markdown → OOXML, текст и заголовок)',
    () async {
      final job = await h.runJob('convert.file', <String, Object?>{
        'source': source.path,
        'targetFormat': 'docx',
      });
      final output = File(jobOutputs(job).single);
      expect(p.basename(output.path), 'report.docx');
      final bytes = await output.readAsBytes();
      expect(String.fromCharCodes(bytes.sublist(0, 2)), 'PK');
      final markdown = DocxToMarkdown.convert(bytes);
      expect(markdown, contains('Вторая строка'));
      expect(markdown, contains('Третья строка'));
      expect(jobMetrics(job)['converter'], 'pdf-text');
      expect(jobMetrics(job)['output_format'], 'docx');
      h.expectTempCleaned();
    },
  );

  test('convert.file: PDF → EPUB (контейнер EPUB и текст страниц)', () async {
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'epub',
    });
    final output = File(jobOutputs(job).single);
    expect(p.basename(output.path), 'report.epub');
    final archive = ZipDecoder().decodeBytes(await output.readAsBytes());
    final files = archive.files.where((file) => file.isFile).toList();
    final names = files.map((file) => file.name).toList();
    expect(names, contains('META-INF/container.xml'));
    final content = files
        .map(
          (file) => utf8.decode(
            file.readBytes() ?? const <int>[],
            allowMalformed: true,
          ),
        )
        .join('\n');
    expect(content, contains('Третья строка'));
    expect(content, contains('Вторая строка'));
    expect(jobMetrics(job)['converter'], 'pdf-text');
    expect(jobMetrics(job)['output_format'], 'epub');
    h.expectTempCleaned();
  });

  test('convert.file: PDF → XLSX (лист на страницу, строки текста)', () async {
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'xlsx',
    });
    final output = File(jobOutputs(job).single);
    expect(p.basename(output.path), 'report.xlsx');
    final bytes = await output.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    String entry(String name) =>
        utf8.decode(archive.findFile(name)!.readBytes()!, allowMalformed: true);
    final workbook = entry('xl/workbook.xml');
    expect(workbook, contains('Страница 1'));
    expect(workbook, contains('Страница 2'));
    expect(entry('xl/worksheets/sheet1.xml'), contains('Вторая строка'));
    expect(entry('xl/worksheets/sheet2.xml'), contains('Третья строка'));
    final markdown = MarkdownConverter.fromXlsx(bytes);
    expect(markdown, contains('Третья строка'));
    expect(jobMetrics(job)['converter'], 'pdf-text');
    expect(jobMetrics(job)['output_format'], 'xlsx');
    h.expectTempCleaned();
  });

  test('convert.file: пустой текстовый слой → понятная ошибка', () async {
    engine.text = ' \r\n\f\t\f ';
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'txt',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(
      job.error ?? '',
      contains('В PDF не найден текстовый слой; используйте OCR'),
    );
    expect(File(p.join(h.inputDir.path, 'report.txt')).existsSync(), isFalse);
    h.expectTempCleaned();
  });

  test('convert.file: PDF-движок не установлен → недоступен', () async {
    engine.installed = false;
    final job = await h.runJob('convert.file', <String, Object?>{
      'source': source.path,
      'targetFormat': 'md',
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('Нет доступного конвертера'));
    expect(job.error ?? '', contains('PDF-движок недоступен'));
    h.expectTempCleaned();
  });

  test('convert.file: pdfEngine не передан → маршрут недоступен', () async {
    harnessDisposed = true;
    await h.dispose();
    final local = await _PdfConvertHarness.create(pdfEngine: null);
    try {
      final localSource = await local.writeFile('doc.pdf', <int>[1, 2, 3]);
      final job = await local.runJob('convert.file', <String, Object?>{
        'source': localSource.path,
        'targetFormat': 'html',
      }, expectDone: false);
      expect(job.status, JobStatus.failed);
      expect(job.error ?? '', contains('PDF-движок недоступен'));
      local.expectTempCleaned();
    } finally {
      await local.dispose();
    }
  });
}
