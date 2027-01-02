import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/ocr/ocr_history.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/qr/qr_codec.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/ocr/ocr_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_image_engine.dart';
import '../../support/fake_ocr_engine.dart';
import '../../support/fake_pdf_engine.dart';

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

Uint8List _buildZip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _pngBytes(int seed) {
  final image = img.Image(width: 8, height: 8, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(seed & 0xFF, 128, 64));
  return img.encodePng(image);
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
    <dc:title>Книга для OCR</dc:title>
    <dc:language>ru</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="img1" href="images/page.png" media-type="image/png"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>''';

const String _epubCh1 = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <head><title>Глава</title></head>
  <body>
    <p><img src="../images/page.png" alt="Страница"/></p>
  </body>
</html>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory inputDir;
  late TempFileManager tempManager;
  late AppDatabase database;
  late JobQueueService queue;
  late FakeOcrEngine ocr;
  late FakePdfEngine pdf;
  late FakeImageEngine imageEngine;
  var idCounter = 0;

  setUp(() async {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
    sandbox = await Directory.systemTemp.createTemp('omniforge_ocr_extra_');
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    ocr = FakeOcrEngine();
    pdf = FakePdfEngine();
    imageEngine = FakeImageEngine();
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerOcrJobHandlers(
      queue,
      ocrEngine: ocr,
      pdfEngine: pdf,
      imageEngine: imageEngine,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<File> writeInput(String name, List<int> bytes) async {
    final file = File(p.join(inputDir.path, name));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'extra_${idCounter++}'),
    );
  }

  Future<Job> waitFinished(
    String jobId, {
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final job = await database.jobById(jobId);
      if (job != null && JobStatus.finished.contains(job.status)) return job;
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $jobId не завершилось вовремя (${job?.status})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
  }) async {
    final id = await enqueue(kind, input);
    final job = await waitFinished(id);
    if (expectDone) {
      expect(job.status, JobStatus.done, reason: job.error);
    }
    return job;
  }

  group('ocr.barcodes', () {
    test('QR на изображении → JSON + TXT, points и metrics', () async {
      const payload = 'BARCODE-JOB-QR-2027';
      final source = await writeInput(
        'qr.png',
        QrCodec.encodePng(payload, scale: 8),
      );
      final job = await runJob('ocr.barcodes', <String, Object?>{
        'source': source.path,
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(2));
      final jsonPath = outputs.firstWhere(
        (path) => path.endsWith('_barcodes.json'),
      );
      final txtPath = outputs.firstWhere(
        (path) => path.endsWith('_barcodes.txt'),
      );
      expect(p.basename(jsonPath), 'qr_barcodes.json');
      expect(p.basename(txtPath), 'qr_barcodes.txt');

      final json = jsonDecode(await File(jsonPath).readAsString()) as Map;
      expect(json['total'], 1);
      final pages = json['pages'] as List;
      expect(pages, hasLength(1));
      final page = pages.single as Map;
      expect(page['page'], 1);
      expect(page['image'], 'qr.png');
      final codes = page['codes'] as List;
      expect(codes, hasLength(1));
      final code = codes.single as Map;
      expect(code['text'], payload);
      expect(code['format'], 'qrCode');
      final points = code['points'] as List;
      expect(points, hasLength(4));
      for (final point in points) {
        expect(point, isA<List>());
        expect((point as List), hasLength(2));
        expect(point[0], isA<num>());
        expect(point[1], isA<num>());
      }

      final txt = await File(txtPath).readAsString();
      expect(txt, 'qrCode\t$payload\n');

      final metrics = _metrics(job);
      expect(metrics['pages'], 1);
      expect(metrics['images'], 1);
      expect(metrics['codes'], 1);
      expect(metrics['formats'], 1);
      expect(metrics['barcode_formats'], <String, Object?>{'qrCode': 1});
      expect(metrics['engine'], 'zxing-cpp');
      expect(metrics['files'], 1);
    });

    test(
      'фильтр formats отсекает неподходящие коды: codes 0, только JSON',
      () async {
        final source = await writeInput(
          'qr.png',
          QrCodec.encodePng('FILTER-JOB-QR', scale: 8),
        );
        final job = await runJob('ocr.barcodes', <String, Object?>{
          'source': source.path,
          'formats': 'ean13',
        });
        final outputs = _outputs(job);
        expect(outputs, hasLength(1));
        expect(outputs.single, endsWith('_barcodes.json'));
        final json =
            jsonDecode(await File(outputs.single).readAsString()) as Map;
        expect(json['total'], 0);
        final page = (json['pages'] as List).single as Map;
        expect(page['codes'], isEmpty);
        final metrics = _metrics(job);
        expect(metrics['codes'], 0);
        expect(metrics['formats'], 0);
        expect(metrics['barcode_formats'], isEmpty);
        expect(metrics['pages'], 1);
      },
    );

    test('неизвестный формат и неверный DPI — failed без обработки', () async {
      final source = await writeInput(
        'qr.png',
        QrCodec.encodePng('BAD-FORMAT', scale: 6),
      );
      final badFormat = await runJob('ocr.barcodes', <String, Object?>{
        'source': source.path,
        'formats': 'qrCode, bogus',
      }, expectDone: false);
      expect(badFormat.status, JobStatus.failed);
      expect(badFormat.error ?? '', contains('Неизвестный формат штрихкода'));
      expect(badFormat.error ?? '', contains('bogus'));

      final badDpi = await runJob('ocr.barcodes', <String, Object?>{
        'source': source.path,
        'dpi': 10,
      }, expectDone: false);
      expect(badDpi.status, JobStatus.failed);
      expect(badDpi.error ?? '', contains('72…600'));

      final txt = await writeInput('note.txt', utf8.encode('текст'));
      final badSource = await runJob('ocr.barcodes', <String, Object?>{
        'source': txt.path,
      }, expectDone: false);
      expect(badSource.status, JobStatus.failed);
      expect(badSource.error ?? '', contains('не поддерживается OCR'));
    });

    test('PDF: рендер страниц с dpi/password, QR на каждой странице', () async {
      final source = await writeInput(
        'doc.pdf',
        utf8.encode('%PDF-1.7\n fake barcode pdf\n'),
      );
      pdf.pageCount = 2;
      pdf.renderPngBytes = QrCodec.encodePng('PDF-QR-PAGE', scale: 6);
      final job = await runJob('ocr.barcodes', <String, Object?>{
        'source': source.path,
        'dpi': 150,
        'pdfPassword': 'secret',
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(2));
      final jsonPath = outputs.firstWhere(
        (path) => path.endsWith('_barcodes.json'),
      );
      final json = jsonDecode(await File(jsonPath).readAsString()) as Map;
      expect(json['total'], 2);
      final pages = json['pages'] as List;
      expect(pages, hasLength(2));
      expect((pages[0] as Map)['page'], 1);
      expect((pages[0] as Map)['image'], 'page_1.png');
      expect((pages[1] as Map)['page'], 2);
      expect((pages[1] as Map)['image'], 'page_2.png');
      expect(((pages[0] as Map)['codes'] as List).length, 1);
      expect(((pages[1] as Map)['codes'] as List).length, 1);

      final infoCalls = pdf.calls
          .where((call) => call['operation'] == 'info')
          .toList(growable: false);
      expect(infoCalls, hasLength(1));
      expect(infoCalls.single['password'], 'secret');
      final renders = pdf.calls
          .where((call) => call['operation'] == 'renderPage')
          .toList(growable: false);
      expect(renders, hasLength(2));
      expect(renders.map((call) => call['pageIndex']), <Object?>[0, 1]);
      expect(renders.every((call) => call['dpi'] == 150), isTrue);

      final metrics = _metrics(job);
      expect(metrics['pages'], 2);
      expect(metrics['images'], 2);
      expect(metrics['codes'], 2);
      expect(metrics['formats'], 1);
      expect(metrics['barcode_formats'], <String, Object?>{'qrCode': 2});
      expect(metrics['engine'], 'zxing-cpp');
      expect(metrics['files'], 1);

      final txtPath = outputs.firstWhere(
        (path) => path.endsWith('_barcodes.txt'),
      );
      final lines = (await File(
        txtPath,
      ).readAsString()).trim().split('\n').toList(growable: false);
      expect(lines, <String>['qrCode\tPDF-QR-PAGE', 'qrCode\tPDF-QR-PAGE']);
    });

    test(
      'PDF без штрихкодов: success, codes 0, JSON всё равно пишется',
      () async {
        final source = await writeInput(
          'plain.pdf',
          utf8.encode('%PDF-1.7\n plain pdf\n'),
        );
        pdf.pageCount = 2;
        final job = await runJob('ocr.barcodes', <String, Object?>{
          'source': source.path,
          'password': 'pass',
        });
        final outputs = _outputs(job);
        expect(outputs, hasLength(1));
        expect(outputs.single, endsWith('_barcodes.json'));
        final json =
            jsonDecode(await File(outputs.single).readAsString()) as Map;
        expect(json['total'], 0);
        expect((json['pages'] as List), hasLength(2));
        final metrics = _metrics(job);
        expect(metrics['pages'], 2);
        expect(metrics['images'], 2);
        expect(metrics['codes'], 0);
        expect(metrics['formats'], 0);
      },
    );
  });

  group('ocr.books', () {
    test('CBZ: TXT/MD по страницам, metrics, вызовы OCR и история', () async {
      final source = await writeInput(
        'book.cbz',
        _buildZip(<String, List<int>>{
          '02.png': _pngBytes(2),
          '01.png': _pngBytes(1),
        }),
      );
      ocr.resultBuilder = (file, options) {
        final match = RegExp(r'book_page_(\d+)\.')
            .firstMatch(p.basename(file.path));
        final page = match == null ? 0 : int.parse(match.group(1)!);
        return OcrPageResult(
          width: 200,
          height: 100,
          blocks: <OcrTextBlock>[
            OcrTextBlock(
              text: page == 1
                  ? 'Первая страница книги'
                  : 'Вторая страница книги',
              left: 10,
              top: 10,
              right: 190,
              bottom: 30,
              score: 0.9,
            ),
          ],
        );
      };
      final job = await runJob('ocr.books', <String, Object?>{
        'source': source.path,
        'language': 'cyrillic',
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(2));
      final txtPath = outputs.firstWhere((path) => path.endsWith('_ocr.txt'));
      final mdPath = outputs.firstWhere((path) => path.endsWith('_ocr.md'));
      expect(p.basename(txtPath), 'book_ocr.txt');
      expect(p.basename(mdPath), 'book_ocr.md');
      final txt = await File(txtPath).readAsString();
      expect(txt, contains('--- Страница 1 ---'));
      expect(txt, contains('Первая страница книги'));
      expect(txt, contains('--- Страница 2 ---'));
      expect(txt, contains('Вторая страница книги'));
      expect(
        txt.indexOf('Первая страница книги'),
        lessThan(txt.indexOf('Вторая страница книги')),
      );
      final md = await File(mdPath).readAsString();
      expect(md, contains('## Страница 1'));
      expect(md, contains('## Страница 2'));
      expect(md, contains('Первая страница книги'));
      expect(md, contains('Вторая страница книги'));

      expect(ocr.calls, hasLength(2));
      expect(
        ocr.calls.map((call) => p.basename(call['path']! as String)),
        <String>['book_page_1.png', 'book_page_2.png'],
      );
      expect(ocr.calls.every((call) => call['language'] == 'cyrillic'), isTrue);

      // Страницы склеиваются через разделитель «\n\n», как и в остальных
      // заданиях OCR (chars = длина полного текста).
      final expectedChars =
          'Первая страница книги'.length + 2 + 'Вторая страница книги'.length;
      final metrics = _metrics(job);
      expect(metrics['books'], 1);
      expect(metrics['pages'], 2);
      expect(metrics['ocr_pages'], 2);
      expect(metrics['blocks'], 2);
      expect(metrics['chars'], expectedChars);
      expect(metrics['ignored_blocks'], 0);
      expect(metrics['engine'], 'fake_ocr');
      expect(metrics['language'], 'cyrillic');
      expect(metrics['source_format'], 'cbz');

      final history = await OcrHistoryStore(database).list();
      expect(history, hasLength(1));
      final entry = history.single;
      expect(entry.id, job.id);
      expect(entry.jobKind, 'ocr.books');
      expect(entry.sourceName, 'book.cbz');
      expect(entry.language, 'cyrillic');
      expect(entry.pages, 2);
      expect(entry.blocks, 2);
      expect(entry.chars, expectedChars);
      expect(entry.outputPaths, outputs);
      expect(entry.ok, isTrue);
    });

    test('CBZ: ignoreTopPercent убирает верхний блок страницы', () async {
      final source = await writeInput(
        'ignored.cbz',
        _buildZip(<String, List<int>>{'page.png': _pngBytes(3)}),
      );
      const header = 'Верхний колонтитул книги';
      const body = 'Основной текст страницы книги';
      ocr.resultBuilder = (file, options) => const OcrPageResult(
        width: 200,
        height: 100,
        blocks: <OcrTextBlock>[
          OcrTextBlock(
            text: header,
            left: 10,
            top: 0,
            right: 190,
            bottom: 20,
            score: 0.9,
          ),
          OcrTextBlock(
            text: body,
            left: 10,
            top: 60,
            right: 190,
            bottom: 90,
            score: 0.9,
          ),
        ],
      );
      final job = await runJob('ocr.books', <String, Object?>{
        'source': source.path,
        'ignoreTopPercent': 30,
      });
      final outputs = _outputs(job);
      final txt = await File(
        outputs.firstWhere((path) => path.endsWith('_ocr.txt')),
      ).readAsString();
      final md = await File(
        outputs.firstWhere((path) => path.endsWith('_ocr.md')),
      ).readAsString();
      expect(txt, isNot(contains(header)));
      expect(txt, contains(body));
      expect(md, isNot(contains(header)));
      expect(md, contains(body));
      final metrics = _metrics(job);
      expect(metrics['ignored_blocks'], 1);
      expect(metrics['blocks'], 1);
      expect(metrics['chars'], body.length);
    });

    test(
      'EPUB: изображение из spine распознаётся, source_format=epub',
      () async {
        final source = await writeInput(
          'book.epub',
          _buildZip(<String, List<int>>{
            'mimetype': utf8.encode('application/epub+zip'),
            'META-INF/container.xml': utf8.encode(_epubContainer),
            'OEBPS/content.opf': utf8.encode(_epubOpf),
            'OEBPS/text/ch1.xhtml': utf8.encode(_epubCh1),
            'OEBPS/images/page.png': _pngBytes(4),
          }),
        );
        ocr.resultBuilder = (file, options) => const OcrPageResult(
          width: 200,
          height: 100,
          blocks: <OcrTextBlock>[
            OcrTextBlock(
              text: 'Текст EPUB',
              left: 10,
              top: 10,
              right: 190,
              bottom: 30,
              score: 0.9,
            ),
          ],
        );
        final job = await runJob('ocr.books', <String, Object?>{
          'source': source.path,
        });
        final txt = await File(
          _outputs(job).firstWhere((path) => path.endsWith('_ocr.txt')),
        ).readAsString();
        expect(txt, contains('--- Страница 1 ---'));
        expect(txt, contains('Текст EPUB'));
        final md = await File(
          _outputs(job).firstWhere((path) => path.endsWith('_ocr.md')),
        ).readAsString();
        expect(md, contains('## Страница 1'));
        expect(md, contains('Текст EPUB'));
        final metrics = _metrics(job);
        expect(metrics['pages'], 1);
        expect(metrics['source_format'], 'epub');
      },
    );

    test(
      'FB2: изображение из <binary> распознаётся, source_format=fb2',
      () async {
        final pngBase64 = base64Encode(_pngBytes(5));
        final fb2 =
            '''<?xml version="1.0" encoding="UTF-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description><title-info><book-title>FB2</book-title><lang>ru</lang></title-info></description>
  <body><section><p>Текст.</p><image l:href="#page.png"/></section></body>
  <binary id="page.png" content-type="image/png">$pngBase64</binary>
</FictionBook>''';
        final source = await writeInput('book.fb2', utf8.encode(fb2));
        ocr.resultBuilder = (file, options) => const OcrPageResult(
          width: 200,
          height: 100,
          blocks: <OcrTextBlock>[
            OcrTextBlock(
              text: 'Текст FB2',
              left: 10,
              top: 10,
              right: 190,
              bottom: 30,
              score: 0.9,
            ),
          ],
        );
        final job = await runJob('ocr.books', <String, Object?>{
          'source': source.path,
        });
        final txt = await File(
          _outputs(job).firstWhere((path) => path.endsWith('_ocr.txt')),
        ).readAsString();
        expect(txt, contains('Текст FB2'));
        final metrics = _metrics(job);
        expect(metrics['pages'], 1);
        expect(metrics['source_format'], 'fb2');
      },
    );

    test(
      'валидация: неподдерживаемый формат, нет файла, пустая книга',
      () async {
        final txtFile = await writeInput('note.txt', utf8.encode('текст'));
        final badFormat = await runJob('ocr.books', <String, Object?>{
          'source': txtFile.path,
        }, expectDone: false);
        expect(badFormat.status, JobStatus.failed);
        expect(
          badFormat.error ?? '',
          contains('не поддерживается распознаванием книг'),
        );

        final missing = await runJob('ocr.books', <String, Object?>{
          'source': p.join(inputDir.path, 'nope.epub'),
        }, expectDone: false);
        expect(missing.status, JobStatus.failed);
        expect(missing.error ?? '', contains('не найден'));

        final empty = await writeInput(
          'empty.cbz',
          _buildZip(<String, List<int>>{
            'readme.txt': utf8.encode('нет картинок'),
          }),
        );
        final emptyJob = await runJob('ocr.books', <String, Object?>{
          'source': empty.path,
        }, expectDone: false);
        expect(emptyJob.status, JobStatus.failed);
        expect(emptyJob.error ?? '', contains('не найдено изображений'));
        expect(ocr.calls, isEmpty);
      },
    );
  });

  group('история OCR', () {
    test(
      'ocr.recognize и ocr.searchablePdf пишут записи в OcrHistoryStore',
      () async {
        final image = img.Image(width: 64, height: 40, numChannels: 3);
        img.fill(image, color: img.ColorRgb8(250, 250, 250));
        final source = await writeInput('history.png', img.encodePng(image));

        final recognizeJob = await runJob('ocr.recognize', <String, Object?>{
          'source': source.path,
          'language': 'mixed',
          'index': false,
          'extractRequisites': false,
        });
        final recognizeOutputs = _outputs(recognizeJob);
        final searchableJob = await runJob(
          'ocr.searchablePdf',
          <String, Object?>{
            'source': source.path,
            'index': false,
            'extractRequisites': false,
          },
        );
        final searchableOutputs = _outputs(searchableJob);

        final history = await OcrHistoryStore(database).list();
        expect(history, hasLength(2));
        final latest = history[0];
        expect(latest.id, searchableJob.id);
        expect(latest.jobKind, 'ocr.searchablePdf');
        expect(latest.sourceName, 'history.png');
        expect(latest.language, 'mixed');
        expect(latest.pages, 1);
        expect(latest.blocks, greaterThan(0));
        expect(latest.chars, greaterThan(0));
        expect(latest.outputPaths, searchableOutputs);
        expect(latest.ok, isTrue);

        final previous = history[1];
        expect(previous.id, recognizeJob.id);
        expect(previous.jobKind, 'ocr.recognize');
        expect(previous.sourceName, 'history.png');
        expect(previous.pages, 1);
        expect(previous.blocks, greaterThan(0));
        expect(previous.chars, greaterThan(0));
        expect(previous.outputPaths, recognizeOutputs);
        expect(previous.ok, isTrue);

        // ocr.barcodes не добавляет запись в историю распознаваний.
        final qrSource = await writeInput(
          'not_history.png',
          QrCodec.encodePng('NO-HISTORY', scale: 6),
        );
        await runJob('ocr.barcodes', <String, Object?>{
          'source': qrSource.path,
        });
        expect(await OcrHistoryStore(database).list(), hasLength(2));
      },
    );
  });
}
