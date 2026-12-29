import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/pdf/pdf_extraction_service.dart';
import 'package:omniforge/engines/pdf/windows_pdf_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/pdf_tools/pdf_jobs.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../support/fake_pdf_engine.dart';

class _ExtractPdfEngine extends FakePdfEngine {
  _ExtractPdfEngine({
    this.text = '',
    this.structuredPages = const <PdfTextPage>[],
  });

  String text;
  List<PdfTextPage> structuredPages;

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    await super.extractText(
      source,
      password: password,
      pageIndex: pageIndex,
      cancel: cancel,
    );
    return text;
  }

  @override
  Future<PdfStructuredText> extractStructured(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await super.extractStructured(source, password: password, cancel: cancel);
    return PdfStructuredText(pages: structuredPages);
  }
}

class _FakeExtractionService extends PdfExtractionService {
  _FakeExtractionService({
    required super.paths,
    this.imagesAvailableFlag = true,
    this.attachmentsAvailableFlag = true,
    this.imagesReason = 'Тест: mutool недоступен',
    this.attachmentsReason = 'Тест: qpdf недоступен',
    this.imageExtensions = const <String>[],
    this.entries = const <PdfAttachmentEntry>[],
    this.attachmentData = const <String, List<int>>{},
  });

  final bool imagesAvailableFlag;
  final bool attachmentsAvailableFlag;
  final String imagesReason;
  final String attachmentsReason;
  final List<String> imageExtensions;
  final List<PdfAttachmentEntry> entries;
  final Map<String, List<int>> attachmentData;

  @override
  bool get imagesAvailable => imagesAvailableFlag;

  @override
  bool get attachmentsAvailable => attachmentsAvailableFlag;

  @override
  String get imagesUnavailableReason => imagesReason;

  @override
  String get attachmentsUnavailableReason => attachmentsReason;

  @override
  Future<List<PdfExtractedImage>> extractImages(
    File source, {
    required Directory workDir,
    String? password,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    await workDir.create(recursive: true);
    final dir = Directory(p.join(workDir.path, 'fake_images'));
    await dir.create(recursive: true);
    final result = <PdfExtractedImage>[];
    for (var i = 0; i < imageExtensions.length; i++) {
      final name =
          'image-${(i + 1).toString().padLeft(4, '0')}${imageExtensions[i]}';
      final file = File(p.join(dir.path, name));
      await file.writeAsBytes(<int>[0x89, 0x50, 0x4E, 0x47, i], flush: true);
      result.add(PdfExtractedImage(file: file, sourceName: name));
    }
    return result;
  }

  @override
  Future<List<PdfAttachmentEntry>> listAttachments(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    return entries;
  }

  @override
  Future<int> extractAttachment(
    File source,
    String key,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final data = attachmentData[key] ?? const <int>[];
    await target.parent.create(recursive: true);
    await target.writeAsBytes(data, flush: true);
    return data.length;
  }
}

class _ExtractHarness {
  _ExtractHarness._({
    required this.sandbox,
    required this.inputDir,
    required this.outputDir,
    required this.tempManager,
    required this.database,
    required this.queue,
    required this.fakeEngine,
  });

  final Directory sandbox;
  final Directory inputDir;
  final Directory outputDir;
  final TempFileManager tempManager;
  final AppDatabase database;
  final JobQueueService queue;
  final _ExtractPdfEngine fakeEngine;
  int _counter = 0;

