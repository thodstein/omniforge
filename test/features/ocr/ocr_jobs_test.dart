import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/markdown/markdown_converter.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/ocr/ocr_engine.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/features/ocr/ocr_jobs.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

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

String _zipPartText(Archive archive, String name) {
  final file = archive.findFile(name);
  expect(file, isNotNull, reason: 'Нет части $name');
  return utf8.decode(file!.readBytes()!);
}

void _expectValidOcrDocx(
  List<int> bytes, {
  required List<String> containsText,
}) {
  expect(bytes.length, greaterThan(500));
  expect(bytes.sublist(0, 2), <int>[0x50, 0x4B]);
  final archive = ZipDecoder().decodeBytes(bytes);
  final names = archive.files.map((file) => file.name).toList(growable: false);
  expect(
    names,
    containsAll(<String>[
      '[Content_Types].xml',
      '_rels/.rels',
      'word/document.xml',
      'word/styles.xml',
      'word/numbering.xml',
      'word/_rels/document.xml.rels',
      'docProps/core.xml',
    ]),
  );
  for (final name in names) {
    if (!name.endsWith('.xml') && !name.endsWith('.rels')) continue;
    xml.XmlDocument.parse(_zipPartText(archive, name));
  }
  final documentXml = _zipPartText(archive, 'word/document.xml');
  for (final text in containsText) {
    expect(documentXml, contains(text));
  }
}

