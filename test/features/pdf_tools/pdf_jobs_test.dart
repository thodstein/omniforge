import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/image_pdf.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/cancellation.dart';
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

import '../../support/fake_pdf_engine.dart';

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

class _HugeGeometryPdfEngine extends FakePdfEngine {
  @override
  Future<List<PdfPageGeometry>> pageGeometries(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await super.pageGeometries(file, password: password, cancel: cancel);
    return const <PdfPageGeometry>[
      PdfPageGeometry(width: 200000, height: 200000),
    ];
  }
}

class _AndroidLikeFakePdfEngine extends FakePdfEngine
    implements PdfEngineCapabilities {
  @override
  bool get redactionRasterizes => true;

  @override
  bool get supportsLinearize => false;
}

class _PartialFormFakePdfEngine extends FakePdfEngine
    implements PdfFormFillReporter {
  @override
  Future<PdfFormFillResult> fillFormWithReport(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    final file = await fillForm(
      source,
      target,
      values,
      flatten: flatten,
      password: password,
      cancel: cancel,
    );
    return PdfFormFillResult(
      file: file,
      filledFields: const <String>['full_name'],
      unfilledFields: const <String>['readonly_field', 'missing_field'],
      radioFields: const <String>['radio_bad'],
    );
  }
}

class _NonEmbeddedFontsFakePdfEngine extends FakePdfEngine
    implements PdfNonEmbeddedFontsReporter {
  @override
  Future<List<String>> nonEmbeddedFonts(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async => const <String>['Times-Roman'];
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
        'test/fixtures/pdf/test-3page.pdf',
        name: 'a.pdf',
      );
      final b = await copyFixture(
        'test/fixtures/pdf/multipage-6.pdf',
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

      final rangesEndDir = Directory(p.join(outputDir.path, 'ranges_end'))
        ..createSync(recursive: true);
      final rangesEndJob = await runJob('pdf.split', <String, Object?>{
        'source': merged.path,
        'mode': 'ranges',
        'ranges': '1-2, 4, 7-End',
        'outputDir': rangesEndDir.path,
      });
      final endOutputs = _outputs(rangesEndJob).map(File.new).toList();
      expect(endOutputs, hasLength(3));
      expect(await engine.info(endOutputs[0]).then((i) => i.pageCount), 2);
      expect(await engine.info(endOutputs[1]).then((i) => i.pageCount), 1);
      expect(await engine.info(endOutputs[2]).then((i) => i.pageCount), 3);
      expect(_metrics(rangesEndJob)['labels'], <String>['1-2', '4', '7-9']);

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
        'test/fixtures/pdf/mushroom-life.pdf',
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
      expect(_metrics(bookmarkJob)['bookmark_depth'], 0);

      // Ограничение глубины закладок: только верхний уровень H1.
      final bookmarkDepthDir = Directory(p.join(outputDir.path, 'bookmarks_d1'))
        ..createSync(recursive: true);
      final bookmarkDepthJob = await runJob('pdf.split', <String, Object?>{
        'source': bookmarked.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 1,
        'outputDir': bookmarkDepthDir.path,
      });
      final depthOutputs = _outputs(bookmarkDepthJob).map(File.new).toList();
      expect(depthOutputs, hasLength(3));
      expect(_metrics(bookmarkDepthJob)['bookmark_depth'], 1);
      expect(
        depthOutputs.any(
          (file) => p.basename(file.path).contains('Спороношение'),
        ),
        isTrue,
      );
      expect(
        depthOutputs.any((file) => p.basename(file.path).contains('Мицелий')),
        isFalse,
      );
      var depthTotalPages = 0;
      for (final file in depthOutputs) {
        depthTotalPages += (await engine.info(file)).pageCount;
      }
      expect(depthTotalPages, 4);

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
    final scan = await copyFixture('test/fixtures/pdf/ocr-scanned.pdf');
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
      final source = await copyFixture('test/fixtures/pdf/test-3page.pdf');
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
      'test/fixtures/pdf/test-3page.pdf',
      name: 'base.pdf',
    );
    final overlayFile = File(p.join(sandbox.path, 'pii_overlay.pdf'));
    await overlayFile.writeAsBytes(
      await PdfOverlayBuilder.textOverlayPdf(
        pageSize: const PdfSize(419.53, 595.28),
        texts: const <PdfOverlayText>[
          PdfOverlayText(
            text: 'Договор: ИНН 7707083893, почта user@example.com (копия)',
            x: 36,
            y: 320,
            width: 360,
            height: 20,
            fontSize: 11,
          ),
          PdfOverlayText(
            text: 'Открытый текст без ПДн',
            x: 36,
            y: 270,
            width: 300,
            height: 18,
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
    expect(metrics['redaction_rasterized'], isFalse);
    // Консервативная редакция всей строки: ни одного фрагмента PII, включая
    // соседние части строки в пропорциональном шрифте, не остаётся.
    for (var page = 0; page < 3; page++) {
      final pageText = await textOf(redacted, page: page);
      expect(pageText, isNot(contains('7707083893')));
      expect(pageText, isNot(contains('7707')));
      expect(pageText, isNot(contains('083893')));
      expect(pageText, isNot(contains('user@example.com')));
      expect(pageText, isNot(contains('example.com')));
      expect(pageText, isNot(contains('@example')));
      expect(pageText, contains('Открытый текст без ПДн'));
      expect(pageText, contains('Page ${page + 1}'));
    }
    expect((await engine.info(redacted)).metadata, isEmpty);

    // Ручная область: заголовок mushroom-life.pdf.
    final mushroom = await copyFixture('test/fixtures/pdf/mushroom-life.pdf');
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
    final mushroom = await copyFixture('test/fixtures/pdf/mushroom-life.pdf');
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
    expect(_metrics(pdfaJob)['structuralOnly'], isTrue);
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
    expect(reportText, contains('без сертификации ISO 19005'));
    expect(reportText, contains('не заменяет сертификацию'));
    expect(_metrics(validateGood)['pdfa_valid'], isTrue);
    expect(_metrics(validateGood)['pdf_valid'], isTrue);
    expect(_metrics(validateGood)['structuralOnly'], isTrue);
    expect(_metrics(validateGood)['certified'], isFalse);
    expect(_metrics(validateGood)['warnings'], isNotEmpty);

    final plain = await copyFixture('test/fixtures/pdf/test-3page.pdf');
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
      final source = await copyFixture('test/fixtures/pdf/mushroom-life.pdf');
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
      final source = await copyFixture('test/fixtures/pdf/test-3page.pdf');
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
    final form = await copyFixture('test/fixtures/pdf/form-acroform.pdf');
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
        'color_pick': 'Yes',
      },
      'outputDir': outputDir.path,
    });
    final filled = File(_outputs(job).single);
    expect(_metrics(job)['card_id'], card.id);
    expect(_metrics(job)['flatten'], isFalse);
    // Read-only поле reference не считается заполненным и попадает в отчёт.
    expect(_metrics(job)['fields_requested'], 6);
    expect(_metrics(job)['fields_set'], 5);
    expect(_metrics(job)['fields_unfilled'], <Object?>['reference']);
    expect(_metrics(job)['radio_fields'], isEmpty);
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
    final planField = fields.firstWhere((field) => field.name == 'color_pick');
    expect(planField.type, 'radio');
    expect(planField.value, 'Yes');
    expect(planField.options, containsAll(<String>['Yes', 'No']));
    expect(await textOf(filled), contains('Пётр Сидоров'));

    final badRadioJob = await runJob('pdf.fillForm', <String, Object?>{
      'source': form.path,
      'values': <String, String>{'color_pick': 'Purple', 'unknown': 'x'},
      'flatten': false,
      'outputDir': outputDir.path,
    });
    expect(_metrics(badRadioJob)['fields_set'], 0);
    expect(
      _metrics(badRadioJob)['fields_unfilled'],
      containsAll(<Object?>['color_pick', 'unknown']),
    );
    expect(_metrics(badRadioJob)['radio_fields'], <Object?>['color_pick']);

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
      'test/fixtures/pdf/test-3page.pdf',
      name: 'before.pdf',
    );
    final bSource = await copyFixture(
      'test/fixtures/pdf/multipage-6.pdf',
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
      final source = await copyFixture('test/fixtures/pdf/test-3page.pdf');
      final nupJob = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'nUp',
        'perSheet': 4,
        'landscape': true,
        'dpi': 72,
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
        'dpi': 72,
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

      final lowDpi = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'nUp',
        'dpi': 71,
      }, expectDone: false);
      expect(lowDpi.status, JobStatus.failed);
      expect(lowDpi.error, contains('72…600'));

      // Без явного dpi печатная раскладка использует 200 DPI (печатное качество).
      final defaultDpiJob = await runJob('pdf.print', <String, Object?>{
        'source': source.path,
        'layout': 'nUp',
        'perSheet': 4,
        'outputDir': outputDir.path,
      }, timeout: const Duration(minutes: 2));
      expect(_metrics(defaultDpiJob)['dpi'], 200);
    },
    skip: skipReason,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'QR: генерация листов-разделителей и автоматическое разделение пачек',
    () async {
      final source = await copyFixture('test/fixtures/pdf/test-3page.pdf');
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
      final original = await copyFixture('test/fixtures/pdf/test-3page.pdf');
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

  test(
    'pdf.metadata: чтение, изменение Info/XMP, stripAll и вложения',
    () async {
      final mushroom = await copyFixture('test/fixtures/pdf/mushroom-life.pdf');
      final originalBytes = await mushroom.readAsBytes();
      final readJob = await runJob('pdf.metadata', <String, Object?>{
        'source': mushroom.path,
        'readOnly': true,
      });
      expect(_outputs(readJob), isEmpty);
      final readMetrics = _metrics(readJob);
      expect(readMetrics['read_only'], isTrue);
      expect(readMetrics['has_xmp'], isFalse);
      expect((readMetrics['metadata'] as Map)['creator'], 'TeX');

      final updateJob = await runJob('pdf.metadata', <String, Object?>{
        'source': mushroom.path,
        'outputDir': outputDir.path,
        'title': 'Новый заголовок',
        'author': 'Иван Петров',
        'subject': 'Тема',
        'keywords': <String>['альфа', 'бета'],
        'creator': 'OmniForge',
      });
      final updated = File(_outputs(updateJob).single);
      expect(p.basename(updated.path), 'mushroom-life_metadata.pdf');
      expect(await mushroom.readAsBytes(), originalBytes);
      final updateMetrics = _metrics(updateJob);
      expect(
        updateMetrics['metadata_after'],
        containsPair('title', 'Новый заголовок'),
      );
      expect((updateMetrics['metadata_after'] as Map)['author'], 'Иван Петров');
      expect(updateMetrics['has_xmp_after'], isTrue);
      expect(updateMetrics['strip_all'], isFalse);
      final meta = await engine.readMetadata(updated);
      expect(meta.title, 'Новый заголовок');
      expect(meta.author, 'Иван Петров');
      expect(meta.subject, 'Тема');
      expect(meta.keywords, 'альфа, бета');
      expect(meta.creator, 'OmniForge');
      expect(meta.producer, 'pdfTeX-1.40.26');
      expect(meta.hasXmp, isTrue);
      expect(await engine.validate(updated), isTrue);

      final stripJob = await runJob('pdf.metadata', <String, Object?>{
        'source': updated.path,
        'outputDir': outputDir.path,
        'stripAll': true,
        'title': 'Только заголовок',
      });
      final stripped = File(_outputs(stripJob).single);
      final stripMetrics = _metrics(stripJob);
      expect(stripMetrics['strip_all'], isTrue);
      expect(stripMetrics['metadata_after'], <String, Object?>{
        'title': 'Только заголовок',
      });
      final strippedMeta = await engine.readMetadata(stripped);
      expect(strippedMeta.toMap(), <String, String>{
        'title': 'Только заголовок',
      });
      expect(strippedMeta.hasXmp, isTrue);

      final emptyJob = await runJob('pdf.metadata', <String, Object?>{
        'source': updated.path,
        'outputDir': outputDir.path,
        'stripAll': true,
      });
      final emptyFile = File(_outputs(emptyJob).single);
      final emptyMeta = await engine.readMetadata(emptyFile);
      expect(emptyMeta.toMap(), isEmpty);
      expect(emptyMeta.hasXmp, isFalse);

      final portfolio = await copyFixture(
        'test/fixtures/pdf/viewer-portfolio-sample.pdf',
        name: 'portfolio.pdf',
      );
      final removeAttJob = await runJob('pdf.metadata', <String, Object?>{
        'source': portfolio.path,
        'outputDir': outputDir.path,
        'removeAttachments': true,
      });
      final noAtt = File(_outputs(removeAttJob).single);
      final check = await Process.run(
        'engines/qpdf.exe',
        <String>['--json', '--json-key=attachments', noAtt.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(check.exitCode, 0, reason: '${check.stdout}\n${check.stderr}');
      final decoded = jsonDecode(check.stdout as String) as Map;
      expect((decoded['attachments'] as Map).isEmpty, isTrue);

      final bad = await runJob('pdf.metadata', <String, Object?>{
        'source': mushroom.path,
        'keywords': 42,
      }, expectDone: false);
      expect(bad.status, JobStatus.failed);
      expect(bad.error, contains('должно быть строкой'));
    },
    skip: skipReason,
  );

  test(
    'pdf.toImages: экспорт страниц в PNG/JPG, диапазоны, grayscale и ошибки',
    () async {
      final source = await copyFixture('test/fixtures/pdf/test-3page.pdf');
      final originalBytes = await source.readAsBytes();
      final jpgDir = Directory(p.join(outputDir.path, 'jpg'))
        ..createSync(recursive: true);
      final jpgJob = await runJob('pdf.toImages', <String, Object?>{
        'source': source.path,
        'outputDir': jpgDir.path,
        'pages': '1,3',
        'dpi': 72,
        'format': 'jpg',
        'quality': 80,
        'grayscale': true,
      });
      final jpgOutputs = _outputs(jpgJob).map(File.new).toList();
      expect(jpgOutputs.map((file) => p.basename(file.path)).toList(), <String>[
        'test-3page-page-001.jpg',
        'test-3page-page-003.jpg',
      ]);
      final jpgMetrics = _metrics(jpgJob);
      expect(jpgMetrics['pages'], 2);
      expect(jpgMetrics['page_numbers'], <int>[1, 3]);
      expect(jpgMetrics['format'], 'jpg');
      expect(jpgMetrics['quality'], 80);
      expect(jpgMetrics['grayscale'], isTrue);
      final geometry = (await engine.pageGeometries(source)).first;
      final jpgImage = img.decodeJpg(await jpgOutputs.first.readAsBytes());
      expect(jpgImage, isNotNull);
      expect(jpgImage!.width, closeTo(geometry.width, 2));
      expect(jpgImage.height, closeTo(geometry.height, 2));
      final pixel = jpgImage.getPixel(
        jpgImage.width ~/ 2,
        jpgImage.height ~/ 2,
      );
      expect(pixel.r, pixel.g);
      expect(pixel.g, pixel.b);

      final pngDir = Directory(p.join(outputDir.path, 'png'))
        ..createSync(recursive: true);
      final pngJob = await runJob('pdf.toImages', <String, Object?>{
        'source': source.path,
        'outputDir': pngDir.path,
        'pages': '2',
        'dpi': 72,
        'format': 'png',
      });
      final pngFile = File(_outputs(pngJob).single);
      expect(p.basename(pngFile.path), 'test-3page-page-002.png');
      final pngImage = img.decodePng(await pngFile.readAsBytes());
      expect(pngImage, isNotNull);
      expect(pngImage!.width, closeTo(geometry.width, 2));
      expect(await source.readAsBytes(), originalBytes);

      final bad = await runJob('pdf.toImages', <String, Object?>{
        'source': source.path,
        'outputDir': pngDir.path,
        'pages': '99',
      }, expectDone: false);
      expect(bad.status, JobStatus.failed);
      expect(bad.error, contains('выходит за пределы'));
    },
    skip: skipReason,
  );

  test('pdf.flatten: объединение формы и удаление аннотаций', () async {
    final form = await copyFixture('test/fixtures/pdf/form-acroform.pdf');
    final filled = File(p.join(inputDir.path, 'filled_form.pdf'));
    await engine.fillForm(form, filled, const <String, String>{
      'full_name': 'Мария Иванова',
    }, flatten: false);
    final formJob = await runJob('pdf.flatten', <String, Object?>{
      'source': filled.path,
      'outputDir': outputDir.path,
      'annotations': false,
      'forms': true,
    });
    final flatForms = File(_outputs(formJob).single);
    expect(p.basename(flatForms.path), 'filled_form_flattened.pdf');
    expect(await engine.validate(flatForms), isTrue);
    expect(await engine.formFields(flatForms), isEmpty);
    expect(await engine.extractText(flatForms), contains('Мария Иванова'));
    final metrics = _metrics(formJob);
    expect(metrics['forms'], isTrue);
    expect(metrics['annotations_flattened'], isFalse);
    expect(metrics['pages'], 2);

    final base = await copyFixture(
      'test/fixtures/pdf/test-3page.pdf',
      name: 'ann_src.pdf',
    );
    final annotated = File(p.join(inputDir.path, 'annotated.pdf'));
    final script = File(p.join(sandbox.path, 'annot.js'))
      ..writeAsStringSync('''
var doc = new PDFDocument(${jsonEncode(base.path.replaceAll('\\', '/'))});
var page = doc.loadPage(0);
var square = page.createAnnotation("Square");
square.setRect([72, 72, 172, 152]);
doc.save(${jsonEncode(annotated.path.replaceAll('\\', '/'))}, "garbage=deduplicate,compress=yes");
''');
    final mk = await Process.run(
      'engines/mutool.exe',
      <String>['run', script.path],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(mk.exitCode, 0, reason: '${mk.stdout}\n${mk.stderr}');
    final annotJob = await runJob('pdf.flatten', <String, Object?>{
      'source': annotated.path,
      'outputDir': outputDir.path,
      'annotations': true,
      'forms': false,
    });
    final flatAnnots = File(_outputs(annotJob).single);
    final show = await Process.run(
      'engines/mutool.exe',
      <String>['show', flatAnnots.path, 'pages/1/Annots'],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final annotsText = (show.stdout as String).trim();
    expect(
      annotsText == 'null' ||
          annotsText.replaceAll(RegExp(r'\s+'), '').contains('[]'),
      isTrue,
      reason: annotsText,
    );

    final noop = await runJob('pdf.flatten', <String, Object?>{
      'source': annotated.path,
      'outputDir': outputDir.path,
      'annotations': false,
      'forms': false,
    }, expectDone: false);
    expect(noop.status, JobStatus.failed);
    expect(noop.error, contains('Не выбрано действие'));
  }, skip: skipReason);

  group('pdf.split / pdf.metadata / pdf.toImages / pdf.flatten (FakePdfEngine)', () {
    late Directory fakeSandbox;
    late Directory fakeInput;
    late Directory fakeOutput;
    late TempFileManager fakeTemp;
    late AppDatabase fakeDb;
    late JobQueueService fakeQueue;
    late FakePdfEngine fakeEngine;
    var fakeCounter = 0;

    Future<Job> runFakeJob(
      String kind,
      Map<String, Object?> input, {
      bool expectDone = true,
    }) async {
      final id = await fakeQueue.enqueue(
        JobRequest(kind: kind, input: input, id: 'fakejob_${fakeCounter++}'),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (true) {
        final job = await fakeDb.jobById(id);
        if (job != null && JobStatus.finished.contains(job.status)) {
          if (expectDone) expect(job.status, JobStatus.done, reason: job.error);
          return job;
        }
        if (DateTime.now().isAfter(deadline)) {
          fail('Задание $id не завершилось вовремя (${job?.status})');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    Future<Job> runWithEngine(
      FakePdfEngine engine,
      String kind,
      Map<String, Object?> input,
      String tag, {
      bool expectDone = true,
    }) async {
      final dir = Directory(p.join(fakeSandbox.path, 'custom_$tag'))
        ..createSync(recursive: true);
      final db = AppDatabase.memory();
      final queue = JobQueueService(
        database: db,
        tempFileManager: TempFileManager(Directory(p.join(dir.path, 'temp'))),
        maxConcurrent: 1,
      );
      registerPdfJobHandlers(queue, engine);
      try {
        final id = await queue.enqueue(
          JobRequest(
            kind: kind,
            input: input,
            id: 'custom_${tag}_${fakeCounter++}',
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 30));
        while (true) {
          final job = await db.jobById(id);
          if (job != null && JobStatus.finished.contains(job.status)) {
            if (expectDone) {
              expect(job.status, JobStatus.done, reason: job.error);
            }
            return job;
          }
          if (DateTime.now().isAfter(deadline)) {
            fail('Задание $id не завершилось вовремя (${job?.status})');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      } finally {
        queue.dispose();
        await db.close();
      }
    }

    setUp(() async {
      fakeCounter = 0;
      fakeSandbox = await Directory.systemTemp.createTemp(
        'omniforge_pdf_jobs_fake_',
      );
      fakeInput = Directory(p.join(fakeSandbox.path, 'input'))
        ..createSync(recursive: true);
      fakeOutput = Directory(p.join(fakeSandbox.path, 'output'))
        ..createSync(recursive: true);
      fakeTemp = TempFileManager(Directory(p.join(fakeSandbox.path, 'temp')));
      fakeDb = AppDatabase.memory();
      fakeEngine = FakePdfEngine();
      fakeQueue = JobQueueService(
        database: fakeDb,
        tempFileManager: fakeTemp,
        maxConcurrent: 1,
      );
      registerPdfJobHandlers(fakeQueue, fakeEngine);
    });

    tearDown(() async {
      fakeQueue.dispose();
      await fakeDb.close();
      if (await fakeSandbox.exists()) await fakeSandbox.delete(recursive: true);
    });

    test('pdf.metadata: readOnly, поля, очистка, stripAll и ошибки', () async {
      final source = File(p.join(fakeInput.path, 'doc.pdf'))
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
      fakeEngine.metadata = const PdfMetadata(
        title: 'Исходный',
        author: 'Автор',
        keywords: 'раз, два',
        hasXmp: true,
      );

      final readJob = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'readOnly': true,
      });
      expect(_outputs(readJob), isEmpty);
      final readMetrics = _metrics(readJob);
      expect(readMetrics['read_only'], isTrue);
      expect(readMetrics['has_xmp'], isTrue);
      expect(readMetrics['metadata'], <String, Object?>{
        'title': 'Исходный',
        'author': 'Автор',
        'keywords': 'раз, два',
      });
      expect(readMetrics['keyword_list'], <String>['раз', 'два']);
      expect(
        fakeEngine.calls.where((call) => call['operation'] == 'updateMetadata'),
        isEmpty,
      );

      final outDir = Directory(p.join(fakeOutput.path, 'meta'))
        ..createSync(recursive: true);
      final updateJob = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'outputDir': outDir.path,
        'title': ' Новый ',
        'author': '',
        'keywords': <String>['альфа', 'бета'],
        'creator': 'OmniForge',
        'fields': <String, Object?>{'subject': 'Тема'},
      });
      final updated = File(_outputs(updateJob).single);
      expect(p.basename(updated.path), 'doc_metadata.pdf');
      expect(await source.readAsBytes(), utf8.encode('%PDF-1.7 source'));
      final updateMetrics = _metrics(updateJob);
      expect(
        updateMetrics['fields_changed'],
        containsAll(<String>[
          'title',
          'author',
          'subject',
          'keywords',
          'creator',
        ]),
      );
      expect(updateMetrics['metadata_after'], <String, Object?>{
        'title': 'Новый',
        'subject': 'Тема',
        'keywords': 'альфа, бета',
        'creator': 'OmniForge',
      });
      final updateCall = fakeEngine.calls.lastWhere(
        (call) => call['operation'] == 'updateMetadata',
      );
      expect(updateCall['fields'], <String, String>{
        'title': 'Новый',
        'author': '',
        'subject': 'Тема',
        'keywords': 'альфа, бета',
        'creator': 'OmniForge',
      });
      expect(updateCall['stripAll'], isFalse);

      final stripJob = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'outputDir': outDir.path,
        'stripAll': true,
        'removeAttachments': true,
        'title': 'Только',
      });
      final stripMetrics = _metrics(stripJob);
      expect(stripMetrics['strip_all'], isTrue);
      expect(stripMetrics['remove_attachments'], isTrue);
      expect(stripMetrics['metadata_after'], <String, Object?>{
        'title': 'Только',
      });
      final stripCall = fakeEngine.calls.lastWhere(
        (call) => call['operation'] == 'updateMetadata',
      );
      expect(stripCall['stripAll'], isTrue);
      expect(stripCall['removeAttachments'], isTrue);

      final noChanges = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
      }, expectDone: false);
      expect(noChanges.status, JobStatus.failed);
      expect(noChanges.error, contains('Не заданы изменения метаданных'));

      final badKeywords = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'keywords': 42,
      }, expectDone: false);
      expect(badKeywords.status, JobStatus.failed);
      expect(badKeywords.error, contains('должно быть строкой'));

      final tooLong = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'title': 'x' * 4097,
      }, expectDone: false);
      expect(tooLong.status, JobStatus.failed);
      expect(tooLong.error, contains('слишком длинное'));

      final badFields = await runFakeJob('pdf.metadata', <String, Object?>{
        'source': source.path,
        'fields': 'nope',
      }, expectDone: false);
      expect(badFields.status, JobStatus.failed);
      expect(badFields.error, contains('fields'));
    });

    test(
      'pdf.toImages: диапазон, DPI, PNG/JPG, grayscale, без перезаписи, ошибки',
      () async {
        final source = File(p.join(fakeInput.path, 'doc.pdf'))
          ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
        final colored = img.Image(width: 4, height: 4, numChannels: 3);
        for (var y = 0; y < 4; y++) {
          for (var x = 0; x < 4; x++) {
            colored.setPixelRgb(x, y, 200, 80, 20);
          }
        }
        fakeEngine.renderPngBytes = Uint8List.fromList(img.encodePng(colored));

        final pngDir = Directory(p.join(fakeOutput.path, 'png'))
          ..createSync(recursive: true);
        final pngJob = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'pages': '2-3, 2',
          'dpi': 150,
        });
        final pngOutputs = _outputs(pngJob).map(File.new).toList();
        expect(
          pngOutputs.map((file) => p.basename(file.path)).toList(),
          <String>['doc-page-002.png', 'doc-page-003.png'],
        );
        expect(_metrics(pngJob)['pages'], 2);
        expect(_metrics(pngJob)['page_numbers'], <int>[2, 3]);
        expect(_metrics(pngJob)['format'], 'png');
        expect(_metrics(pngJob)['grayscale'], isFalse);
        final renderCalls = fakeEngine.calls
            .where((call) => call['operation'] == 'renderPage')
            .toList();
        expect(renderCalls.map((call) => call['pageIndex']).toList(), <int>[
          1,
          2,
        ]);
        expect(renderCalls.every((call) => call['dpi'] == 150), isTrue);
        final decodedPng = img.decodePng(await pngOutputs.first.readAsBytes());
        expect(decodedPng, isNotNull);
        expect(decodedPng!.width, 4);
        expect(decodedPng.getPixel(0, 0).r, 200);

        final beforeBytes = await pngOutputs.first.readAsBytes();
        final againJob = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'pages': '2',
        });
        final againFile = File(_outputs(againJob).single);
        expect(p.basename(againFile.path), 'doc-page-002_2.png');
        expect(await pngOutputs.first.readAsBytes(), beforeBytes);
        expect(
          fakeEngine.calls.lastWhere(
            (call) => call['operation'] == 'renderPage',
          )['dpi'],
          150,
        );

        final jpgDir = Directory(p.join(fakeOutput.path, 'jpg'))
          ..createSync(recursive: true);
        final jpgJob = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': jpgDir.path,
          'pages': '1',
          'dpi': 200,
          'format': 'JPG',
          'quality': 60,
          'grayscale': true,
        });
        final jpgFile = File(_outputs(jpgJob).single);
        expect(p.basename(jpgFile.path), 'doc-page-001.jpg');
        final jpgBytes = await jpgFile.readAsBytes();
        expect(jpgBytes[0], 0xFF);
        expect(jpgBytes[1], 0xD8);
        final decodedJpg = img.decodeJpg(jpgBytes);
        expect(decodedJpg, isNotNull);
        final pixel = decodedJpg!.getPixel(1, 1);
        expect(pixel.r, pixel.g);
        expect(pixel.g, pixel.b);
        expect(_metrics(jpgJob)['quality'], 60);
        expect(_metrics(jpgJob)['dpi'], 200);

        final grayPngDir = Directory(p.join(fakeOutput.path, 'gray'))
          ..createSync(recursive: true);
        final grayPngJob = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': grayPngDir.path,
          'pages': '1',
          'grayscale': true,
        });
        final grayPng = File(_outputs(grayPngJob).single);
        final decodedGray = img.decodePng(await grayPng.readAsBytes());
        expect(decodedGray, isNotNull);
        expect(decodedGray!.numChannels, 1);

        final badRange = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'pages': '9-12',
        }, expectDone: false);
        expect(badRange.status, JobStatus.failed);
        expect(badRange.error, contains('выходит за пределы'));

        final badFormat = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'format': 'gif',
        }, expectDone: false);
        expect(badFormat.status, JobStatus.failed);
        expect(badFormat.error, contains('Неизвестный формат'));

        final badDpi = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'dpi': 60,
        }, expectDone: false);
        expect(badDpi.status, JobStatus.failed);
        expect(badDpi.error, contains('DPI'));

        final badQuality = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
          'quality': 0,
        }, expectDone: false);
        expect(badQuality.status, JobStatus.failed);
        expect(badQuality.error, contains('Качество'));

        final fileAsDir = File(p.join(fakeSandbox.path, 'not_dir'))
          ..writeAsStringSync('x');
        final badDir = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': fileAsDir.path,
        }, expectDone: false);
        expect(badDir.status, JobStatus.failed);
        expect(badDir.error, contains('указывает на файл'));

        fakeEngine.pageCount = 1001;
        final tooMany = await runFakeJob('pdf.toImages', <String, Object?>{
          'source': source.path,
          'outputDir': pngDir.path,
        }, expectDone: false);
        expect(tooMany.status, JobStatus.failed);
        expect(tooMany.error, contains('Слишком много страниц'));
        fakeEngine.pageCount = 3;
      },
    );

    test('pdf.toImages: лимит пикселей на страницу', () async {
      final source = File(p.join(fakeInput.path, 'doc.pdf'))
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
      final huge = _HugeGeometryPdfEngine();
      final temp = TempFileManager(
        Directory(p.join(fakeSandbox.path, 'temp_huge')),
      );
      final db = AppDatabase.memory();
      final queue = JobQueueService(
        database: db,
        tempFileManager: temp,
        maxConcurrent: 1,
      );
      registerPdfJobHandlers(queue, huge);
      try {
        final id = await queue.enqueue(
          JobRequest(
            kind: 'pdf.toImages',
            input: <String, Object?>{
              'source': source.path,
              'outputDir': fakeOutput.path,
              'dpi': 150,
            },
            id: 'huge_1',
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        Job? job;
        while (true) {
          job = await db.jobById(id);
          if (job != null && JobStatus.finished.contains(job.status)) break;
          if (DateTime.now().isAfter(deadline)) {
            fail('Задание huge_1 не завершилось вовремя');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(job.status, JobStatus.failed);
        expect(job.error, contains('превышен лимит'));
      } finally {
        queue.dispose();
        await db.close();
      }
    });

    test('pdf.split: End/конец в диапазонах и глубина закладок', () async {
      final source = File(p.join(fakeInput.path, 'split.pdf'))
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));

      final rangeJob = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'ranges',
        'ranges': '1, 2-КОНЕЦ',
        'outputDir': fakeOutput.path,
      });
      expect(_metrics(rangeJob)['parts'], 2);
      expect(_metrics(rangeJob)['labels'], <String>['1', '2-3']);
      final rangeCalls = fakeEngine.calls
          .where((call) => call['operation'] == 'extractPages')
          .toList();
      expect(rangeCalls.map((call) => call['pages']).toList(), <Object?>[
        <int>[0],
        <int>[1, 2],
      ]);

      fakeEngine.calls.clear();
      fakeEngine.pageCount = 4;
      fakeEngine.outlineItems = const <PdfOutlineItem>[
        PdfOutlineItem(
          title: 'Глава 1',
          pageIndex: 0,
          children: <PdfOutlineItem>[
            PdfOutlineItem(
              title: 'Раздел 1.1',
              pageIndex: 1,
              children: <PdfOutlineItem>[
                PdfOutlineItem(title: 'Пункт 1.1.1', pageIndex: 2),
              ],
            ),
          ],
        ),
        PdfOutlineItem(title: 'Глава 2', pageIndex: 3),
      ];

      Future<void> expectAllLevels(Object? depth, String dirName) async {
        fakeEngine.calls.clear();
        final dir = Directory(p.join(fakeOutput.path, dirName))
          ..createSync(recursive: true);
        final input = <String, Object?>{
          'source': source.path,
          'mode': 'bookmarks',
          'outputDir': dir.path,
        };
        if (depth != null) input['bookmarkDepth'] = depth;
        final job = await runFakeJob('pdf.split', input);
        expect(_metrics(job)['bookmark_depth'], 0);
        expect(_metrics(job)['parts'], 4);
        expect(_metrics(job)['labels'], <String>[
          'Глава 1',
          'Раздел 1.1',
          'Пункт 1.1.1',
          'Глава 2',
        ]);
        final calls = fakeEngine.calls
            .where((call) => call['operation'] == 'extractPages')
            .toList();
        expect(calls.map((call) => call['pages']).toList(), <Object?>[
          <int>[0],
          <int>[1],
          <int>[2],
          <int>[3],
        ]);
      }

      await expectAllLevels(null, 'bookmarks_all');
      await expectAllLevels(0, 'bookmarks_zero');

      fakeEngine.calls.clear();
      final depthOneDir = Directory(p.join(fakeOutput.path, 'bookmarks_d1'))
        ..createSync(recursive: true);
      final depthOneJob = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 1,
        'outputDir': depthOneDir.path,
      });
      expect(_metrics(depthOneJob)['bookmark_depth'], 1);
      expect(_metrics(depthOneJob)['labels'], <String>['Глава 1', 'Глава 2']);
      final depthOneCalls = fakeEngine.calls
          .where((call) => call['operation'] == 'extractPages')
          .toList();
      expect(depthOneCalls.map((call) => call['pages']).toList(), <Object?>[
        <int>[0, 1, 2],
        <int>[3],
      ]);

      fakeEngine.calls.clear();
      final depthTwoDir = Directory(p.join(fakeOutput.path, 'bookmarks_d2'))
        ..createSync(recursive: true);
      final depthTwoJob = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 2,
        'outputDir': depthTwoDir.path,
      });
      expect(_metrics(depthTwoJob)['labels'], <String>[
        'Глава 1',
        'Раздел 1.1',
        'Глава 2',
      ]);
      final depthTwoCalls = fakeEngine.calls
          .where((call) => call['operation'] == 'extractPages')
          .toList();
      expect(depthTwoCalls.map((call) => call['pages']).toList(), <Object?>[
        <int>[0],
        <int>[1, 2],
        <int>[3],
      ]);

      final badDepth = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 7,
      }, expectDone: false);
      expect(badDepth.status, JobStatus.failed);
      expect(badDepth.error, contains('Глубина закладок'));

      final badDepthText = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 'abc',
      }, expectDone: false);
      expect(badDepthText.status, JobStatus.failed);
      expect(badDepthText.error, contains('Глубина закладок'));

      final badDepthFraction = await runFakeJob('pdf.split', <String, Object?>{
        'source': source.path,
        'mode': 'bookmarks',
        'bookmarkDepth': 1.5,
      }, expectDone: false);
      expect(badDepthFraction.status, JobStatus.failed);
      expect(badDepthFraction.error, contains('Глубина закладок'));
      fakeEngine.pageCount = 3;
    });

    test('pdf.flatten: флаги, метрики, очистка и ошибки', () async {
      final source = File(p.join(fakeInput.path, 'doc.pdf'))
        ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
      final outDir = Directory(p.join(fakeOutput.path, 'flat'))
        ..createSync(recursive: true);
      final job = await runFakeJob('pdf.flatten', <String, Object?>{
        'source': source.path,
        'outputDir': outDir.path,
        'annotations': false,
        'forms': true,
        'removeAnnotations': true,
      });
      final output = File(_outputs(job).single);
      expect(p.basename(output.path), 'doc_flattened.pdf');
      final metrics = _metrics(job);
      expect(metrics['annotations'], isFalse);
      expect(metrics['annotations_flattened'], isFalse);
      expect(metrics['remove_annotations'], isTrue);
      expect(metrics['forms'], isTrue);
      expect(metrics['pages'], 3);
      final callData = fakeEngine.calls.lastWhere(
        (call) => call['operation'] == 'flatten',
      );
      expect(callData['annotations'], isFalse);
      expect(callData['forms'], isTrue);
      expect(callData['removeAnnotations'], isTrue);
      expect(callData['source'], source.path);
      expect(await source.readAsBytes(), utf8.encode('%PDF-1.7 source'));

      final noop = await runFakeJob('pdf.flatten', <String, Object?>{
        'source': source.path,
        'outputDir': outDir.path,
        'annotations': false,
        'forms': false,
      }, expectDone: false);
      expect(noop.status, JobStatus.failed);
      expect(noop.error, contains('Не выбрано действие'));
    });

    test(
      'Android-подобный движок: redaction_rasterized и отказ linearize',
      () async {
        final engine = _AndroidLikeFakePdfEngine();
        final redactSource = File(p.join(fakeInput.path, 'android_redact.pdf'))
          ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
        final redactDir = Directory(p.join(fakeOutput.path, 'android_redact'))
          ..createSync(recursive: true);
        final redactJob = await runWithEngine(
          engine,
          'pdf.redact',
          <String, Object?>{
            'source': redactSource.path,
            'autoPii': true,
            'outputDir': redactDir.path,
          },
          'android_redact',
        );
        expect(_metrics(redactJob)['redaction_rasterized'], isTrue);
        expect(_metrics(redactJob)['regions_count'], 2);
        expect(
          engine.calls.any((call) => call['operation'] == 'redact'),
          isTrue,
        );

        final linearSource = File(p.join(fakeInput.path, 'android_linear.pdf'))
          ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
        final linearDir = Directory(p.join(fakeOutput.path, 'android_linear'))
          ..createSync(recursive: true);
        final linearJob = await runWithEngine(
          engine,
          'pdf.linearize',
          <String, Object?>{
            'source': linearSource.path,
            'outputDir': linearDir.path,
          },
          'android_linear',
          expectDone: false,
        );
        expect(linearJob.status, JobStatus.failed);
        expect(linearJob.error, contains('не поддерживается на Android'));
        expect(
          engine.calls.where((call) => call['operation'] == 'linearize'),
          isEmpty,
        );
      },
    );

    test(
      'fillForm: отчёт о незаполненных полях не считается в fields_set',
      () async {
        final engine = _PartialFormFakePdfEngine();
        final source = File(p.join(fakeInput.path, 'partial_form.pdf'))
          ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
        final outDir = Directory(p.join(fakeOutput.path, 'partial_form'))
          ..createSync(recursive: true);
        final job = await runWithEngine(
          engine,
          'pdf.fillForm',
          <String, Object?>{
            'source': source.path,
            'outputDir': outDir.path,
            'values': <String, String>{
              'full_name': 'Иван',
              'readonly_field': 'нельзя',
              'missing_field': 'нет',
              'radio_bad': 'Purple',
            },
          },
          'partial_form',
        );
        final metrics = _metrics(job);
        expect(metrics['fields_requested'], 4);
        expect(metrics['fields_set'], 1);
        expect(metrics['fields_unfilled'], <Object?>[
          'readonly_field',
          'missing_field',
        ]);
        expect(metrics['radio_fields'], <Object?>['radio_bad']);
        final fillCall = engine.calls.lastWhere(
          (call) => call['operation'] == 'fillForm',
        );
        expect((fillCall['values'] as Map).length, 4);
      },
    );

    test(
      'pdf.toPdfA: structuralOnly и передача имён невстроенных шрифтов',
      () async {
        final source = File(p.join(fakeInput.path, 'pdfa_source.pdf'))
          ..writeAsBytesSync(utf8.encode('%PDF-1.7 source'));
        final okDir = Directory(p.join(fakeOutput.path, 'pdfa_ok'))
          ..createSync(recursive: true);
        final okJob = await runWithEngine(
          FakePdfEngine(),
          'pdf.toPdfA',
          <String, Object?>{
            'source': source.path,
            'conformance': '2b',
            'iccPath': 'assets/icc/sRGB2014.icc',
            'outputDir': okDir.path,
          },
          'pdfa_ok',
        );
        expect(_metrics(okJob)['structural_validation'], isTrue);
        expect(_metrics(okJob)['structuralOnly'], isTrue);
        expect(_metrics(okJob)['certified'], isFalse);

        final badDir = Directory(p.join(fakeOutput.path, 'pdfa_fonts'))
          ..createSync(recursive: true);
        final badJob = await runWithEngine(
          _NonEmbeddedFontsFakePdfEngine(),
          'pdf.toPdfA',
          <String, Object?>{
            'source': source.path,
            'conformance': '2b',
            'iccPath': 'assets/icc/sRGB2014.icc',
            'outputDir': badDir.path,
          },
          'pdfa_fonts',
          expectDone: false,
        );
        expect(badJob.status, JobStatus.failed);
        expect(badJob.error, contains('Times-Roman'));
      },
    );
  });
}