  static Future<_ExtractHarness> create({
    String text = '',
    List<PdfTextPage> structuredPages = const <PdfTextPage>[],
    PdfExtractionService? extractionService,
    bool fakeImagesAvailable = true,
    bool fakeAttachmentsAvailable = true,
    String fakeImagesReason = 'Тест: mutool недоступен',
    String fakeAttachmentsReason = 'Тест: qpdf недоступен',
    List<String> fakeImageExtensions = const <String>[],
    List<PdfAttachmentEntry> fakeEntries = const <PdfAttachmentEntry>[],
    Map<String, List<int>> fakeAttachmentData = const <String, List<int>>{},
    PdfEngine? engineOverride,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_pdf_extract_',
    );
    final inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    final outputDir = Directory(p.join(sandbox.path, 'output'))
      ..createSync(recursive: true);
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final database = AppDatabase.memory();
    final enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    final modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    final fakeEngine = _ExtractPdfEngine(
      text: text,
      structuredPages: structuredPages,
    );
    final engine = engineOverride ?? fakeEngine;
    final service =
        extractionService ??
        _FakeExtractionService(
          paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
          imagesAvailableFlag: fakeImagesAvailable,
          attachmentsAvailableFlag: fakeAttachmentsAvailable,
          imagesReason: fakeImagesReason,
          attachmentsReason: fakeAttachmentsReason,
          imageExtensions: fakeImageExtensions,
          entries: fakeEntries,
          attachmentData: fakeAttachmentData,
        );
    final queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerPdfJobHandlers(queue, engine, extractionService: service);
    return _ExtractHarness._(
      sandbox: sandbox,
      inputDir: inputDir,
      outputDir: outputDir,
      tempManager: tempManager,
      database: database,
      queue: queue,
      fakeEngine: fakeEngine,
    );
  }

  Future<File> writeFile(String name, List<int> bytes) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final id = await queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'pdfextract_${_counter++}'),
    );
    final deadline = DateTime.now().add(timeout);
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

  Future<List<JobLog>> logsOf(String jobId) async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return database.jobLogsFor(jobId);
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
  if (raw is! List) return const <String>[];
  return raw.map((item) => '$item').toList(growable: false);
}

Map<String, Object?> _metrics(Job job) {
  final raw = _result(job)['metrics'];
  if (raw is! Map) return const <String, Object?>{};
  return raw.map((key, value) => MapEntry('$key', value));
}

PdfStructuredText _sampleStructured() {
  return const PdfStructuredText(
    pages: <PdfTextPage>[
      PdfTextPage(
        pageIndex: 0,
        width: 595,
        height: 842,
        lines: <PdfTextLine>[
          PdfTextLine(
            pageIndex: 0,
            text: 'Товар',
            x: 40,
            y: 100,
            width: 40,
            height: 10,
          ),
          PdfTextLine(
            pageIndex: 0,
            text: 'Кол-во',
            x: 200,
            y: 100,
            width: 40,
            height: 10,
          ),
          PdfTextLine(
            pageIndex: 0,
            text: 'Цена',
            x: 300,
            y: 100,
            width: 30,
            height: 10,
          ),
          PdfTextLine(
            pageIndex: 0,
            text: 'Товар    2    100',
            x: 40,
            y: 120,
            width: 200,
            height: 10,
          ),
        ],
      ),
    ],
  );
}