OcrPageResult _defaultResult(File image, OcrOptions options) {
  final base = p.basename(image.path);
  if (base.startsWith('page_')) {
    return OcrPageResult(
      width: 8,
      height: 8,
      blocks: const <OcrTextBlock>[
        OcrTextBlock(
          text: 'Скан страница два',
          left: 1,
          top: 1,
          right: 7,
          bottom: 4,
          score: 0.8,
        ),
      ],
    );
  }
  var width = 400;
  var height = 200;
  try {
    final decoded = img.decodeImage(File(image.path).readAsBytesSync());
    if (decoded != null) {
      width = decoded.width;
      height = decoded.height;
    }
  } on Object {
    // Оставляем размеры по умолчанию для нечитаемых тестовых файлов.
  }
  final right = width > 40 ? width - 20.0 : width.toDouble();
  return OcrPageResult(
    width: width,
    height: height,
    blocks: <OcrTextBlock>[
      OcrTextBlock(
        text: 'Договор поставки № 148/24 от 27.12.2026',
        left: 10,
        top: 10,
        right: right,
        bottom: 30,
        score: 0.95,
      ),
      OcrTextBlock(
        text: 'ИНН 7707083893, КПП 770701001, БИК 044525225',
        left: 10,
        top: 40,
        right: right,
        bottom: 60,
        score: 0.9,
      ),
      OcrTextBlock(
        text: 'Сумма 12 500,00 руб., НДС 20%',
        left: 10,
        top: 70,
        right: right,
        bottom: 90,
        score: 0.9,
      ),
    ],
  );
}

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
    sandbox = await Directory.systemTemp.createTemp('omniforge_ocr_jobs_');
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    ocr = FakeOcrEngine(resultBuilder: _defaultResult);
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

  Future<File> copyFixture(String relative, {String? name}) async {
    final target = File(p.join(inputDir.path, name ?? p.basename(relative)));
    await File(relative).copy(target.path);
    return target;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'ocrjob_${idCounter++}'),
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

  test('ocr.recognize: изображение → TXT/Markdown/sidecar, индекс FTS5 и реквизиты', () async {
    final source = await copyFixture(
      p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
      name: 'dogovor.png',
    );
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'language': 'mixed',
      'maxSideLen': 1600,
      'doAngle': true,
      'index': true,
      'extractRequisites': true,
    });
    final outputs = _outputs(job);
    expect(outputs, hasLength(3));
    final txtPath = outputs.firstWhere((path) => path.endsWith('_ocr.txt'));
    final mdPath = outputs.firstWhere((path) => path.endsWith('_ocr.md'));
    final jsonPath = outputs.firstWhere(
      (path) => path.endsWith('.omniforge.json'),
    );
    expect(p.basename(txtPath), 'dogovor_ocr.txt');
    expect(p.basename(mdPath), 'dogovor_ocr.md');
    expect(p.basename(jsonPath), 'dogovor.png.omniforge.json');

    final txt = await File(txtPath).readAsString();
    expect(txt, contains('Договор поставки № 148/24 от 27.12.2026'));
    expect(txt, contains('ИНН 7707083893'));
    final md = await File(mdPath).readAsString();
    expect(md, contains('Договор'));

    final json = jsonDecode(await File(jsonPath).readAsString()) as Map;
    expect(
      json[r'$schema'],
      'https://omniforge.local/schemas/metadata-v1.json',
    );
    expect(json['schema_version'], '1.0');
    expect(json['job_id'], job.id);
    final sourceSection = json['source'] as Map;
    expect(sourceSection['original_filename'], 'dogovor.png');
    expect(sourceSection['original_sha256'], hasLength(64));
    final outputSection = json['output'] as Map;
    expect(outputSection['filename'], 'dogovor_ocr.txt');
    expect(outputSection['size_bytes'], greaterThan(0));
    final ocrSection = json['ocr'] as Map;
    expect(ocrSection['engine'], 'fake_ocr');
    expect(ocrSection['languages'], containsAll(<String>['ru', 'en']));
    expect(ocrSection['text_file_path'], txtPath);
    final entities = json['extracted_entities'] as Map;
    expect(entities['detected_category'], 'contract');
    expect(entities['dates_found'], isNotEmpty);
    final bank = entities['bank_details'] as Map;
    expect(bank['inn'], contains('7707083893'));
    expect(bank['kpp'], contains('770701001'));
    expect(bank['bik'], contains('044525225'));
    expect(entities['entities'], isNotEmpty);
    expect(json.containsKey('pipeline_used'), isTrue);

    final metrics = _metrics(job);
    expect(metrics['pages'], 1);
    expect(metrics['blocks'], 3);
    expect(metrics['indexed'], isTrue);
    final docId = metrics['doc_id'] as int;
    final entitiesInDb = await database.listOcrEntities(docId);
    expect(
      entitiesInDb.where((entity) => entity.kind == 'inn').map((e) => e.value),
      contains('7707083893'),
    );
    final hits = await database.searchOcrDocuments('договор поставки');
    expect(hits, hasLength(1));
    expect(hits.single.path, p.normalize(source.absolute.path));
    expect(hits.single.title, 'dogovor.png');
    expect(hits.single.snippet.toLowerCase(), contains('договор'));
    final hitsInn = await database.searchOcrDocuments('7707083893');
    expect(hitsInn, hasLength(1));

    // Вызов движка получил выбранные параметры.
    expect(ocr.calls, hasLength(1));
    expect(ocr.calls.single['language'], 'mixed');
    expect(ocr.calls.single['maxSideLen'], 1600);
    expect(ocr.calls.single['doAngle'], isTrue);
  });

  test('ocr.recognize: опции отключены — только TXT/Markdown без индекса и sidecar', () async {
    final source = await copyFixture(
      p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
      name: 'plain.png',
    );
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'index': false,
      'extractRequisites': false,
    });
    final outputs = _outputs(job);
    expect(outputs, hasLength(2));
    expect(outputs.every((path) => !path.endsWith('.json')), isTrue);
    expect(outputs.every((path) => !path.endsWith('.docx')), isTrue);
    expect(outputs.any((path) => path.endsWith('.txt')), isTrue);
    final hits = await database.searchOcrDocuments('договор');
    expect(hits, isEmpty);
    expect(_metrics(job)['indexed'], isFalse);
    expect(_metrics(job).containsKey('doc_id'), isFalse);
    expect(_metrics(job).containsKey('docx'), isFalse);
  });

  test('ocr.recognize: docx=true → <base>_ocr.docx (ZIP/OOXML) в outputs и metrics', () async {
    final source = await copyFixture(
      p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
      name: 'dogovor_docx.png',
    );
    final sourceBytes = await source.readAsBytes();
    ocr.resultBuilder = (file, options) => const OcrPageResult(
      width: 400,
      height: 200,
      blocks: <OcrTextBlock>[
        OcrTextBlock(
          text: 'Договор поставки',
          left: 10,
          top: 10,
          right: 300,
          bottom: 50,
          score: 0.96,
        ),
        OcrTextBlock(
          text: 'Стороны заключили договор № 148/24 от 14 мая 2024 г.',
          left: 10,
          top: 70,
          right: 390,
          bottom: 84,
          score: 0.93,
        ),
        OcrTextBlock(
          text: 'Сумма 12 500,00 руб., НДС 20%',
          left: 10,
          top: 90,
          right: 320,
          bottom: 104,
          score: 0.92,
        ),
      ],
    );
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'docx': true,
      'index': false,
      'extractRequisites': true,
    });
    final outputs = _outputs(job);
    expect(outputs, hasLength(4));
    final docxPath = outputs.firstWhere((path) => path.endsWith('_ocr.docx'));
    expect(p.basename(docxPath), 'dogovor_docx_ocr.docx');
    expect(_metrics(job)['docx'], docxPath);
    final sidecarPath = outputs.firstWhere(
      (path) => path.endsWith('.omniforge.json'),
    );
    final sidecar = jsonDecode(await File(sidecarPath).readAsString()) as Map;
    expect((sidecar['ocr'] as Map)['docx_file_path'], docxPath);
    final bytes = await File(docxPath).readAsBytes();
    _expectValidOcrDocx(
      bytes,
      containsText: <String>['Договор поставки', '14 мая 2024', '12 500,00'],
    );
    final archive = ZipDecoder().decodeBytes(bytes);
    final documentXml = _zipPartText(archive, 'word/document.xml');
    expect(documentXml, contains('Heading1'));
    final back = MarkdownConverter.fromDocx(bytes);
    expect(back, contains('# Договор поставки'));
    expect(back, contains('14 мая 2024'));
    expect(await source.readAsBytes(), sourceBytes);
  });

  test('PDF: selective OCR + docx=true — DOCX содержит текстовый слой и распознанный скан', () async {
    final source = File(p.join(inputDir.path, 'docx_scan.pdf'));
    await source.writeAsBytes(utf8.encode('%PDF-1.7\n fake scan\n'));
    pdf.pageCount = 2;
    pdf.structuredLines = const <PdfTextLine>[
      PdfTextLine(
        pageIndex: 0,
        text: 'Цифровая страница с готовым текстовым слоем',
        x: 40,
        y: 80,
        width: 300,
        height: 12,
        fontSize: 10,
      ),
    ];
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'dpi': 100,
      'docx': true,
      'index': false,
      'extractRequisites': false,
    });
    final outputs = _outputs(job);
    expect(outputs, hasLength(3));
    final docxPath = outputs.firstWhere((path) => path.endsWith('_ocr.docx'));
    expect(p.basename(docxPath), 'docx_scan_ocr.docx');
    expect(_metrics(job)['docx'], docxPath);
    final bytes = await File(docxPath).readAsBytes();
    _expectValidOcrDocx(
      bytes,
      containsText: <String>[
        'Цифровая страница с готовым текстовым слоем',
        'Скан страница два',
      ],
    );
    expect(ocr.calls, hasLength(1));
    expect(p.basename(ocr.calls.single['path']! as String), 'page_2.png');
    expect(_metrics(job)['pages'], 2);
  });

  test(
    'ocr.requisites: только sidecar .omniforge.json с реквизитами',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'requisites_doc.png'),
        name: 'akt.png',
      );
      final job = await runJob('ocr.requisites', <String, Object?>{
        'source': source.path,
        'language': 'cyrillic',
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(1));
      expect(outputs.single, endsWith('akt.png.omniforge.json'));
      final json = jsonDecode(await File(outputs.single).readAsString()) as Map;
      expect(json['output'], isA<Map>());
      final entities = json['extracted_entities'] as Map;
      expect(entities['dates_found'], isNotEmpty);
      expect(entities['bank_details'], isA<Map>());
      expect(_metrics(job)['entities'], greaterThan(0));
      expect((await database.searchOcrDocuments('договор')), isEmpty);
    },
  );

  test('ocr.tables: таблица с сеткой → XLSX и CSV', () async {
    final image = img.Image(width: 320, height: 200, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    void hLine(int y) {
      for (var x = 20; x <= 300; x++) {
        image.setPixelRgb(x, y, 0, 0, 0);
        image.setPixelRgb(x, y + 1, 0, 0, 0);
      }
    }

    void vLine(int x) {
      for (var y = 20; y <= 180; y++) {
        image.setPixelRgb(x, y, 0, 0, 0);
        image.setPixelRgb(x + 1, y, 0, 0, 0);
      }
    }

    hLine(20);
    hLine(100);
    hLine(180);
    vLine(20);
    vLine(170);
    vLine(300);
    final tableSource = File(p.join(inputDir.path, 'table.png'));
    await tableSource.writeAsBytes(img.encodePng(image), flush: true);
    ocr.resultBuilder = (file, options) => OcrPageResult(
      width: 320,
      height: 200,
      blocks: const <OcrTextBlock>[
        OcrTextBlock(
          text: 'Товар',
          left: 50,
          top: 50,
          right: 120,
          bottom: 70,
          score: 0.95,
        ),
        OcrTextBlock(
          text: 'Кол-во',
          left: 200,
          top: 50,
          right: 270,
          bottom: 70,
          score: 0.95,
        ),
        OcrTextBlock(
          text: 'Бумага',
          left: 50,
          top: 130,
          right: 130,
          bottom: 150,
          score: 0.95,
        ),
        OcrTextBlock(
          text: '10',
          left: 210,
          top: 130,
          right: 235,
          bottom: 150,
          score: 0.95,
        ),
      ],
    );
    final job = await runJob('ocr.tables', <String, Object?>{
      'source': tableSource.path,
    });
    final outputs = _outputs(job);
    expect(outputs, hasLength(2));
    final xlsxPath = outputs.firstWhere(
      (path) => path.endsWith('_tables.xlsx'),
    );
    final csvPath = outputs.firstWhere((path) => path.endsWith('_tables.csv'));
    final csvBytes = await File(csvPath).readAsBytes();
    expect(csvBytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    final csv = utf8.decode(csvBytes.sublist(3));
    expect(csv, contains('Товар,Кол-во\r\n'));
    expect(csv, contains('Бумага,10\r\n'));
    final xlsxBytes = await File(xlsxPath).readAsBytes();
    final archive = ZipDecoder().decodeBytes(xlsxBytes);
    expect(
      archive.files.map((file) => file.name),
      containsAll(<String>[
        '[Content_Types].xml',
        'xl/workbook.xml',
        'xl/worksheets/sheet1.xml',
      ]),
    );
    expect(_metrics(job)['tables'], 1);
    expect(_metrics(job)['rows'], 2);
  });

  test('ocr.tables: без таблиц задание завершается ошибкой', () async {
    final source = await copyFixture(
      p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
      name: 'prose.png',
    );
    ocr.resultBuilder = (file, options) => const OcrPageResult(
      width: 400,
      height: 200,
      blocks: <OcrTextBlock>[
        OcrTextBlock(
          text: 'Обычный длинный абзац текста без сетки и выраженных колонок',
          left: 10,
          top: 10,
          right: 380,
          bottom: 30,
          score: 0.9,
        ),
      ],
    );
    final job = await runJob('ocr.tables', <String, Object?>{
      'source': source.path,
    }, expectDone: false);
    expect(job.status, JobStatus.failed);
    expect(job.error ?? '', contains('не найдено таблиц'));
  });

  test(
    'ocr.searchablePdf: изображение → PDF с /DCTDecode и невидимым текстом',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'scan.png',
      );
      final job = await runJob('ocr.searchablePdf', <String, Object?>{
        'source': source.path,
        'dpi': 150,
        'index': true,
        'extractRequisites': true,
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(2));
      final pdfPath = outputs.firstWhere(
        (path) => path.endsWith('_searchable.pdf'),
      );
      expect(p.basename(pdfPath), 'scan_searchable.pdf');
      final bytes = await File(pdfPath).readAsBytes();
      final latin = latin1.decode(bytes, allowInvalid: true);
      expect(String.fromCharCodes(bytes.sublist(0, 5)), '%PDF-');
      expect(latin, contains('/DCTDecode'));
      expect(RegExp(r'/Subtype\s*/Image').hasMatch(latin), isTrue);
      expect(outputs.any((path) => path.endsWith('.omniforge.json')), isTrue);
      final metrics = _metrics(job);
      expect(metrics['pages'], 1);
      expect(metrics['lines'], greaterThan(0));
      expect(metrics['indexed'], isTrue);
      final hits = await database.searchOcrDocuments('скан');
      expect(hits, isEmpty);
      final hitsDoc = await database.searchOcrDocuments('договор');
      expect(hitsDoc, hasLength(1));
    },
  );

  test(
    'PDF: selective OCR — текстовый слой пропускается, сканы распознаются',
    () async {
      final source = File(p.join(inputDir.path, 'scan2.pdf'));
      await source.writeAsBytes(utf8.encode('%PDF-1.7\n fake scan\n'));
      pdf.pageCount = 2;
      pdf.structuredLines = const <PdfTextLine>[
        PdfTextLine(
          pageIndex: 0,
          text: 'Цифровая страница с готовым текстовым слоем',
          x: 40,
          y: 80,
          width: 300,
          height: 12,
          fontSize: 10,
        ),
      ];
      final job = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'dpi': 100,
        'index': true,
      });
      final txtPath = _outputs(job)
          .firstWhere((path) => path.endsWith('_ocr.txt'));
      final text = await File(txtPath).readAsString();
      expect(text, contains('Цифровая страница с готовым текстовым слоем'));
      expect(text, contains('Скан страница два'));
      // OCR вызван только для страницы без текстового слоя.
      expect(ocr.calls, hasLength(1));
      expect(p.basename(ocr.calls.single['path']! as String), 'page_2.png');
      final renders = pdf.calls
          .where((call) => call['operation'] == 'renderPage')
          .toList(growable: false);
      expect(renders, hasLength(1));
      expect(renders.single['pageIndex'], 1);
      expect(renders.single['dpi'], 100);
      final metrics = _metrics(job);
      expect(metrics['pages'], 2);
      expect(metrics['blocks'], 2);
      final hits = await database.searchOcrDocuments('скан');
      expect(hits, hasLength(1));

      // В Searchable PDF рендерятся обе страницы, OCR — только для скана.
      pdf.calls.clear();
      ocr.calls.clear();
      final searchable = await runJob('ocr.searchablePdf', <String, Object?>{
        'source': source.path,
        'dpi': 96,
        'index': false,
        'extractRequisites': false,
      });
      final pdfBytes = await File(_outputs(searchable).single).readAsBytes();
      expect(String.fromCharCodes(pdfBytes.sublist(0, 5)), '%PDF-');
      final renders2 = pdf.calls
          .where((call) => call['operation'] == 'renderPage')
          .toList(growable: false);
      expect(renders2.map((call) => call['pageIndex']), <Object?>[0, 1]);
      expect(ocr.calls, hasLength(1));
      expect(p.basename(ocr.calls.single['path']! as String), 'page_2.png');
      expect(_metrics(searchable)['pages'], 2);
    },
  );

  test(
    'ocr.recognize: пользовательская модель передаёт customModel/customKeys',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'custom.png',
      );
      final job = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'language': 'custom',
        'customModel': '/data/custom_rec.onnx',
        'customKeys': '/data/custom_keys.txt',
      });
      expect(_metrics(job)['language'], 'custom');
      final call = ocr.calls.single;
      expect(call['language'], 'custom');
      expect(call['customModel'], '/data/custom_rec.onnx');
      expect(call['customKeys'], '/data/custom_keys.txt');
      final sidecarPath = _outputs(job)
          .firstWhere((path) => path.endsWith('.omniforge.json'));
      final sidecar = jsonDecode(File(sidecarPath).readAsStringSync()) as Map;
      expect((sidecar['ocr'] as Map)['languages'], <String>['custom']);

      final missing = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'language': 'custom',
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('пользовательской OCR-модели'));
      expect(ocr.calls, hasLength(1));
    },
  );

  test(
    'валидация входа: отсутствующий файл, формат, maxSideLen, DPI',
    () async {
      final missing = await runJob('ocr.recognize', <String, Object?>{
        'source': p.join(inputDir.path, 'nope.png'),
      }, expectDone: false);
      expect(missing.status, JobStatus.failed);
      expect(missing.error ?? '', contains('не найден'));

      final txt = File(p.join(inputDir.path, 'note.txt'));
      await txt.writeAsString('текст');
      final badExt = await runJob('ocr.recognize', <String, Object?>{
        'source': txt.path,
      }, expectDone: false);
      expect(badExt.status, JobStatus.failed);
      expect(badExt.error ?? '', contains('не поддерживается OCR'));

      final image = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'check.png',
      );
      final badSide = await runJob('ocr.recognize', <String, Object?>{
        'source': image.path,
        'maxSideLen': 100,
      }, expectDone: false);
      expect(badSide.status, JobStatus.failed);
      expect(badSide.error ?? '', contains('640…4096'));

      final badDpi = await runJob('ocr.searchablePdf', <String, Object?>{
        'source': image.path,
        'dpi': 10,
      }, expectDone: false);
      expect(badDpi.status, JobStatus.failed);
      expect(badDpi.error ?? '', contains('72…600'));

      final badLang = await runJob('ocr.recognize', <String, Object?>{
        'source': image.path,
        'language': 'klingon',
      }, expectDone: false);
      expect(badLang.status, JobStatus.failed);
      expect(badLang.error ?? '', contains('Неизвестный язык'));
      expect(ocr.calls, isEmpty);
    },
  );

  test('ocr.recognize: layout multi_para читает колонки по очереди, неизвестный режим — ошибка', () async {
    final source = await copyFixture(
      p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
      name: 'columns.png',
    );
    ocr.resultBuilder = (file, options) => const OcrPageResult(
      width: 400,
      height: 200,
      blocks: <OcrTextBlock>[
        OcrTextBlock(
          text: 'Левая колонка первая строка',
          left: 10,
          top: 40,
          right: 180,
          bottom: 60,
          score: 0.9,
        ),
        OcrTextBlock(
          text: 'Правая колонка первая строка',
          left: 220,
          top: 40,
          right: 390,
          bottom: 60,
          score: 0.9,
        ),
        OcrTextBlock(
          text: 'Левая колонка вторая строка',
          left: 10,
          top: 64,
          right: 170,
          bottom: 84,
          score: 0.9,
        ),
        OcrTextBlock(
          text: 'Правая колонка вторая строка',
          left: 220,
          top: 64,
          right: 380,
          bottom: 84,
          score: 0.9,
        ),
      ],
    );
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'layout': 'multi_para',
      'index': false,
      'extractRequisites': false,
    });
    final outputs = _outputs(job);
    final txtPath = outputs.firstWhere((path) => path.endsWith('_ocr.txt'));
    final mdPath = outputs.firstWhere((path) => path.endsWith('_ocr.md'));
    final txt = await File(txtPath).readAsString();
    expect(
      txt,
      contains('Левая колонка первая строка Левая колонка вторая строка'),
    );
    expect(
      txt.indexOf('Левая колонка вторая строка'),
      lessThan(txt.indexOf('Правая колонка первая строка')),
    );
    final md = await File(mdPath).readAsString();
    expect(
      md.indexOf('Левая колонка вторая строка'),
      lessThan(md.indexOf('Правая колонка первая строка')),
    );

    final bad = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'layout': 'bogus',
    }, expectDone: false);
    expect(bad.status, JobStatus.failed);
    expect(bad.error ?? '', contains('Неизвестный режим раскладки'));
    expect(bad.error ?? '', contains('multi_para'));
    expect(ocr.calls, hasLength(1));
  });

  test(
    'ocr.recognize: ignoreTopPercent убирает заголовок из TXT/MD/sidecar/FTS',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'ignored_top.png',
      );
      const headerText = 'Заголовок договора 999 от 01.01.2020';
      ocr.resultBuilder = (file, options) => const OcrPageResult(
        width: 400,
        height: 200,
        blocks: <OcrTextBlock>[
          OcrTextBlock(
            text: headerText,
            left: 10,
            top: 10,
            right: 390,
            bottom: 40,
            score: 0.95,
          ),
          OcrTextBlock(
            text: 'ИНН 7707083893, КПП 770701001, БИК 044525225',
            left: 10,
            top: 80,
            right: 390,
            bottom: 110,
            score: 0.95,
          ),
          OcrTextBlock(
            text: 'Сумма 12 500,00 руб.',
            left: 10,
            top: 120,
            right: 250,
            bottom: 150,
            score: 0.95,
          ),
        ],
      );
      final job = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'ignoreTopPercent': 20,
        'index': true,
        'extractRequisites': true,
      });
      final outputs = _outputs(job);
      final txtPath = outputs.firstWhere((path) => path.endsWith('_ocr.txt'));
      final mdPath = outputs.firstWhere((path) => path.endsWith('_ocr.md'));
      final jsonPath = outputs.firstWhere(
        (path) => path.endsWith('.omniforge.json'),
      );
      final txt = await File(txtPath).readAsString();
      expect(txt, isNot(contains('Заголовок')));
      expect(txt, contains('ИНН 7707083893'));
      final md = await File(mdPath).readAsString();
      expect(md, isNot(contains('Заголовок')));
      expect(md, contains('ИНН'));

      final sidecar = jsonDecode(await File(jsonPath).readAsString()) as Map;
      final ocrSection = sidecar['ocr'] as Map;
      expect(ocrSection['full_text_snippet'], isNot(contains('Заголовок')));
      expect(ocrSection['blocks'], 2);
      final entities = sidecar['extracted_entities'] as Map;
      expect(jsonEncode(entities), isNot(contains('2020')));
      expect((entities['bank_details'] as Map)['inn'], contains('7707083893'));

      final metrics = _metrics(job);
      expect(metrics['ignored_blocks'], 1);
      expect(metrics['blocks'], 2);

      expect(await database.searchOcrDocuments('заголовок'), isEmpty);
      final hits = await database.searchOcrDocuments('7707083893');
      expect(hits, hasLength(1));
    },
  );

  test(
    'ocr.recognize: ignoreRegions удаляет только полностью попавшие блоки',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'ignored_regions.png',
      );
      ocr.resultBuilder = (file, options) => const OcrPageResult(
        width: 400,
        height: 200,
        blocks: <OcrTextBlock>[
          OcrTextBlock(
            text: 'Заголовок верхний',
            left: 10,
            top: 0,
            right: 200,
            bottom: 30,
            score: 0.95,
          ),
          OcrTextBlock(
            text: 'Частично пересекает границу',
            left: 10,
            top: 40,
            right: 350,
            bottom: 80,
            score: 0.95,
          ),
          OcrTextBlock(
            text: 'Тело документа',
            left: 10,
            top: 120,
            right: 350,
            bottom: 150,
            score: 0.95,
          ),
        ],
      );
      final job = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'ignoreRegions': <Object?>[
          <String, Object?>{'x0': 0, 'y0': 0, 'x1': 1, 'y1': 0.25},
        ],
        'index': true,
        'extractRequisites': true,
      });
      final outputs = _outputs(job);
      final txtPath = outputs.firstWhere((path) => path.endsWith('_ocr.txt'));
      final mdPath = outputs.firstWhere((path) => path.endsWith('_ocr.md'));
      final jsonPath = outputs.firstWhere(
        (path) => path.endsWith('.omniforge.json'),
      );
      final txt = await File(txtPath).readAsString();
      expect(txt, isNot(contains('Заголовок верхний')));
      expect(txt, contains('Частично пересекает границу'));
      expect(txt, contains('Тело документа'));
      final md = await File(mdPath).readAsString();
      expect(md, isNot(contains('Заголовок верхний')));
      expect(md, contains('Частично пересекает границу'));
      final sidecar = jsonDecode(await File(jsonPath).readAsString()) as Map;
      final ocrSection = sidecar['ocr'] as Map;
      expect(
        ocrSection['full_text_snippet'],
        isNot(contains('Заголовок верхний')),
      );
      expect(_metrics(job)['ignored_blocks'], 1);
      expect(_metrics(job)['blocks'], 2);
      expect(await database.searchOcrDocuments('верхний'), isEmpty);
      final hits = await database.searchOcrDocuments('частично');
      expect(hits, hasLength(1));
    },
  );

  test(
    'OCR: невалидные ignoreRegions и проценты — failed без вызова OCR',
    () async {
      final source = await copyFixture(
        p.join('test', 'fixtures', 'ocr', 'mixed_ru_en.png'),
        name: 'bad_ignore.png',
      );
      final badFormat = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'ignoreRegions': <Object?>[
          <Object?>[0, 0, 1],
        ],
      }, expectDone: false);
      expect(badFormat.status, JobStatus.failed);
      expect(badFormat.error ?? '', contains('ignoreRegions'));
      expect(badFormat.error ?? '', contains('4 числа'));

      final badRange = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'ignoreRegions': <Object?>[
          <Object?>[0, 0, 1.5, 1],
        ],
      }, expectDone: false);
      expect(badRange.status, JobStatus.failed);
      expect(badRange.error ?? '', contains('0…1'));

      final badTop = await runJob('ocr.recognize', <String, Object?>{
        'source': source.path,
        'ignoreTopPercent': 50,
      }, expectDone: false);
      expect(badTop.status, JobStatus.failed);
      expect(badTop.error ?? '', contains('ignoreTopPercent'));
      expect(badTop.error ?? '', contains('0…40'));

      final badBottom = await runJob('ocr.searchablePdf', <String, Object?>{
        'source': source.path,
        'ignoreBottomPercent': -1,
      }, expectDone: false);
      expect(badBottom.status, JobStatus.failed);
      expect(badBottom.error ?? '', contains('ignoreBottomPercent'));
      expect(ocr.calls, isEmpty);
    },
  );

  test('PDF: ignoreRegions применяется к текстовому слою', () async {
    final source = File(p.join(inputDir.path, 'text_layer_ignore.pdf'));
    await source.writeAsBytes(utf8.encode('%PDF-1.7\n fake layer\n'));
    pdf.pageCount = 1;
    pdf.structuredLines = const <PdfTextLine>[
      PdfTextLine(
        pageIndex: 0,
        text: 'Заголовок цифрового слоя',
        x: 40,
        y: 10,
        width: 300,
        height: 10,
        fontSize: 10,
      ),
      PdfTextLine(
        pageIndex: 0,
        text: 'Основной текст документа для проверки области',
        x: 40,
        y: 200,
        width: 400,
        height: 12,
        fontSize: 10,
      ),
    ];
    final job = await runJob('ocr.recognize', <String, Object?>{
      'source': source.path,
      'ignoreTopPercent': 10,
      'index': false,
      'extractRequisites': false,
    });
    final txtPath = _outputs(job)
        .firstWhere((path) => path.endsWith('_ocr.txt'));
    final txt = await File(txtPath).readAsString();
    expect(txt, isNot(contains('Заголовок цифрового слоя')));
    expect(txt, contains('Основной текст документа'));
    expect(_metrics(job)['ignored_blocks'], 1);
    expect(_metrics(job)['blocks'], 1);
    expect(ocr.calls, isEmpty);
  });
}
