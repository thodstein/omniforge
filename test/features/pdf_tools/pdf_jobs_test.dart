import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/image_pdf.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/security/secure_cards_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/pdf/windows_pdf_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/pdf_tools/pdf_jobs.dart';
import 'package:omniforge/features/pdf_tools/pdf_plan_codec.dart';
import 'package:path/path.dart' as p;

class _NoBiometrics implements BiometricAuthenticator {
  const _NoBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paths = SidecarPaths.locate();
  final engine = WindowsPdfEngine(paths: paths);
  final available = Platform.isWindows && engine.isInstalled;
  final skipReason = available ? null : 'PDF-движки не установлены';

  late Directory sandbox;
  late Directory inputDir;
  late Directory outputDir;
  late TempFileManager tempManager;
  late AppDatabase database;
  late AuthService authService;
  late SecureCardsService cards;
  late JobQueueService queue;
  var idCounter = 0;

  Future<File> copyFixture(String relative, {String? name}) async {
    final source = File(relative);
    final target = File(p.join(inputDir.path, name ?? p.basename(relative)));
    await source.copy(target.path);
    return target;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'pdfjob_${idCounter++}'),
    );
  }

  Future<Job> waitFinished(
    String jobId, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final job = await database.jobById(jobId);
      if (job != null && JobStatus.finished.contains(job.status)) return job;
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $jobId не завершилось вовремя (${job?.status})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final id = await enqueue(kind, input);
    final job = await waitFinished(id, timeout: timeout);
    if (expectDone) {
      expect(job.status, JobStatus.done, reason: job.error);
    }
    return job;
  }

  Future<String> textOf(File file, {int? page}) =>
      engine.extractText(file, pageIndex: page);

  setUp(() async {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
    sandbox = await Directory.systemTemp.createTemp('omniforge_pdf_jobs_');
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    outputDir = Directory(p.join(sandbox.path, 'output'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    final keyStore = InMemoryKeyStore();
    authService = AuthService(
      keyStore: keyStore,
      biometrics: const _NoBiometrics(),
    );
    cards = SecureCardsService(database: database, authService: authService);
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerPdfJobHandlers(queue, engine, secureCards: cards);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test(
    'pdf.merge и pdf.split: диапазоны, шаг, закладки, белые листы, размер',
    () async {
      final a = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
        name: 'a.pdf',
      );
      final b = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/multipage-6.pdf',
        name: 'b.pdf',
      );
      final originalA = await a.readAsBytes();
      final mergeJob = await runJob('pdf.merge', <String, Object?>{
        'sources': <String>[a.path, b.path],
        'outputDir': outputDir.path,
      });
      final merged = File(_outputs(mergeJob).single);
      expect(p.basename(merged.path), 'a_merged.pdf');
      expect((await engine.info(merged)).pageCount, 9);
      expect(_metrics(mergeJob)['inputs'], 2);
      expect(_metrics(mergeJob)['pages'], 9);
      expect(await a.readAsBytes(), originalA);

      final rangesJob = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'ranges',
        'ranges': '1-2, 4, 7-',
        'outputDir': outputDir.path,
      });
      final rangeOutputs = _outputs(rangesJob).map(File.new).toList();
      expect(rangeOutputs, hasLength(3));
      expect(await engine.info(rangeOutputs[0]).then((i) => i.pageCount), 2);
      expect(await engine.info(rangeOutputs[1]).then((i) => i.pageCount), 1);
      expect(await engine.info(rangeOutputs[2]).then((i) => i.pageCount), 3);
      expect(p.basename(rangeOutputs[0].path), contains('part01_1-2'));
      expect(p.basename(rangeOutputs[1].path), contains('part02_4'));
      expect(p.basename(rangeOutputs[2].path), contains('part03_7-9'));
      expect(_metrics(rangesJob)['parts'], 3);
      expect(_metrics(rangesJob)['labels'], <String>['1-2', '4', '7-9']);

      final stepsJob = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'steps',
        'step': 4,
        'outputDir': outputDir.path,
      });
      final stepOutputs = _outputs(stepsJob).map(File.new).toList();
      expect(stepOutputs, hasLength(3));
      expect(await engine.info(stepOutputs[0]).then((i) => i.pageCount), 4);
      expect(await engine.info(stepOutputs[2]).then((i) => i.pageCount), 1);

      final badRanges = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'ranges',
        'ranges': '5-2',
        'outputDir': outputDir.path,
      }, expectDone: false);
      expect(badRanges.status, JobStatus.failed);
      expect(badRanges.error, contains('Начало диапазона больше конца'));

      // Разбиение по закладкам.
      final bookmarked = File(p.join(inputDir.path, 'bookmarks.pdf'));
      await copyFixture(
        'donors/Stirling-PDF/app/core/src/test/resources/pdftexteditor/mushroom-life.pdf',
        name: 'mushroom.pdf',
      );
      final script = File(p.join(sandbox.path, 'bookmarks.js'))
        ..writeAsStringSync('''
var doc = new PDFDocument(${jsonEncode(p.join(inputDir.path, 'mushroom.pdf').replaceAll('\\', '/'))});
var it = doc.outlineIterator();
it.insert({ title: "Введение", uri: "#page=1" });
it.next();
it.insert({ title: "Спороношение", uri: "#page=2" });
it.prev();
it.down();
it.insert({ title: "Мицелий", uri: "#page=2" });
it.up();
it.next();
it.insert({ title: "Размножение", uri: "#page=3" });
doc.save(${jsonEncode(bookmarked.path.replaceAll('\\', '/'))}, "garbage=deduplicate,compress=yes");
''');
      final mk = await Process.run(
        'engines/mutool.exe',
        <String>['run', script.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(mk.exitCode, 0, reason: '${mk.stdout}\\n${mk.stderr}');
      final bookmarkJob = await runJob('pdf.split', <String, Object?>{
        'source': bookmarked.path,
        'mode': 'bookmarks',
        'outputDir': outputDir.path,
      });
      final bookmarkOutputs = _outputs(bookmarkJob).map(File.new).toList();
      expect(bookmarkOutputs, hasLength(3));
      var totalPages = 0;
      for (final file in bookmarkOutputs) {
        totalPages += (await engine.info(file)).pageCount;
      }
      expect(totalPages, 4);
      expect(
        bookmarkOutputs.any(
          (file) => p.basename(file.path).contains('Введение'),
        ),
        isTrue,
      );
      expect(
        bookmarkOutputs.any(
          (file) => p.basename(file.path).contains('Спороношение_Мицелий'),
        ),
        isTrue,
      );
      expect(_metrics(bookmarkJob)['parts'], 3);

      // Разбиение по белым листам-разделителям.
      final blankSource = File(p.join(inputDir.path, 'with_blank.pdf'));
      await engine.applyPagePlan(a, blankSource, const <PdfPagePlanItem>[
        PdfPagePlanItem.source(0),
        PdfPagePlanItem.blank(),
        PdfPagePlanItem.source(1),
        PdfPagePlanItem.source(2),
      ]);
      final blankJob = await runJob('pdf.split', <String, Object?>{
        'source': blankSource.path,
        'mode': 'blank',
        'outputDir': outputDir.path,
      });
      final blankOutputs = _outputs(blankJob).map(File.new).toList();
      expect(blankOutputs, hasLength(2));
      expect((await engine.info(blankOutputs[0])).pageCount, 1);
      expect((await engine.info(blankOutputs[1])).pageCount, 2);
      expect(await textOf(blankOutputs[0]), contains('Page 1'));
      expect(await textOf(blankOutputs[1]), contains('Page 3'));
      expect(_metrics(blankJob)['blank_pages'], 1);

      // Разбиение по максимальному размеру части.
      final single = File(p.join(sandbox.path, 'single.pdf'));
      await engine.extractPages(merged, const <int>[0], single);
      final limit = (await single.length()) + 600;
      final maxSizeJob = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'maxsize',
        'maxBytes': limit,
        'outputDir': outputDir.path,
      });
      final sizeOutputs = _outputs(maxSizeJob).map(File.new).toList();
      expect(sizeOutputs.length, greaterThan(1));
      var sizeTotalPages = 0;
      for (final file in sizeOutputs) {
        expect(await file.length(), lessThanOrEqualTo(limit));
        sizeTotalPages += (await engine.info(file)).pageCount;
      }
      expect(sizeTotalPages, 9);

      expect(await a.readAsBytes(), originalA);
      expect(tempManager.rootDir.listSync(), isEmpty);
    },
    skip: skipReason,
  );

  test(
    'pdf.merge/split: 120 страниц обрабатываются без переполнения памяти',
    () async {
      final first = File(p.join(sandbox.path, 'book60a.pdf'));
      final second = File(p.join(sandbox.path, 'book60b.pdf'));
      await first.writeAsBytes(
        await PdfOverlayBuilder.blankPdf(count: 60, background: 'ruled'),
      );
      await second.writeAsBytes(
        await PdfOverlayBuilder.blankPdf(count: 60, background: 'grid'),
      );
      final mergeJob = await runJob('pdf.merge', <String, Object?>{
        'sources': <String>[first.path, second.path],
        'outputDir': outputDir.path,
      });
      final merged = File(_outputs(mergeJob).single);
      expect((await engine.info(merged)).pageCount, 120);
      final splitJob = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'steps',
        'step': 50,
        'outputDir': outputDir.path,
      });
      final outputs = _outputs(splitJob).map(File.new).toList();
      expect(outputs, hasLength(3));
      final counts = <int>[];
      for (final file in outputs) {
        counts.add((await engine.info(file)).pageCount);
      }
      expect(counts, <int>[50, 50, 20]);
      expect(File(merged.path).existsSync(), isTrue);
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('pdf.compress: пресет Screen и точный целевой вес', () async {
    final scan = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/ocr-scanned.pdf',
    );
    final originalBytes = await scan.length();
    final screenJob = await runJob('pdf.compress', <String, Object?>{
      'source': scan.path,
      'preset': 'screen',
      'outputDir': outputDir.path,
    }, timeout: const Duration(minutes: 2));
    final screenOut = File(_outputs(screenJob).single);
    expect(await screenOut.length(), lessThan(originalBytes * 0.7));
    expect(await engine.validate(screenOut), isTrue);
    expect(_metrics(screenJob)['preset'], 'screen');
    expect(_metrics(screenJob)['saved_percent'], greaterThan(30));
    expect(_metrics(screenJob)['linearized'], isTrue);

    final targetBytes = 220 * 1024;
    final targetJob = await runJob('pdf.compress', <String, Object?>{
      'source': scan.path,
      'preset': 'office',
      'targetBytes': targetBytes,
      'bitonalOptimize': true,
      'outputDir': outputDir.path,
    }, timeout: const Duration(minutes: 2));
    final targetOut = File(_outputs(targetJob).single);
    expect(await targetOut.length(), lessThanOrEqualTo(targetBytes));
    expect(_metrics(targetJob)['attempts'], greaterThan(1));
    expect(await engine.validate(targetOut), isTrue);
  }, skip: skipReason);

  test(
    'pdf.encrypt/pdf.decrypt: AES-256, права и ошибка неверного пароля',
    () async {
      final source = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      );
      final encryptJob = await runJob('pdf.encrypt', <String, Object?>{
        'source': source.path,
        'userPassword': 'user-pass',
        'ownerPassword': 'owner-pass',
        'permissions': <String, Object?>{
          'print': false,
          'printHighQuality': false,
          'copy': false,
          'modify': false,
          'annotate': false,
          'forms': false,
          'assemble': false,
          'accessibility': true,
        },
        'outputDir': outputDir.path,
      });
      final encrypted = File(_outputs(encryptJob).single);
      expect(_metrics(encryptJob)['encryption'], 'AES-256');
      final infoWithout = await engine
          .info(encrypted)
          .then<Object?>((info) => info, onError: (Object error) => error);
      expect(infoWithout, isA<Exception>());
      final infoWith = await engine.info(encrypted, password: 'user-pass');
      expect(infoWith.encrypted, isTrue);
      expect(infoWith.pageCount, 3);
      final show = await Process.run(
        'engines/qpdf.exe',
        <String>['--password=user-pass', '--show-encryption', encrypted.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(show.exitCode, 0);
      expect('${show.stdout}${show.stderr}', contains('AESv3'));
      expect(
        '${show.stdout}${show.stderr}',
        contains('extract for any purpose: not allowed'),
      );

      final decryptJob = await runJob('pdf.decrypt', <String, Object?>{
        'source': encrypted.path,
        'password': 'user-pass',
        'outputDir': outputDir.path,
      });
      final decrypted = File(_outputs(decryptJob).single);
      final decInfo = await engine.info(decrypted);
      expect(decInfo.encrypted, isFalse);
      expect(await textOf(decrypted), contains('Page 2'));

      final wrongJob = await runJob('pdf.decrypt', <String, Object?>{
        'source': encrypted.path,
        'password': 'wrong',
        'outputDir': outputDir.path,
      }, expectDone: false);
      expect(wrongJob.status, JobStatus.failed);

      final noPasswordJob = await runJob('pdf.encrypt', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noPasswordJob.status, JobStatus.failed);
      expect(noPasswordJob.error, contains('пароль'));
    },
    skip: skipReason,
  );

  test('pdf.redact: автопоиск PII (ИНН/e-mail) и ручная область', () async {
    final base = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      name: 'base.pdf',
    );
    final overlayFile = File(p.join(sandbox.path, 'pii_overlay.pdf'));
    await overlayFile.writeAsBytes(
      await PdfOverlayBuilder.textOverlayPdf(
        pageSize: const PdfSize(419.53, 595.28),
        texts: const <PdfOverlayText>[
          PdfOverlayText(
            text: 'ИНН 7707083893, почта user@example.com',
            x: 36,
            y: 320,
            width: 360,
            height: 20,
            fontSize: 11,
          ),
        ],
      ),
    );
    final withPii = File(p.join(sandbox.path, 'with_pii.pdf'));
    await engine.overlay(base, overlayFile, withPii);
    expect(await textOf(withPii, page: 0), contains('7707083893'));

    final piiJob = await runJob('pdf.redact', <String, Object?>{
      'source': withPii.path,
      'autoPii': true,
      'piiTypes': <String>['inn', 'email'],
      'outputDir': outputDir.path,
    }, timeout: const Duration(minutes: 2));
    final redacted = File(_outputs(piiJob).single);
    expect(await engine.validate(redacted), isTrue);
    final metrics = _metrics(piiJob);
    expect(metrics['auto_pii'], isTrue);
    expect(metrics['pii_matches'], 6, reason: '2 совпадения × 3 страницы');
    expect((metrics['pii_counts'] as Map)['inn'], 3);
    for (var page = 0; page < 3; page++) {
      final pageText = await textOf(redacted, page: page);
      expect(pageText, isNot(contains('7707083893')));
      expect(pageText, isNot(contains('user@example.com')));
      expect(pageText, contains('Page ${page + 1}'));
    }
    expect((await engine.info(redacted)).metadata, isEmpty);

    // Ручная область: заголовок mushroom-life.pdf.
    final mushroom = await copyFixture(
      'donors/Stirling-PDF/app/core/src/test/resources/pdftexteditor/mushroom-life.pdf',
    );
    final structured = await engine.extractStructured(mushroom);
    final title = structured.pages.first.lines.firstWhere(
      (line) => line.text.contains('Lifecycle'),
    );
    final geometry = (await engine.pageGeometries(mushroom)).first;
    final manualJob = await runJob('pdf.redact', <String, Object?>{
      'source': mushroom.path,
      'regions': <Map<String, Object?>>[
        <String, Object?>{
          'pageIndex': 0,
          'left': (title.x - 4) / geometry.width,
          'top': (title.y - 4) / geometry.height,
          'right': (title.x + title.width + 4) / geometry.width,
          'bottom': (title.y + title.height + 4) / geometry.height,
          'label': 'Заголовок',
        },
      ],
      'outputDir': outputDir.path,
    });
    final manualOut = File(_outputs(manualJob).single);
    expect(_metrics(manualJob)['regions_count'], 1);
    final page0 = await textOf(manualOut, page: 0);
    expect(page0, isNot(contains('Lifecycle')));
    expect(page0, contains('Introduction'));

    final emptyJob = await runJob('pdf.redact', <String, Object?>{
      'source': base.path,
      'autoPii': true,
    }, expectDone: false);
    expect(emptyJob.status, JobStatus.failed);
  }, skip: skipReason);

  test('pdf.sanitizeMetadata, pdf.toPdfA и pdf.validatePdfA', () async {
    final mushroom = await copyFixture(
      'donors/Stirling-PDF/app/core/src/test/resources/pdftexteditor/mushroom-life.pdf',
    );
    final cleanJob = await runJob('pdf.sanitizeMetadata', <String, Object?>{
      'source': mushroom.path,
      'outputDir': outputDir.path,
    });
    final cleaned = File(_outputs(cleanJob).single);
    expect((await engine.info(cleaned)).metadata, isEmpty);
    expect(_metrics(cleanJob)['metadata_before'], greaterThan(0));
    expect(_metrics(cleanJob)['metadata_after'], 0);
    expect(await textOf(cleaned, page: 0), contains('Mushroom'));

    final pdfaJob = await runJob('pdf.toPdfA', <String, Object?>{
      'source': cleaned.path,
      'conformance': '2b',
      'iccPath': 'assets/icc/sRGB2014.icc',
      'outputDir': outputDir.path,
    });
    final pdfa = File(_outputs(pdfaJob).single);
    expect(p.basename(pdfa.path), contains('_pdfa_2b'));
    expect(_metrics(pdfaJob)['structural_validation'], isTrue);
    expect(_metrics(pdfaJob)['certified'], isFalse);
    final pdfaText = latin1.decode(
      await pdfa.readAsBytes(),
      allowInvalid: true,
    );
    expect(pdfaText, contains('pdfaid:part'));
    expect(pdfaText, contains('GTS_PDFA1'));
    expect(await engine.validate(pdfa), isTrue);

    final validateGood = await runJob('pdf.validatePdfA', <String, Object?>{
      'source': pdfa.path,
      'outputDir': outputDir.path,
    });
    final reportFile = File(_outputs(validateGood).single);
    expect(reportFile.existsSync(), isTrue);
    final reportText = await reportFile.readAsString();
    expect(reportText, contains('соответствует (структурно)'));
    expect(_metrics(validateGood)['pdfa_valid'], isTrue);
    expect(_metrics(validateGood)['pdf_valid'], isTrue);

    final plain = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
    );
    final validatePlain = await runJob('pdf.validatePdfA', <String, Object?>{
      'source': plain.path,
      'outputDir': outputDir.path,
    });
    expect(_metrics(validatePlain)['pdfa_valid'], isFalse);
    final plainReport = await File(_outputs(validatePlain).single)
        .readAsString();
    expect(plainReport, contains('не соответствует'));

    final noFonts = await runJob('pdf.toPdfA', <String, Object?>{
      'source': plain.path,
      'conformance': '3b',
      'iccPath': 'assets/icc/sRGB2014.icc',
      'outputDir': outputDir.path,
    }, expectDone: false);
    expect(noFonts.status, JobStatus.failed);
    expect(noFonts.error, contains('не встроен'));
  }, skip: skipReason);

  test(
    'pdf.pagePlan: редактор страниц (поворот, пустой лист, обрезка, A4)',
    () async {
      final source = await copyFixture(
        'donors/Stirling-PDF/app/core/src/test/resources/pdftexteditor/mushroom-life.pdf',
      );
      final plan = <Map<String, Object?>>[
        encodePdfPagePlanItem(const PdfPagePlanItem.source(2, rotation: 90)),
        encodePdfPagePlanItem(
          const PdfPagePlanItem.blank(
            size: PdfTargetSize(595.28, 841.89),
            background: PdfBackgroundStyle.grid,
          ),
        ),
        encodePdfPagePlanItem(
          const PdfPagePlanItem.source(
            0,
            crop: PdfMargins(left: 18, top: 18, right: 18, bottom: 18),
          ),
        ),
        encodePdfPagePlanItem(
          const PdfPagePlanItem.source(1, normalize: PdfTargetSize.a4Portrait),
        ),
      ];
      final job = await runJob('pdf.pagePlan', <String, Object?>{
        'source': source.path,
        'plan': plan,
        'outputDir': outputDir.path,
      });
      final output = File(_outputs(job).single);
      final geometries = await engine.pageGeometries(output);
      expect(geometries, hasLength(4));
      expect(geometries[0].rotation, 90);
      expect(geometries[1].width, closeTo(595.28, 0.2));
      expect(geometries[1].height, closeTo(841.89, 0.2));
      expect(geometries[2].width, closeTo(576, 1));
      expect(geometries[2].height, closeTo(756, 1));
      expect(geometries[3].width, closeTo(595.28, 0.2));
      expect(geometries[3].height, closeTo(841.89, 0.2));
      expect(_metrics(job)['pages_out'], 4);
      expect(_metrics(job)['blank_pages'], 1);
      expect(await textOf(output, page: 1).then((t) => t.trim()), isEmpty);

      final bad = await runJob('pdf.pagePlan', <String, Object?>{
        'source': source.path,
        'plan': <Map<String, Object?>>[
          <String, Object?>{'sourcePage': 0, 'rotation': 30},
        ],
      }, expectDone: false);
      expect(bad.status, JobStatus.failed);
      expect(bad.error, contains('кратен 90'));
    },
    skip: skipReason,
  );

  test(
    'водяной знак, нумерация, Бейтс и штамп ЭП (текст и факсимиле)',
    () async {
      final source = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      );
      final watermarkJob = await runJob('pdf.watermark', <String, Object?>{
        'source': source.path,
        'text': 'КОПИЯ',
        'opacity': 0.2,
        'fontSize': 48,
        'angle': 0,
        'outputDir': outputDir.path,
      });
      final watermarked = File(_outputs(watermarkJob).single);
      for (var page = 0; page < 3; page++) {
        final text = await textOf(watermarked, page: page);
        expect(text, contains('КОПИЯ'));
        expect(text, contains('Page ${page + 1}'));
      }
      expect(_metrics(watermarkJob)['pages'], 3);

      final numbersJob = await runJob('pdf.pageNumbers', <String, Object?>{
        'source': source.path,
        'template': 'Стр. {page} из {total}',
        'align': 'center',
        'outputDir': outputDir.path,
      });
      final numbered = File(_outputs(numbersJob).single);
      expect(await textOf(numbered, page: 0), contains('Стр. 1 из 3'));
      expect(await textOf(numbered, page: 2), contains('Стр. 3 из 3'));

      final batesJob = await runJob('pdf.bates', <String, Object?>{
        'source': source.path,
        'prefix': 'ДОК-',
        'startNumber': 7,
        'digits': 4,
        'align': 'right',
        'outputDir': outputDir.path,
      });
      final bates = File(_outputs(batesJob).single);
      expect(await textOf(bates, page: 0), contains('ДОК-0007'));
      expect(await textOf(bates, page: 2), contains('ДОК-0009'));

      final stampJob = await runJob('pdf.signatureStamp', <String, Object?>{
        'source': source.path,
        'lines': <String>['Иванов И.И.', 'Сертификат 00 AA 11'],
        'x': 36,
        'y': 36,
        'width': 280,
        'height': 90,
        'outputDir': outputDir.path,
      });
      final stamped = File(_outputs(stampJob).single);
      expect(await engine.validate(stamped), isTrue);
      for (var page = 0; page < 3; page++) {
        final text = await textOf(stamped, page: page);
        expect(text, contains('Иванов И.И.'));
        expect(text, contains('Документ подписан электронной подписью'));
      }

      final singlePageJob = await runJob(
        'pdf.signatureStamp',
        <String, Object?>{
          'source': source.path,
          'lines': <String>['Только вторая страница'],
          'page': 2,
          'x': 36,
          'y': 36,
          'width': 280,
          'height': 80,
          'outputDir': outputDir.path,
        },
      );
      final stampOne = File(_outputs(singlePageJob).single);
      expect(
        await textOf(stampOne, page: 0),
        isNot(contains('Только вторая страница')),
      );
      expect(
        await textOf(stampOne, page: 1),
        contains('Только вторая страница'),
      );
      expect(
        await textOf(stampOne, page: 2),
        isNot(contains('Только вторая страница')),
      );
      expect(_metrics(singlePageJob)['pages_stamped'], 1);

      // Факсимиле с белым фоном: PNG → удаление фона → штамп.
      final image = img.Image(width: 200, height: 80, numChannels: 3);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(
        image,
        x1: 10,
        y1: 20,
        x2: 190,
        y2: 32,
        color: img.ColorRgb8(20, 40, 150),
      );
      final signaturePng = File(p.join(inputDir.path, 'signature.png'))
        ..writeAsBytesSync(img.encodePng(image));
      final imageJob = await runJob('pdf.signatureStamp', <String, Object?>{
        'source': source.path,
        'imagePath': signaturePng.path,
        'x': 40,
        'y': 40,
        'width': 240,
        'height': 80,
        'outputDir': outputDir.path,
      });
      final imageStamped = File(_outputs(imageJob).single);
      expect(_metrics(imageJob)['has_image'], isTrue);
      expect(await engine.validate(imageStamped), isTrue);
      final png = File(p.join(sandbox.path, 'stamp_render.png'));
      await engine.renderPage(imageStamped, 0, png, dpi: 72);
      final rendered = img.decodePng(await png.readAsBytes())!;
      // Внутри области штампа (y — от нижнего края) есть синие пиксели,
      // а фон вокруг остаётся белым (белый фон PNG удалён).
      final imageTop = 595.28 - 40 - 80;
      var blue = 0;
      for (
        var y = (imageTop - 5).round();
        y < (imageTop + 85).round() && y < rendered.height;
        y++
      ) {
        for (var x = 42; x < 276 && x < rendered.width; x++) {
          final pixel = rendered.getPixel(x, y);
          if (pixel.b > pixel.r + 40 && pixel.b > 80) blue++;
        }
      }
      expect(blue, greaterThan(20));
      final background = rendered.getPixel(280, (imageTop + 4).round());
      expect(background.r, greaterThan(230));
      expect(background.g, greaterThan(230));
      expect(background.b, greaterThan(230));

      final badStamp = await runJob('pdf.signatureStamp', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(badStamp.status, JobStatus.failed);
    },
    skip: skipReason,
  );

  test('pdf.fillForm: поля, flatten, карточка реквизитов и переопределение значений', () async {
    final form = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/form-acroform.pdf',
    );
    final card = await cards.saveCard(
      title: 'Договор — физлицо',
      kind: 'person',
      fields: const <String, String>{
        'full_name': 'Пётр Сидоров',
        'subscribed': 'true',
        'plan': 'Pro',
      },
    );
    final job = await runJob('pdf.fillForm', <String, Object?>{
      'source': form.path,
      'cardId': card.id,
      'flatten': false,
      'values': <String, String>{
        'notes': 'Примечание из задания',
        'reference': 'HACK',
      },
      'outputDir': outputDir.path,
    });
    final filled = File(_outputs(job).single);
    expect(_metrics(job)['card_id'], card.id);
    expect(_metrics(job)['flatten'], isFalse);
    final fields = await engine.formFields(filled);
    expect(
      fields.firstWhere((field) => field.name == 'full_name').value,
      'Пётр Сидоров',
    );
    expect(
      fields.firstWhere((field) => field.name == 'notes').value,
      contains('Примечание из задания'),
    );
    expect(
      fields.firstWhere((field) => field.name == 'reference').value,
      'LOCKED-123',
    );
    expect(await textOf(filled), contains('Пётр Сидоров'));

    final flatJob = await runJob('pdf.fillForm', <String, Object?>{
      'source': form.path,
      'values': <String, String>{'full_name': 'Мария Иванова'},
      'flatten': true,
      'outputDir': outputDir.path,
    });
    final flat = File(_outputs(flatJob).single);
    expect(await engine.formFields(flat), isEmpty);
    expect(await textOf(flat), contains('Мария Иванова'));

    final noValues = await runJob('pdf.fillForm', <String, Object?>{
      'source': form.path,
    }, expectDone: false);
    expect(noValues.status, JobStatus.failed);
    final missingCard = await runJob('pdf.fillForm', <String, Object?>{
      'source': form.path,
      'cardId': 'missing-card',
    }, expectDone: false);
    expect(missingCard.status, JobStatus.failed);
    expect(missingCard.error, contains('не найдена'));
  }, skip: skipReason);

  test('pdf.diff: текстовый отчёт и визуальные отличия страниц', () async {
    final a = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      name: 'before.pdf',
    );
    final bSource = await copyFixture(
      'donors/SnapOtter/tests/fixtures/document/valid/multipage-6.pdf',
      name: 'extra.pdf',
    );
    final b = File(p.join(inputDir.path, 'after.pdf'));
    await engine.merge(<File>[a, bSource], b);
    final job = await runJob('pdf.diff', <String, Object?>{
      'sources': <String>[a.path, b.path],
      'mode': 'both',
      'dpi': 40,
      'outputDir': outputDir.path,
    }, timeout: const Duration(minutes: 2));
    final outputs = _outputs(job).map(File.new).toList();
    final reportFile = outputs.firstWhere((f) => p.extension(f.path) == '.txt');
    final report = await reportFile.readAsString();
    expect(report, contains('Сравнение документов'));
    expect(report, contains('+'));
    final pngs = outputs.where((f) => p.extension(f.path) == '.png').toList();
    expect(pngs, hasLength(9));
    final metrics = _metrics(job);
    expect(metrics['text_identical'], isFalse);
    expect(metrics['added_chars'], greaterThan(0));
    expect(metrics['pages_a'], 3);
    expect(metrics['pages_b'], 9);
    expect(
      metrics['visual_changed_pages'],
      containsAll(<int>[4, 5, 6, 7, 8, 9]),
    );
    expect(metrics['removed_pixels'], 0);

    final sameJob = await runJob('pdf.diff', <String, Object?>{
      'sources': <String>[a.path, a.path],
      'mode': 'text',
      'outputDir': outputDir.path,
    });
    final sameMetrics = _metrics(sameJob);
    expect(sameMetrics['text_identical'], isTrue);
    expect(sameMetrics['text_similarity'], 1.0);
  }, skip: skipReason);

  test(
    'pdf.print: N-up, буклет и разделение разворотов',
    () async {
      final source = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      );
      final nupJob = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'nUp',
        'perSheet': 4,
        'landscape': true,
        'dpi': 48,
        'outputDir': outputDir.path,
      }, timeout: const Duration(minutes: 2));
      final nup = File(_outputs(nupJob).single);
      expect((await engine.info(nup)).pageCount, 1);
      final nupGeom = (await engine.pageGeometries(nup)).first;
      expect(nupGeom.width, closeTo(841.89, 0.2));
      expect(nupGeom.height, closeTo(595.28, 0.2));
      expect(_metrics(nupJob)['sheets'], 1);
      expect(_metrics(nupJob)['per_sheet'], 4);
      expect(await engine.validate(nup), isTrue);

      final bookletJob = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'booklet',
        'dpi': 48,
        'outputDir': outputDir.path,
      }, timeout: const Duration(minutes: 2));
      final booklet = File(_outputs(bookletJob).single);
      expect((await engine.info(booklet)).pageCount, 2);
      expect(_metrics(bookletJob)['padded_pages'], 4);
      expect(_metrics(bookletJob)['sheets'], 2);

      final spreadJob = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'spread',
        'outputDir': outputDir.path,
      });
      final spread = File(_outputs(spreadJob).single);
      final geometries = await engine.pageGeometries(spread);
      expect(geometries, hasLength(6));
      expect(geometries[0].width, closeTo(419.53 / 2, 0.5));
      expect(geometries[1].width, closeTo(419.53 / 2, 0.5));
      expect(await engine.validate(spread), isTrue);
      final spreadText = await textOf(spread);
      expect(spreadText, contains('Page 1'));
      expect(spreadText, contains('Page 3'));

      final bad = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'poster',
      }, expectDone: false);
      expect(bad.status, JobStatus.failed);
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'QR: генерация листов-разделителей и автоматическое разделение пачек',
    () async {
      final source = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      );
      final sheetsJob = await runJob('pdf.qrSheets', <String, Object?>{
        'payloads': <String>['Договор 42', 'Акт сверки'],
        'title': 'Разделитель сканов',
        'outputDir': outputDir.path,
      });
      final sheets = File(_outputs(sheetsJob).single);
      expect((await engine.info(sheets)).pageCount, 2);
      expect(_metrics(sheetsJob)['sheets'], 2);

      final pages12 = File(p.join(sandbox.path, 'p12.pdf'));
      final page3 = File(p.join(sandbox.path, 'p3.pdf'));
      final qr1 = File(p.join(sandbox.path, 'qr1.pdf'));
      final qr2 = File(p.join(sandbox.path, 'qr2.pdf'));
      await engine.extractPages(source, const <int>[0, 1], pages12);
      await engine.extractPages(source, const <int>[2], page3);
      await engine.extractPages(sheets, const <int>[0], qr1);
      await engine.extractPages(sheets, const <int>[1], qr2);
      final scan = File(p.join(inputDir.path, 'scan_pack.pdf'));
      await engine.merge(<File>[pages12, qr1, page3, qr2], scan);

      final splitJob = await runJob('pdf.qrSplit', <String, Object?>{
        'source': scan.path,
        'dpi': 144,
        'outputDir': outputDir.path,
      }, timeout: const Duration(minutes: 2));
      final outputs = _outputs(splitJob).map(File.new).toList();
      expect(outputs, hasLength(2));
      expect(_metrics(splitJob)['qr_pages'], 2);
      expect(_metrics(splitJob)['groups'], 2);
      expect(_metrics(splitJob)['labels'], <String>[
        'Договор 42',
        'Акт сверки',
      ]);
      expect(p.basename(outputs[0].path), contains('Договор_42'));
      expect(p.basename(outputs[1].path), contains('Акт_сверки'));
      expect((await engine.info(outputs[0])).pageCount, 2);
      expect((await engine.info(outputs[1])).pageCount, 1);
      expect(await textOf(outputs[0]), contains('Page 1'));
      expect(await textOf(outputs[1]), contains('Page 3'));

      final noQr = await runJob('pdf.qrSplit', <String, Object?>{
        'source': source.path,
        'dpi': 144,
      }, expectDone: false);
      expect(noQr.status, JobStatus.failed);
      expect(noQr.error, contains('QR-листы'));
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'pdf.repair и pdf.linearize: восстановление XRef и fast web view',
    () async {
      final original = await copyFixture(
        'donors/SnapOtter/tests/fixtures/document/valid/test-3page.pdf',
      );
      final text = latin1.decode(await original.readAsBytes());
      final index = text.lastIndexOf('startxref');
      final digitStart = text.indexOf('\n', index) + 1;
      final digitEnd = text.indexOf('\n', digitStart);
      final damagedBytes = latin1.encode(
        '${text.substring(0, digitStart)}999999${text.substring(digitEnd)}',
      );
      final damaged = File(p.join(inputDir.path, 'damaged.pdf'))
        ..writeAsBytesSync(damagedBytes);

      final repairJob = await runJob('pdf.repair', <String, Object?>{
        'source': damaged.path,
        'outputDir': outputDir.path,
      });
      final repaired = File(_outputs(repairJob).single);
      expect((await engine.info(repaired)).pageCount, 3);
      expect(await engine.validate(repaired), isTrue);
      expect(await damaged.readAsBytes(), damagedBytes);
      expect(tempManager.rootDir.listSync(), isEmpty);

      final bad = File(p.join(inputDir.path, 'broken.pdf'))
        ..writeAsBytesSync(utf8.encode('not a pdf at all'));
      final badJob = await runJob('pdf.repair', <String, Object?>{
        'source': bad.path,
        'outputDir': outputDir.path,
      }, expectDone: false);
      expect(badJob.status, JobStatus.failed);

      final linear = await runJob('pdf.linearize', <String, Object?>{
        'source': original.path,
        'outputDir': outputDir.path,
      });
      final linearFile = File(_outputs(linear).single);
      expect(await engine.validate(linearFile), isTrue);
      final check = await Process.run(
        'engines/qpdf.exe',
        <String>['--check-linearization', linearFile.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(check.exitCode, 0, reason: '${check.stdout}\n${check.stderr}');
      expect(_metrics(linear)['linearized'], isTrue);
    },
    skip: skipReason,
  );

  test('pdf.merge: не-PDF источник (изображение) конвертируется через convert.file', () async {
    final imageFile = File(p.join(inputDir.path, 'picture.png'));
    await imageFile.writeAsBytes(
      img.encodePng(img.Image(width: 32, height: 24)),
      flush: true,
    );
    final pdfFixture = await copyFixture(
      'test/fixtures/signature/signed.pdf',
      name: 'doc.pdf',
    );
    queue.registerHandler('convert.file', (context) async {
      final source = File(context.input['source']! as String);
      final outDir = Directory(context.input['outputDir']! as String);
      await outDir.create(recursive: true);
      final bytes = await ImagePdfWriter.imageBytesToPdf(
        await source.readAsBytes(),
      );
      final target = File(
        p.join(outDir.path, '${p.basenameWithoutExtension(source.path)}.pdf'),
      );
      await target.writeAsBytes(bytes, flush: true);
      return JobOutcome(
        outputs: <String>[target.path],
        bytesIn: await source.length(),
        bytesOut: bytes.length,
      );
    });
    final job = await runJob('pdf.merge', <String, Object?>{
      'sources': <String>[imageFile.path, pdfFixture.path],
      'outputDir': outputDir.path,
    });
    final merged = File(_outputs(job).single);
    expect(await merged.exists(), isTrue);
    expect(_metrics(job)['converted'], 1);
    expect(_metrics(job)['inputs'], 2);
    expect(_metrics(job)['pages'], greaterThanOrEqualTo(2));
    final info = await engine.info(merged);
    expect(info.pageCount, greaterThanOrEqualTo(2));
  }, skip: skipReason);
}