Future<Uint8List> _buildImagePdf() async {
  final pngImage = img.Image(width: 40, height: 30, numChannels: 3);
  img.fill(pngImage, color: img.ColorRgb8(200, 60, 40));
  final pngBytes = img.encodePng(pngImage);
  final jpgImage = img.Image(width: 32, height: 24, numChannels: 3);
  img.fill(jpgImage, color: img.ColorRgb8(20, 90, 200));
  final jpgBytes = img.encodeJpg(jpgImage, quality: 80);
  final doc = pw.Document(compress: false);
  doc.addPage(
    pw.Page(
      pageFormat: const PdfPageFormat(300, 200),
      build: (_) => pw.Column(
        children: <pw.Widget>[
          pw.Text('Extract test text'),
          pw.Image(pw.MemoryImage(pngBytes), width: 40, height: 30),
          pw.Image(pw.MemoryImage(jpgBytes), width: 32, height: 24),
        ],
      ),
    ),
  );
  return doc.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final realPaths = SidecarPaths.locate();
  final realEngine = WindowsPdfEngine(paths: realPaths);
  final realService = PdfExtractionService(paths: realPaths);
  final realAvailable =
      Platform.isWindows &&
      realEngine.isInstalled &&
      realService.imagesAvailable &&
      realService.attachmentsAvailable;
  final realSkipReason = realAvailable ? null : 'mutool/qpdf не установлены';

  group('pdf.extract (fake engine/service)', () {
    test('text + tables: TXT/MD/CSV, метрики, повтор без перезаписи', () async {
      final h = await _ExtractHarness.create(
        text: 'Первая страница\fВторая <страница>',
        structuredPages: _sampleStructured().pages,
      );
      addTearDown(h.dispose);
      final source = await h.writeFile('документ.pdf', <int>[0x25, 0x50, 0x2D]);
      final original = await source.readAsBytes();
      final job = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': <String>['text', 'tables'],
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(3));
      expect(outputs.map((path) => p.basename(path)).toSet(), <String>{
        'документ_extract.txt',
        'документ_extract.md',
        'документ_tables.csv',
      });
      expect(
        await File(p.join(h.outputDir.path, 'документ_extract.txt'))
            .readAsString(),
        'Первая страница\n\f\nВторая <страница>\n',
      );
      expect(
        await File(p.join(h.outputDir.path, 'документ_extract.md'))
            .readAsString(),
        '# документ\n\nПервая страница\n\n---\n\nВторая <страница>\n',
      );
      final csvBytes = await File(
        p.join(h.outputDir.path, 'документ_tables.csv'),
      ).readAsBytes();
      expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final csv = utf8.decode(csvBytes);
      expect(csv, startsWith('page,row,column_1,column_2,column_3\r\n'));
      expect(csv, contains('1,1,Товар,Кол-во,Цена\r\n'));
      expect(csv, contains('1,2,Товар,2,100\r\n'));
      expect(await source.readAsBytes(), original);

      final metrics = _metrics(job);
      expect(metrics['parts'], <String>['text', 'tables']);
      expect(metrics['text_files'], 2);
      expect(metrics['text_pages'], 2);
      expect(metrics['tables'], 1);
      expect(metrics['table_rows'], 2);
      expect(metrics['table_columns'], 3);
      expect(job.bytesIn, original.length);
      var expectedBytes = 0;
      for (final path in outputs) {
        expectedBytes += await File(path).length();
      }
      expect(job.bytesOut, expectedBytes);
      expect(metrics['bytes_out'], expectedBytes);
      h.expectTempCleaned();

      final second = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': <String>['text', 'tables'],
      });
      expect(_outputs(second).map((path) => p.basename(path)).toSet(), <String>{
        'документ_extract_2.txt',
        'документ_extract_2.md',
        'документ_tables_2.csv',
      });
      h.expectTempCleaned();
    });

    test(
      'все части по умолчанию: безопасные имена, уникализация, без обхода',
      () async {
        const evilKey = r'..\..\evil.txt';
        final h = await _ExtractHarness.create(
          text: 'Текст PDF',
          fakeImageExtensions: const <String>['.png', '.jpg'],
          fakeEntries: const <PdfAttachmentEntry>[
            PdfAttachmentEntry(key: evilKey),
            PdfAttachmentEntry(key: 'отчёт.pdf'),
          ],
          fakeAttachmentData: <String, List<int>>{
            evilKey: <int>[1, 2, 3, 4],
            'отчёт.pdf': utf8.encode('вложение'),
          },
        );
        addTearDown(h.dispose);
        final source = await h.writeFile('pack.pdf', <int>[9, 9, 9]);
        final imageSlot = File(p.join(h.outputDir.path, 'pack_image_0001.png'))
          ..writeAsStringSync('old-image');
        final attachSlot = File(
          p.join(h.outputDir.path, 'pack_attachment_evil.txt'),
        )..writeAsStringSync('old-attach');

        final job = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
        });
        final outputs = _outputs(job);
        expect(outputs, hasLength(6));
        final names = outputs.map((path) => p.basename(path)).toList();
        expect(
          names,
          containsAll(<String>[
            'pack_extract.txt',
            'pack_extract.md',
            'pack_image_0001_2.png',
            'pack_image_0002.jpg',
            'pack_attachment_evil_2.txt',
            'pack_attachment_отчёт.pdf',
          ]),
        );
        for (final path in outputs) {
          expect(p.isWithin(h.outputDir.path, path), isTrue, reason: path);
        }
        expect(File(p.join(h.sandbox.path, 'evil.txt')).existsSync(), isFalse);
        expect(File(p.join(h.inputDir.path, 'evil.txt')).existsSync(), isFalse);
        expect(imageSlot.readAsStringSync(), 'old-image');
        expect(attachSlot.readAsStringSync(), 'old-attach');
        expect(
          await File(p.join(h.outputDir.path, 'pack_image_0001_2.png'))
              .readAsBytes(),
          <int>[0x89, 0x50, 0x4E, 0x47, 0],
        );
        expect(
          await File(p.join(h.outputDir.path, 'pack_image_0002.jpg'))
              .readAsBytes(),
          <int>[0x89, 0x50, 0x4E, 0x47, 1],
        );
        expect(
          await File(p.join(h.outputDir.path, 'pack_attachment_evil_2.txt'))
              .readAsBytes(),
          <int>[1, 2, 3, 4],
        );
        expect(
          await File(p.join(h.outputDir.path, 'pack_attachment_отчёт.pdf'))
              .readAsBytes(),
          utf8.encode('вложение'),
        );
        final metrics = _metrics(job);
        expect(metrics['images'], 2);
        expect(metrics['attachments'], 2);
        expect((metrics['attachment_names']! as List).length, 2);
        h.expectTempCleaned();
      },
    );

    test(
      'частичный успех: пустой текст + изображения, пустые таблицы не пишутся',
      () async {
        final h = await _ExtractHarness.create(
          text: '  \f \n',
          structuredPages: const <PdfTextPage>[
            PdfTextPage(
              pageIndex: 0,
              width: 595,
              height: 842,
              lines: <PdfTextLine>[
                PdfTextLine(
                  pageIndex: 0,
                  text: 'Один столбец',
                  x: 40,
                  y: 100,
                  width: 120,
                  height: 10,
                ),
                PdfTextLine(
                  pageIndex: 0,
                  text: 'Ещё строка',
                  x: 40,
                  y: 120,
                  width: 120,
                  height: 10,
                ),
              ],
            ),
          ],
          fakeImageExtensions: const <String>['.png'],
        );
        addTearDown(h.dispose);
        final source = await h.writeFile('scan.pdf', <int>[1]);
        final job = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text', 'images'],
        });
        expect(_outputs(job), hasLength(1));
        expect(p.basename(_outputs(job).single), 'scan_image_0001.png');
        final logs = await h.logsOf(job.id);
        expect(
          logs.any(
            (log) =>
                log.level == 'warn' &&
                log.message.contains('не найден текстовый слой'),
          ),
          isTrue,
        );
        final metrics = _metrics(job);
        expect(metrics['text_chars'], 0);
        expect(metrics['images'], 1);
        h.expectTempCleaned();

        // Текст есть, таблиц нет: CSV не создаётся, предупреждение в логе.
        h.fakeEngine.text = 'Есть текст';
        final withText = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text', 'tables'],
        });
        expect(_outputs(withText), hasLength(2));
        expect(
          _outputs(withText).any((path) => path.endsWith('.csv')),
          isFalse,
        );
        expect(_metrics(withText)['tables'], 0);
        final logs2 = await h.logsOf(withText.id);
        expect(
          logs2.any(
            (log) =>
                log.level == 'warn' &&
                log.message.contains('не найдено таблиц'),
          ),
          isTrue,
        );
        h.expectTempCleaned();
      },
    );

    test(
      'только text/tables и ничего не извлечено → EngineException',
      () async {
        final h = await _ExtractHarness.create(
          text: ' \f ',
          structuredPages: const <PdfTextPage>[
            PdfTextPage(
              pageIndex: 0,
              width: 595,
              height: 842,
              lines: <PdfTextLine>[
                PdfTextLine(
                  pageIndex: 0,
                  text: 'Один столбец',
                  x: 40,
                  y: 100,
                  width: 120,
                  height: 10,
                ),
              ],
            ),
          ],
        );
        addTearDown(h.dispose);
        final source = await h.writeFile('empty.pdf', <int>[1]);
        final textOnly = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text'],
        }, expectDone: false);
        expect(textOnly.status, JobStatus.failed);
        expect(textOnly.error ?? '', contains('не найден текстовый слой'));

        final tablesOnly = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['tables'],
        }, expectDone: false);
        expect(tablesOnly.status, JobStatus.failed);
        expect(tablesOnly.error ?? '', contains('не найдено таблиц'));

        final both = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text', 'tables'],
        }, expectDone: false);
        expect(both.status, JobStatus.failed);
        expect(
          both.error ?? '',
          contains('не найден текстовый слой и таблицы'),
        );
        expect(h.outputDir.listSync(), isEmpty);
        h.expectTempCleaned();
      },
    );

    test(
      'недоступные images/attachments: ошибка или пропуск с предупреждением',
      () async {
        final h = await _ExtractHarness.create(
          text: 'Есть текст',
          fakeImagesAvailable: false,
          fakeAttachmentsAvailable: false,
          fakeImagesReason: 'Тест: mutool недоступен',
          fakeAttachmentsReason: 'Тест: qpdf недоступен',
        );
        addTearDown(h.dispose);
        final source = await h.writeFile('doc.pdf', <int>[1]);
        final imagesOnly = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['images'],
        }, expectDone: false);
        expect(imagesOnly.status, JobStatus.failed);
        expect(imagesOnly.error ?? '', contains('mutool недоступен'));

        final attachmentsOnly = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['attachments'],
        }, expectDone: false);
        expect(attachmentsOnly.status, JobStatus.failed);
        expect(attachmentsOnly.error ?? '', contains('qpdf недоступен'));

        final mixed = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text', 'images', 'attachments'],
        });
        expect(_outputs(mixed), hasLength(2));
        final metrics = _metrics(mixed);
        expect(metrics['images_skipped'], isTrue);
        expect(metrics['attachments_skipped'], isTrue);
        final logs = await h.logsOf(mixed.id);
        expect(
          logs
              .where(
                (log) =>
                    log.level == 'warn' && log.message.contains('пропущена'),
              )
              .length,
          2,
        );
        h.expectTempCleaned();

        h.fakeEngine.text = ' \f ';
        final nothing = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['text', 'images'],
        }, expectDone: false);
        expect(nothing.status, JobStatus.failed);
        expect(
          nothing.error ?? '',
          contains('Не удалось извлечь ни одной части'),
        );
        h.expectTempCleaned();
      },
    );

    test(
      'Android: изображения и вложения через MethodChannel PDFBox',
      () async {
        const channel = MethodChannel(PdfExtractionService.androidChannelName);
        final calls = <MethodCall>[];
        final attachmentPayload = utf8.encode('вложение');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              calls.add(call);
              final args = (call.arguments as Map).cast<String, Object?>();
              switch (call.method) {
                case 'extractImages':
                  final outDir = Directory(args['outDir']! as String);
                  await File(p.join(outDir.path, 'image-0001.jpg'))
                      .writeAsBytes(<int>[0xFF, 0xD8, 0xFF, 0xD9], flush: true);
                  await File(p.join(outDir.path, 'image-0002.png'))
                      .writeAsBytes(<int>[0x89, 0x50, 0x4E, 0x47], flush: true);
                  return <String>['image-0001.jpg', 'image-0002.png'];
                case 'listAttachments':
                  return <String>['отчёт.txt'];
                case 'extractAttachment':
                  final target = File(args['target']! as String);
                  await target.writeAsBytes(attachmentPayload, flush: true);
                  return attachmentPayload.length;
                default:
                  throw StateError('Неожиданный метод ${call.method}');
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });
        final h = await _ExtractHarness.create(
          extractionService: PdfExtractionService(
            paths: SidecarPaths.locate(),
            channel: channel,
            isAndroidOverride: true,
          ),
        );
        addTearDown(h.dispose);
        final source = await h.writeFile('scan.pdf', <int>[1, 2, 3]);
        final job = await h.runJob('pdf.extract', <String, Object?>{
          'source': source.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['images', 'attachments'],
        });
        final outputs = _outputs(job);
        expect(outputs.map((path) => p.basename(path)).toSet(), <String>{
          'scan_image_0001.jpg',
          'scan_image_0002.png',
          'scan_attachment_отчёт.txt',
        });
        expect(
          await File(p.join(h.outputDir.path, 'scan_image_0001.jpg'))
              .readAsBytes(),
          <int>[0xFF, 0xD8, 0xFF, 0xD9],
        );
        expect(
          await File(p.join(h.outputDir.path, 'scan_attachment_отчёт.txt'))
              .readAsBytes(),
          attachmentPayload,
        );
        expect(calls.map((call) => call.method).toSet(), <String>{
          'extractImages',
          'listAttachments',
          'extractAttachment',
        });
        final metrics = _metrics(job);
        expect(metrics['images'], 2);
        expect(metrics['attachments'], 1);
        h.expectTempCleaned();
      },
    );

    test('валидация входа pdf.extract', () async {
      final h = await _ExtractHarness.create(text: 'Текст');
      addTearDown(h.dispose);
      final source = await h.writeFile('doc.pdf', <int>[1]);
      final notDir = await h.writeFile('existing.txt', <int>[1]);

      final noOutput = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noOutput.status, JobStatus.failed);
      expect(noOutput.error ?? '', contains('outputDir'));

      final badPart = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': <String>['text', 'bogus'],
      }, expectDone: false);
      expect(badPart.status, JobStatus.failed);
      expect(badPart.error ?? '', contains('Неизвестная часть извлечения'));

      final emptyParts = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': <String>[],
      }, expectDone: false);
      expect(emptyParts.status, JobStatus.failed);
      expect(emptyParts.error ?? '', contains('Не заданы части извлечения'));

      final partsNotList = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': 'text',
      }, expectDone: false);
      expect(partsNotList.status, JobStatus.failed);
      expect(partsNotList.error ?? '', contains('должен быть массивом'));

      final outputIsFile = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': notDir.path,
      }, expectDone: false);
      expect(outputIsFile.status, JobStatus.failed);
      expect(outputIsFile.error ?? '', contains('указывает на файл'));

      final missingSource = await h.runJob('pdf.extract', <String, Object?>{
        'source': p.join(h.inputDir.path, 'nope.pdf'),
        'outputDir': h.outputDir.path,
      }, expectDone: false);
      expect(missingSource.status, JobStatus.failed);
      expect(missingSource.error ?? '', contains('не найден'));
      h.expectTempCleaned();
    });
  });

  group('pdf.extract (реальные mutool/qpdf)', () {
    test('текст и изображения из реального PDF (mutool)', () async {
      final h = await _ExtractHarness.create(
        extractionService: PdfExtractionService(paths: realPaths),
        engineOverride: WindowsPdfEngine(paths: realPaths),
      );
      addTearDown(h.dispose);
      final source = await h.writeFile('scan.pdf', await _buildImagePdf());
      final original = await source.readAsBytes();
      final job = await h.runJob('pdf.extract', <String, Object?>{
        'source': source.path,
        'outputDir': h.outputDir.path,
        'parts': <String>['text', 'images'],
      });
      final outputs = _outputs(job);
      final txt = File(
        outputs.firstWhere((path) => path.endsWith('_extract.txt')),
      );
      expect(p.basename(txt.path), 'scan_extract.txt');
      expect(await txt.readAsString(), contains('Extract test text'));
      final md = File(
        outputs.firstWhere((path) => path.endsWith('_extract.md')),
      );
      expect(await md.readAsString(), startsWith('# scan\n'));
      final images = outputs
          .where((path) => p.basename(path).contains('_image_'))
          .toList();
      expect(images.length, greaterThanOrEqualTo(2));
      for (final path in images) {
        final bytes = await File(path).readAsBytes();
        expect(bytes.length, greaterThan(0));
        final isPng =
            bytes.length > 4 &&
            bytes[0] == 0x89 &&
            bytes[1] == 0x50 &&
            bytes[2] == 0x4E &&
            bytes[3] == 0x47;
        final isJpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
        expect(
          isPng || isJpeg,
          isTrue,
          reason: 'Неожиданный формат ${p.basename(path)}',
        );
        expect(p.extension(path).toLowerCase(), anyOf('.png', '.jpg', '.jpeg'));
        expect(p.isWithin(h.outputDir.path, path), isTrue);
        expect(
          p.basename(path),
          matches(RegExp(r'^scan_image_\d{4}(_\d+)?\.(png|jpg)$')),
        );
      }
      expect(_metrics(job)['images'], images.length);
      expect(_metrics(job)['text_files'], 2);
      expect(await source.readAsBytes(), original);
      h.expectTempCleaned();
    }, skip: realSkipReason);

    test(
      'вложение из реального PDF (qpdf): байт-в-байт и без перезаписи',
      () async {
        final h = await _ExtractHarness.create(
          extractionService: PdfExtractionService(paths: realPaths),
          engineOverride: WindowsPdfEngine(paths: realPaths),
        );
        addTearDown(h.dispose);
        final basePdf = await h.writeFile('base.pdf', await _buildImagePdf());
        final payload = Uint8List.fromList(<int>[
          0,
          1,
          2,
          255,
          254,
          0x50,
          0x4B,
          ...utf8.encode('вложение'),
        ]);
        final payloadFile = File(p.join(h.inputDir.path, 'payload.bin'));
        await payloadFile.writeAsBytes(payload, flush: true);
        final attached = File(p.join(h.inputDir.path, 'attached.pdf'));
        final addResult = await Process.run(realService.qpdfPath, <String>[
          basePdf.path,
          '--add-attachment',
          payloadFile.path,
          '--',
          attached.path,
        ]);
        expect(addResult.exitCode, 0, reason: '${addResult.stderr}');
        final originalAttached = await attached.readAsBytes();

        final preexisting = File(
          p.join(h.outputDir.path, 'attached_attachment_payload.bin'),
        );
        await preexisting.writeAsString('sentinel', flush: true);
        final job = await h.runJob('pdf.extract', <String, Object?>{
          'source': attached.path,
          'outputDir': h.outputDir.path,
          'parts': <String>['attachments'],
        });
        final outputs = _outputs(job);
        expect(outputs, hasLength(1));
        final output = File(outputs.single);
        expect(p.basename(output.path), 'attached_attachment_payload_2.bin');
        expect(await output.readAsBytes(), payload);
        expect(await preexisting.readAsString(), 'sentinel');
        expect(_metrics(job)['attachments'], 1);
        expect(await attached.readAsBytes(), originalAttached);
        h.expectTempCleaned();
      },
      skip: realSkipReason,
    );
  });
}
