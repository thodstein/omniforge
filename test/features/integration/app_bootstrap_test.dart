import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/features/integration/app_bootstrap.dart';
import 'package:omniforge/features/shell/shell_tab_provider.dart';
import 'package:omniforge/platform/android_content_provider.dart';
import 'package:omniforge/platform/android_external_intents.dart';
import 'package:omniforge/platform/android_foreground_service.dart';
import 'package:omniforge/platform/windows_shell.dart';
import 'package:path/path.dart' as p;

class _RecordedJob {
  const _RecordedJob({
    required this.id,
    required this.kind,
    required this.input,
    required this.pipelineId,
  });

  final String id;
  final String kind;
  final Map<String, Object?> input;
  final String? pipelineId;
}

/// Очередь-заглушка: записывает задания без фонового выполнения.
class _RecordingQueue extends JobQueueService {
  _RecordingQueue({required super.database, required super.tempFileManager})
    : super(maxConcurrent: 1);

  final List<_RecordedJob> jobs = <_RecordedJob>[];

  @override
  Future<String> enqueue(JobRequest request) async {
    final id = 'job-${jobs.length + 1}';
    jobs.add(
      _RecordedJob(
        id: id,
        kind: request.kind,
        input: Map<String, Object?>.unmodifiable(request.input),
        pipelineId: request.pipelineId,
      ),
    );
    return id;
  }
}

/// Очередь с управляемым состоянием занятости для проверки FGS-синхронизации.
class _ForegroundQueue extends _RecordingQueue {
  _ForegroundQueue({required super.database, required super.tempFileManager});

  bool _busy = false;
  int _running = 0;
  int _pending = 0;

  @override
  bool get isBusy => _busy;

  @override
  int get runningCount => _running;

  @override
  int get pendingCount => _pending;

  void setState({required bool busy, int running = 0, int pending = 0}) {
    _busy = busy;
    _running = running;
    _pending = pending;
    notifyListeners();
  }
}

class _ForegroundHarness {
  const _ForegroundHarness({
    required this.sandbox,
    required this.db,
    required this.queue,
    required this.foreground,
    required this.channel,
    required this.calls,
  });

  final Directory sandbox;
  final AppDatabase db;
  final _ForegroundQueue queue;
  final AndroidForegroundService foreground;
  final MethodChannel channel;
  final List<MethodCall> calls;

  Future<void> dispose(WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await foreground.dispose();
      queue.dispose();
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

Future<void> _settleBootstrap(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  });
  await tester.pump();
}

Future<_ForegroundHarness> _pumpForegroundHarness(
  WidgetTester tester, {
  required Future<Object?> Function(MethodCall call) responder,
}) async {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final sandbox = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('omniforge_fg_ui_'),
  ))!;
  final db = AppDatabase.memory();
  final tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
  final queue = _ForegroundQueue(database: db, tempFileManager: tempManager);
  final paths = AppPaths.create(
    dataDir: Directory(p.join(sandbox.path, 'data')),
    systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
  );
  final shell = WindowsShell(isWindowsOverride: false);
  final foreground = AndroidForegroundService(isAndroidOverride: true);
  final intents = AndroidExternalIntents(isAndroidOverride: false);
  final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
  final channel = MethodChannel(AndroidForegroundService.channelName);
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        return responder(call);
      });
  await tester.runAsync(() => paths.ensureDirectories());

  final navigatorKey = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        databaseProvider.overrideWith((ref) async => db),
        jobQueueProvider.overrideWith((ref) async => queue),
        windowsShellProvider.overrideWithValue(shell),
        androidForegroundServiceProvider.overrideWithValue(foreground),
        androidExternalIntentsProvider.overrideWithValue(intents),
        androidContentProviderBridgeProvider.overrideWithValue(bridge),
      ],
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: IntegrationBootstrap(
          navigatorKey: navigatorKey,
          child: const Scaffold(body: Text('Готово')),
        ),
      ),
    ),
  );
  await _settleBootstrap(tester);
  return _ForegroundHarness(
    sandbox: sandbox,
    db: db,
    queue: queue,
    foreground: foreground,
    channel: channel,
    calls: calls,
  );
}

const ExternalIntent _convertIntent = ExternalIntent(
  type: ExternalIntentType.convert,
  paths: <String>['/docs/report.docx'],
  targetFormat: '.PDF',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseStartupArgs', () {
    test('разбирает --pipeline, --out-dir и позиционные файлы', () {
      final parsed = parseStartupArgs(<String>[
        '--pipeline',
        'night',
        'a.pdf',
        'b.pdf',
        '--out-dir',
        '/tmp/out',
      ]);
      expect(parsed.pipeline, 'night');
      expect(parsed.outputDir, '/tmp/out');
      expect(parsed.inputs, <String>['a.pdf', 'b.pdf']);
      expect(parsed.hasPipeline, isTrue);
      expect(parsed.isEmpty, isFalse);
    });

    test('поддерживает формы =, «--» и игнорирует неизвестные флаги', () {
      final parsed = parseStartupArgs(<String>[
        '--pipeline=night',
        '--unknown',
        '--out-dir=/tmp/out dir',
        '--',
        '--weird.pdf',
        'file.pdf',
      ]);
      expect(parsed.pipeline, 'night');
      expect(parsed.outputDir, '/tmp/out dir');
      expect(parsed.inputs, <String>['--weird.pdf', 'file.pdf']);
    });

    test('пустой список и только файлы без пайплайна', () {
      final empty = parseStartupArgs(const <String>[]);
      expect(empty.isEmpty, isTrue);
      expect(empty.hasPipeline, isFalse);
      final filesOnly = parseStartupArgs(<String>['one.pdf', 'two.pdf']);
      expect(filesOnly.hasPipeline, isFalse);
      expect(filesOnly.inputs, <String>['one.pdf', 'two.pdf']);
    });

    test('флаг без значения — FormatException', () {
      expect(
        () => parseStartupArgs(<String>['--pipeline']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseStartupArgs(<String>['--out-dir=']),
        throwsA(isA<FormatException>()),
      );
    });

    test('разбирает --action ocr|compress|topdf (включая формы =)', () {
      final ocr = parseStartupArgs(<String>[
        '--action',
        'OCR',
        'scan.pdf',
        'photo.png',
      ]);
      expect(ocr.action, 'ocr');
      expect(ocr.hasAction, isTrue);
      expect(ocr.hasPipeline, isFalse);
      expect(ocr.isEmpty, isFalse);
      expect(ocr.inputs, <String>['scan.pdf', 'photo.png']);

      final toPdf = parseStartupArgs(<String>[
        '--action=topdf',
        '--out-dir=out',
        'doc.docx',
      ]);
      expect(toPdf.action, 'topdf');
      expect(toPdf.outputDir, 'out');
      expect(toPdf.inputs, <String>['doc.docx']);

      final compress = parseStartupArgs(<String>[
        '--action',
        'compress',
        'a.pdf',
      ]);
      expect(compress.action, 'compress');
      expect(compress.hasAction, isTrue);
    });

    test('--action без значения и неизвестное действие — FormatException', () {
      expect(
        () => parseStartupArgs(<String>['--action']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseStartupArgs(<String>['--action=']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseStartupArgs(<String>['--action', 'rm']),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('dispatchExternalIntent / dispatchStartupPipeline', () {
    late Directory sandbox;
    late AppDatabase db;
    late TempFileManager tempManager;
    late _RecordingQueue queue;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_boot_test_');
      db = AppDatabase.memory();
      tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
      queue = _RecordingQueue(database: db, tempFileManager: tempManager);
      await db.savePipeline(
        id: 'p1',
        name: 'Ночной пайплайн',
        description: 'Описание',
        graphJson: '{"nodes":[],"edges":[]}',
      );
    });

    tearDown(() async {
      queue.dispose();
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    test('pipeline: по id, каталог по умолчанию pipeline_<id>', () async {
      final defaultDir = Directory(p.join(sandbox.path, 'intent_out'));
      final ids = await dispatchExternalIntent(
        intent: const ExternalIntent(
          type: ExternalIntentType.pipeline,
          pipelineId: 'p1',
          paths: <String>['/docs/a.pdf', ' /docs/b.pdf '],
        ),
        database: db,
        queue: queue,
        defaultOutputDir: defaultDir,
      );
      expect(ids, <String>['job-1']);
      expect(queue.jobs, hasLength(1));
      final job = queue.jobs.single;
      expect(job.kind, 'pipeline.run');
      expect(job.pipelineId, 'p1');
      expect(job.input['pipelineId'], 'p1');
      expect(job.input['inputs'], <String>['/docs/a.pdf', '/docs/b.pdf']);
      final out = job.input['outputDir']! as String;
      expect(out, p.join(defaultDir.path, 'pipeline_p1'));
      expect(Directory(out).existsSync(), isTrue);
    });

    test('pipeline: поиск по точному имени и явный output_dir', () async {
      final outDir = Directory(p.join(sandbox.path, 'explicit'));
      final ids = await dispatchExternalIntent(
        intent: ExternalIntent(
          type: ExternalIntentType.pipeline,
          pipelineName: 'Ночной пайплайн',
          paths: const <String>['/docs/a.pdf'],
          outputDir: outDir.path,
        ),
        database: db,
        queue: queue,
        defaultOutputDir: Directory(p.join(sandbox.path, 'ignored')),
      );
      expect(ids, hasLength(1));
      final job = queue.jobs.single;
      expect(job.input['pipelineId'], 'p1');
      expect(job.input['outputDir'], outDir.path);
      expect(outDir.existsSync(), isTrue);
    });

    test('pipeline: ошибки — не найден, нет файлов, нет ключа', () async {
      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.pipeline,
            pipelineId: 'missing',
            paths: <String>['/docs/a.pdf'],
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.pipeline,
            pipelineId: 'p1',
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.pipeline,
            paths: <String>['/docs/a.pdf'],
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(queue.jobs, isEmpty);
    });

    test('convert: нормализация формата, output_dir и ошибки', () async {
      final outDir = Directory(p.join(sandbox.path, 'conv_out'));
      final ids = await dispatchExternalIntent(
        intent: ExternalIntent(
          type: ExternalIntentType.convert,
          paths: const <String>['/docs/report.docx'],
          targetFormat: '.PDF',
          outputDir: outDir.path,
        ),
        database: db,
        queue: queue,
        defaultOutputDir: sandbox,
      );
      expect(ids, <String>['job-1']);
      final job = queue.jobs.single;
      expect(job.kind, 'convert.file');
      expect(job.input['source'], '/docs/report.docx');
      expect(job.input['targetFormat'], 'pdf');
      expect(job.input['outputDir'], outDir.path);
      expect(outDir.existsSync(), isTrue);

      await dispatchExternalIntent(
        intent: _convertIntent,
        database: db,
        queue: queue,
        defaultOutputDir: sandbox,
      );
      expect(queue.jobs.last.input.containsKey('outputDir'), isFalse);

      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.convert,
            paths: <String>['/docs/report.docx'],
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.convert,
            paths: <String>[],
            targetFormat: 'pdf',
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'convert: все пути пакетом и PDF/A только для PDF-источников',
      () async {
        final outDir = Directory(p.join(sandbox.path, 'conv_many_out'));
        final ids = await dispatchExternalIntent(
          intent: ExternalIntent(
            type: ExternalIntentType.convert,
            paths: const <String>['/docs/a.docx', '/docs/b.txt'],
            targetFormat: 'pdf',
            outputDir: outDir.path,
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        );
        expect(ids, <String>['job-1', 'job-2']);
        expect(queue.jobs, hasLength(2));
        expect(queue.jobs[0].kind, 'convert.file');
        expect(queue.jobs[0].input['source'], '/docs/a.docx');
        expect(queue.jobs[0].input['targetFormat'], 'pdf');
        expect(queue.jobs[0].input['outputDir'], outDir.path);
        expect(queue.jobs[1].kind, 'convert.file');
        expect(queue.jobs[1].input['source'], '/docs/b.txt');
        expect(queue.jobs[1].input['targetFormat'], 'pdf');
        expect(queue.jobs[1].input['outputDir'], outDir.path);

        queue.jobs.clear();
        final pdfaIds = await dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.convert,
            paths: <String>['/docs/a.pdf', '/docs/b.PDF'],
            targetFormat: 'pdf/a-2b',
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        );
        expect(pdfaIds, <String>['job-1', 'job-2']);
        expect(queue.jobs, hasLength(2));
        for (var i = 0; i < 2; i++) {
          final job = queue.jobs[i];
          expect(job.kind, 'pdf.toPdfA');
          expect(job.input['source'], i == 0 ? '/docs/a.pdf' : '/docs/b.PDF');
          expect(job.input['conformance'], '2b');
          expect(job.input.containsKey('targetFormat'), isFalse);
          expect(job.input.containsKey('outputDir'), isFalse);
        }

        queue.jobs.clear();
        final defaultPdfaIds = await dispatchExternalIntent(
          intent: ExternalIntent(
            type: ExternalIntentType.convert,
            paths: const <String>['/docs/only.pdf'],
            targetFormat: '.pdfa-3b',
            outputDir: outDir.path,
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        );
        expect(defaultPdfaIds, <String>['job-1']);
        final defaultJob = queue.jobs.single;
        expect(defaultJob.kind, 'pdf.toPdfA');
        expect(defaultJob.input['source'], '/docs/only.pdf');
        expect(defaultJob.input['conformance'], '3b');
        expect(defaultJob.input['outputDir'], outDir.path);

        queue.jobs.clear();
        await expectLater(
          dispatchExternalIntent(
            intent: const ExternalIntent(
              type: ExternalIntentType.convert,
              paths: <String>['/docs/a.pdf', '/docs/notes.txt'],
              targetFormat: 'pdfa',
            ),
            database: db,
            queue: queue,
            defaultOutputDir: sandbox,
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('только для PDF'),
            ),
          ),
        );
        expect(queue.jobs, isEmpty);

        await expectLater(
          dispatchExternalIntent(
            intent: const ExternalIntent(
              type: ExternalIntentType.convert,
              paths: <String>['/docs/a.pdf'],
              targetFormat: 'pdfa-4b',
            ),
            database: db,
            queue: queue,
            defaultOutputDir: sandbox,
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('PDF/A'),
            ),
          ),
        );
        expect(queue.jobs, isEmpty);
      },
    );

    test('ocr: языки, виды заданий и пакетная постановка', () async {
      Future<String> single({
        List<String> languages = const <String>[],
        String? outputFormat,
      }) async {
        queue.jobs.clear();
        await dispatchExternalIntent(
          intent: ExternalIntent(
            type: ExternalIntentType.ocr,
            paths: const <String>['/docs/scan.png'],
            languages: languages,
            outputFormat: outputFormat,
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        );
        final job = queue.jobs.single;
        expect(job.input['source'], '/docs/scan.png');
        expect(job.input['extractRequisites'], isTrue);
        expect(job.input['index'], isTrue);
        expect(job.input.containsKey('outputDir'), isFalse);
        return '${job.kind}|${job.input['language']}';
      }

      expect(await single(), 'ocr.recognize|cyrillic');
      expect(
        await single(languages: const <String>['en']),
        'ocr.recognize|english',
      );
      expect(
        await single(languages: const <String>['ru', 'en']),
        'ocr.recognize|mixed',
      );
      expect(
        await single(languages: const <String>['mixed']),
        'ocr.recognize|mixed',
      );
      expect(
        await single(outputFormat: 'searchable_pdf', languages: const ['en']),
        'ocr.searchablePdf|english',
      );
      expect(await single(outputFormat: 'tables'), 'ocr.tables|cyrillic');

      queue.jobs.clear();
      final outDir = Directory(p.join(sandbox.path, 'ocr_out'));
      final ids = await dispatchExternalIntent(
        intent: ExternalIntent(
          type: ExternalIntentType.ocr,
          paths: const <String>['/docs/a.png', '/docs/b.pdf'],
          languages: const <String>['ru', 'en'],
          outputDir: outDir.path,
        ),
        database: db,
        queue: queue,
        defaultOutputDir: sandbox,
      );
      expect(ids, <String>['job-1', 'job-2']);
      expect(queue.jobs, hasLength(2));
      expect(queue.jobs[0].input['source'], '/docs/a.png');
      expect(queue.jobs[1].input['source'], '/docs/b.pdf');
      expect(queue.jobs[0].input['outputDir'], outDir.path);
      expect(queue.jobs[1].input['outputDir'], outDir.path);

      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(type: ExternalIntentType.ocr),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('журнал аудита: INTENT accepted/error, только basenames', () async {
      await dispatchExternalIntent(
        intent: const ExternalIntent(
          type: ExternalIntentType.pipeline,
          pipelineId: 'p1',
          paths: <String>['/docs/секретная/договор.pdf', '/docs/a.pdf'],
        ),
        database: db,
        queue: queue,
        defaultOutputDir: sandbox,
      );
      var audit = await db.recentAudit();
      expect(audit, hasLength(1));
      expect(audit.single.interfaceName, 'INTENT');
      expect(audit.single.operation, 'intent.pipeline');
      expect(audit.single.status, 'accepted');
      expect(audit.single.paths, 'договор.pdf, a.pdf');
      expect(audit.single.paths, isNot(contains('/docs/')));

      await expectLater(
        dispatchExternalIntent(
          intent: const ExternalIntent(
            type: ExternalIntentType.convert,
            paths: <String>['/private/folder/secret-file.txt'],
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        ),
        throwsA(isA<FormatException>()),
      );
      audit = await db.recentAudit();
      expect(audit, hasLength(2));
      final errorEntry = audit.firstWhere(
        (entry) => entry.operation == 'intent.convert',
      );
      expect(errorEntry.interfaceName, 'INTENT');
      expect(errorEntry.status, 'error');
      expect(errorEntry.paths, 'secret-file.txt');
      expect(errorEntry.paths, isNot(contains('/private')));
    });

    test('OCR: языки с регионами/алиасами и форматы md/text', () async {
      Future<_RecordedJob> jobFor({
        required List<String> languages,
        String? outputFormat,
      }) async {
        queue.jobs.clear();
        await dispatchExternalIntent(
          intent: ExternalIntent(
            type: ExternalIntentType.ocr,
            paths: const <String>['/docs/scan.png'],
            languages: languages,
            outputFormat: outputFormat,
          ),
          database: db,
          queue: queue,
          defaultOutputDir: sandbox,
        );
        return queue.jobs.single;
      }

      final enUs = await jobFor(
        languages: const <String>['en-US', 'ru'],
        outputFormat: 'text',
      );
      expect(enUs.kind, 'ocr.recognize');
      expect(enUs.input['language'], 'mixed');
      final onlyEn = await jobFor(
        languages: const <String>['en-US'],
        outputFormat: 'md',
      );
      expect(onlyEn.kind, 'ocr.recognize');
      expect(onlyEn.input['language'], 'english');
      final tables = await jobFor(
        languages: const <String>['ru-RU'],
        outputFormat: 'tables',
      );
      expect(tables.kind, 'ocr.tables');
      expect(tables.input['language'], 'cyrillic');
    });

    test('dispatchStartupPipeline: явный и стандартный каталог', () async {
      final args = parseStartupArgs(<String>[
        '--pipeline',
        'Ночной пайплайн',
        'in.pdf',
        'in2.pdf',
        '--out-dir',
        p.join(sandbox.path, 'startup_out'),
      ]);
      final jobId = await dispatchStartupPipeline(
        args: args,
        database: db,
        queue: queue,
        defaultOutputDir: Directory(p.join(sandbox.path, 'default_out')),
      );
      expect(jobId, 'job-1');
      final job = queue.jobs.single;
      expect(job.kind, 'pipeline.run');
      expect(job.input['pipelineId'], 'p1');
      expect(job.input['inputs'], <String>['in.pdf', 'in2.pdf']);
      expect(
        job.input['outputDir'],
        p.normalize(p.absolute(p.join(sandbox.path, 'startup_out'))),
      );

      final defaultOut = Directory(p.join(sandbox.path, 'default_out'));
      await dispatchStartupPipeline(
        args: parseStartupArgs(<String>['--pipeline=p1', 'in.pdf']),
        database: db,
        queue: queue,
        defaultOutputDir: defaultOut,
      );
      expect(queue.jobs.last.input['outputDir'], defaultOut.path);
      expect(defaultOut.existsSync(), isTrue);

      await expectLater(
        dispatchStartupPipeline(
          args: parseStartupArgs(<String>['--pipeline', 'p1']),
          database: db,
          queue: queue,
          defaultOutputDir: defaultOut,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        dispatchStartupPipeline(
          args: parseStartupArgs(<String>['--pipeline', 'nope', 'in.pdf']),
          database: db,
          queue: queue,
          defaultOutputDir: defaultOut,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'dispatchStartupAction: ocr ставит ocr.recognize для всех файлов',
      () async {
        final outDir = Directory(p.join(sandbox.path, 'action_out'));
        final ids = await dispatchStartupAction(
          args: parseStartupArgs(<String>[
            '--action',
            'ocr',
            '--out-dir',
            outDir.path,
            '/docs/a.pdf',
            ' /docs/b.png ',
          ]),
          queue: queue,
        );
        expect(ids, <String>['job-1', 'job-2']);
        expect(queue.jobs, hasLength(2));
        for (final job in queue.jobs) {
          expect(job.kind, 'ocr.recognize');
          expect(job.input['language'], 'mixed');
          expect(job.input['extractRequisites'], isTrue);
          expect(job.input['index'], isTrue);
          expect(job.input['outputDir'], p.normalize(p.absolute(outDir.path)));
        }
        expect(queue.jobs[0].input['source'], '/docs/a.pdf');
        expect(queue.jobs[1].input['source'], '/docs/b.png');
        expect(outDir.existsSync(), isTrue);
      },
    );

    test('dispatchStartupAction: compress — только PDF, без outputDir по умолчанию', () async {
      final ids = await dispatchStartupAction(
        args: parseStartupArgs(<String>['--action', 'compress', '/docs/a.PDF']),
        queue: queue,
      );
      expect(ids, <String>['job-1']);
      final job = queue.jobs.single;
      expect(job.kind, 'pdf.compress');
      expect(job.input['source'], '/docs/a.PDF');
      expect(job.input.containsKey('outputDir'), isFalse);

      queue.jobs.clear();
      await expectLater(
        dispatchStartupAction(
          args: parseStartupArgs(<String>[
            '--action',
            'compress',
            '/docs/a.pdf',
            '/docs/note.txt',
          ]),
          queue: queue,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(queue.jobs, isEmpty);
    });

    test(
      'dispatchStartupAction: topdf ставит convert.file и отклоняет PDF/пусто',
      () async {
        final ids = await dispatchStartupAction(
          args: parseStartupArgs(<String>[
            '--action',
            'topdf',
            '/docs/report.docx',
            '/docs/sheet.xlsx',
          ]),
          queue: queue,
        );
        expect(ids, <String>['job-1', 'job-2']);
        expect(queue.jobs, hasLength(2));
        for (final job in queue.jobs) {
          expect(job.kind, 'convert.file');
          expect(job.input['targetFormat'], 'pdf');
        }
        expect(queue.jobs[0].input['source'], '/docs/report.docx');
        expect(queue.jobs[1].input['source'], '/docs/sheet.xlsx');

        queue.jobs.clear();
        await expectLater(
          dispatchStartupAction(
            args: parseStartupArgs(<String>[
              '--action',
              'topdf',
              '/docs/a.pdf',
            ]),
            queue: queue,
          ),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          dispatchStartupAction(
            args: parseStartupArgs(<String>['--action', 'topdf']),
            queue: queue,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(queue.jobs, isEmpty);
      },
    );
  });

  group('handleExternalIntentRequest (ActivityResult)', () {
    const externalChannel = MethodChannel(AndroidExternalIntents.channelName);
    late Directory sandbox;
    late AppDatabase db;
    late TempFileManager tempManager;
    late JobQueueService queue;
    late AndroidExternalIntents intents;
    late List<MethodCall> calls;
    late Directory outDir;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp(
        'omniforge_external_result_',
      );
      db = AppDatabase.memory();
      tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
      queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      intents = AndroidExternalIntents(isAndroidOverride: true);
      calls = <MethodCall>[];
      outDir = Directory(p.join(sandbox.path, 'out'))..createSync();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(externalChannel, (MethodCall call) async {
            calls.add(call);
            if (call.method == 'completeExternalAction') return true;
            return null;
          });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(externalChannel, null);
      await intents.dispose();
      queue.dispose();
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    ExternalIntent ocrIntent({
      String? requestId,
      bool returnText = false,
      String outputFormat = 'text',
    }) {
      return ExternalIntent(
        type: ExternalIntentType.ocr,
        paths: <String>[p.join(sandbox.path, 'scan.png')],
        outputFormat: outputFormat,
        outputDir: outDir.path,
        requestId: requestId,
        returnText: returnText,
      );
    }

    void registerOcr({
      required String text,
      required String metaJson,
      bool fail = false,
    }) {
      queue.registerHandler('ocr.recognize', (JobRunContext context) async {
        if (fail) {
          throw const EngineException('Тестовый сбой OCR');
        }
        final directory = context.stringOption('outputDir')!;
        final txt = File(p.join(directory, 'scan_extract.txt'));
        await txt.writeAsString(text, encoding: utf8, flush: true);
        final md = File(p.join(directory, 'scan_extract.md'));
        await md.writeAsString('# scan\n\n$text\n', flush: true);
        final sidecar = File(p.join(directory, 'scan.png.omniforge.json'));
        await sidecar.writeAsString(metaJson, encoding: utf8, flush: true);
        return JobOutcome(outputs: <String>[txt.path, md.path, sidecar.path]);
      });
    }

    test(
      'OCR с request_id: ждёт задание и возвращает текст/метаданные/путь',
      () async {
        registerOcr(
          text: 'Полный распознанный текст',
          metaJson: '{"schema_version":"1.0","source":{"original_filename":"scan.png"}}',
        );
        await handleExternalIntentRequest(
          intent: ocrIntent(requestId: 'req-1', returnText: true),
          database: db,
          queue: queue,
          externalIntents: intents,
          defaultOutputDir: Directory(p.join(sandbox.path, 'default')),
        );
        final completeCalls = calls
            .where((call) => call.method == 'completeExternalAction')
            .toList(growable: false);
        expect(completeCalls, hasLength(1));
        final args = (completeCalls.single.arguments as Map)
            .cast<String, Object?>();
        expect(args['requestId'], 'req-1');
        expect(args['ok'], isTrue);
        expect(args['text'], 'Полный распознанный текст');
        expect(
          args['metaJson'],
          '{"schema_version":"1.0","source":{"original_filename":"scan.png"}}',
        );
        // Основной результат — .txt (формат text), не sidecar и не .md.
        expect(args['outputPath'], endsWith('scan_extract.txt'));
        expect(File(args['outputPath']! as String).existsSync(), isTrue);
        expect(args.containsKey('error'), isFalse);
      },
    );

    test('ошибка задания при request_id → ok=false и текст ошибки', () async {
      registerOcr(text: '', metaJson: '{}', fail: true);
      await handleExternalIntentRequest(
        intent: ocrIntent(requestId: 'req-err', returnText: true),
        database: db,
        queue: queue,
        externalIntents: intents,
        defaultOutputDir: Directory(p.join(sandbox.path, 'default')),
      );
      final completeCalls = calls
          .where((call) => call.method == 'completeExternalAction')
          .toList(growable: false);
      expect(completeCalls, hasLength(1));
      final args = (completeCalls.single.arguments as Map)
          .cast<String, Object?>();
      expect(args['requestId'], 'req-err');
      expect(args['ok'], isFalse);
      expect(args['error'], contains('Тестовый сбой OCR'));
      expect(args.containsKey('text'), isFalse);
      expect(args.containsKey('outputPath'), isFalse);
      expect(args.containsKey('metaJson'), isFalse);
    });

    test('ошибка разбора intent при request_id → ok=false', () async {
      final broken = const ExternalIntent(
        type: ExternalIntentType.ocr,
        paths: <String>[],
        outputFormat: 'text',
        requestId: 'req-bad',
      );
      await handleExternalIntentRequest(
        intent: broken,
        database: db,
        queue: queue,
        externalIntents: intents,
        defaultOutputDir: Directory(p.join(sandbox.path, 'default')),
      );
      final completeCalls = calls
          .where((call) => call.method == 'completeExternalAction')
          .toList(growable: false);
      expect(completeCalls, hasLength(1));
      final args = (completeCalls.single.arguments as Map)
          .cast<String, Object?>();
      expect(args['requestId'], 'req-bad');
      expect(args['ok'], isFalse);
      expect(args['error'], contains('Не переданы файлы для OCR'));
    });

    test(
      'без request_id задания ставятся, completeExternalAction не вызывается',
      () async {
        registerOcr(text: 'Текст', metaJson: '{}');
        final done = queue.terminalJobs.first;
        await handleExternalIntentRequest(
          intent: ocrIntent(),
          database: db,
          queue: queue,
          externalIntents: intents,
          defaultOutputDir: Directory(p.join(sandbox.path, 'default')),
        );
        final job = await done;
        expect(job.kind, 'ocr.recognize');
        expect(job.status, JobStatus.done);
        expect(
          calls.where((call) => call.method == 'completeExternalAction'),
          isEmpty,
        );
      },
    );
  });

  group('ContentProvider: buildProviderRows / handleContentProviderQuery', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.memory();
      await db.savePipeline(
        id: 'pipe-1',
        name: 'Ночной',
        description: 'Описание',
        graphJson: '{"nodes":[],"edges":[]}',
        isFavorite: true,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('health и неизвестный путь', () async {
      final health = jsonDecode(
        await handleContentProviderQuery(
          const <String, Object?>{'path': 'health'},
          database: db,
          version: '1.2.3',
        ),
      ) as Map<String, Object?>;
      expect(health, <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'status': 'ok', 'version': '1.2.3'},
        ],
      });
      final unknown = await buildProviderRows(
        args: const <String, Object?>{'path': 'unknown'},
        database: db,
        version: '1.2.3',
      );
      expect(unknown['rows'], isEmpty);
    });

    test('jobs и job по идентификатору', () async {
      await db.enqueueJob(
        id: 'job-1',
        kind: 'ocr.recognize',
        inputJson: '["/docs/a.pdf"]',
      );
      await db.markJobRunning('job-1');
      await db.updateJobProgress('job-1', progress: 0.5, stage: 'ocr');
      final outputs = jsonEncode(<String, Object?>{
        'outputs': <String>['/docs/a.txt'],
      });
      await db.completeJob('job-1', outputJson: outputs);

      final jobs = await buildProviderRows(
        args: const <String, Object?>{'path': 'jobs'},
        database: db,
        version: '1.2.3',
      );
      final rows = jobs['rows']! as List<Map<String, Object?>>;
      expect(rows, hasLength(1));
      expect(rows.single['_id'], 'job-1');
      expect(rows.single['kind'], 'ocr.recognize');
      expect(rows.single['status'], 'done');
      expect(rows.single['progress'], 1.0);
      expect(rows.single['stage'], isNull);
      expect(rows.single['error'], isNull);
      expect(rows.single['created_at'], isA<int>());
      expect(rows.single['finished_at'], isA<int>());
      expect(rows.single['outputs_json'], outputs);

      final single = await buildProviderRows(
        args: const <String, Object?>{'path': 'job', 'id': 'job-1'},
        database: db,
        version: '1.2.3',
      );
      expect((single['rows']! as List), hasLength(1));
      final missing = await buildProviderRows(
        args: const <String, Object?>{'path': 'job', 'id': 'nope'},
        database: db,
        version: '1.2.3',
      );
      expect(missing['rows'], isEmpty);
      final emptyId = await buildProviderRows(
        args: const <String, Object?>{'path': 'job'},
        database: db,
        version: '1.2.3',
      );
      expect(emptyId['rows'], isEmpty);
    });

    test('presets и search', () async {
      final presets = await buildProviderRows(
        args: const <String, Object?>{'path': 'presets'},
        database: db,
        version: '1.2.3',
      );
      final rows = presets['rows']! as List<Map<String, Object?>>;
      expect(rows, hasLength(1));
      expect(rows.single, <String, Object?>{
        '_id': 'pipe-1',
        'name': 'Ночной',
        'description': 'Описание',
        'is_favorite': true,
        'graph_json': '{"nodes":[],"edges":[]}',
      });

      await db.upsertOcrDocument(
        path: '/docs/dogovor.pdf',
        text: 'Договор поставки товара',
        title: 'Скан договора',
      );
      final search = await buildProviderRows(
        args: const <String, Object?>{'path': 'search', 'q': 'договор'},
        database: db,
        version: '1.2.3',
      );
      final hits = search['rows']! as List<Map<String, Object?>>;
      expect(hits, hasLength(1));
      expect(hits.single['_id'], isA<int>());
      expect(hits.single['path'], '/docs/dogovor.pdf');
      expect(hits.single['title'], 'Скан договора');
      expect(hits.single['snippet'], isA<String>());
      expect(hits.single['rank'], isA<double>());

      final emptyQuery = await buildProviderRows(
        args: const <String, Object?>{'path': 'search', 'q': '   '},
        database: db,
        version: '1.2.3',
      );
      expect(emptyQuery['rows'], isEmpty);
    });

    test('presets: секретные параметры графа маскируются', () async {
      final graph = jsonEncode(<String, Object?>{
        'nodes': <Object?>[
          <String, Object?>{
            'id': 'n1',
            'type': 'pdf.encrypt',
            'params': <String, Object?>{
              'userPassword': 'user-secret-value',
              'ownerPassword': 'owner-secret-value',
              'password': 'plain-secret-value',
              'secret': 'token-secret-value',
              'secret_key': 'key-secret-value',
              'allowPrinting': true,
              'language': 'ru',
            },
          },
          <String, Object?>{
            'id': 'n2',
            'params': <String, Object?>{'input': '/docs/a.pdf'},
          },
        ],
        'edges': <Object?>[
          <String, Object?>{'from': 'n1', 'to': 'n2'},
        ],
      });
      await db.savePipeline(
        id: 'pipe-secret',
        name: 'Секретный',
        description: 'Проверка маскирования',
        graphJson: graph,
      );
      final presets = await buildProviderRows(
        args: const <String, Object?>{'path': 'presets'},
        database: db,
        version: '1.2.3',
      );
      final rows = presets['rows']! as List<Map<String, Object?>>;
      final row = rows.firstWhere((item) => item['_id'] == 'pipe-secret');
      final maskedJson = row['graph_json']! as String;
      for (final secret in <String>[
        'user-secret-value',
        'owner-secret-value',
        'plain-secret-value',
        'token-secret-value',
        'key-secret-value',
      ]) {
        expect(maskedJson, isNot(contains(secret)));
      }
      final decoded = jsonDecode(maskedJson) as Map<String, Object?>;
      final nodes = decoded['nodes']! as List<Object?>;
      final params =
          (nodes.first! as Map<String, Object?>)['params']!
              as Map<String, Object?>;
      expect(params['userPassword'], '');
      expect(params['ownerPassword'], '');
      expect(params['password'], '');
      expect(params['secret'], '');
      expect(params['secret_key'], '');
      expect(params['allowPrinting'], isTrue);
      expect(params['language'], 'ru');
      expect((nodes[1]! as Map<String, Object?>)['params'], <String, Object?>{
        'input': '/docs/a.pdf',
      });
      expect(decoded['edges'], <Object?>[
        <String, Object?>{'from': 'n1', 'to': 'n2'},
      ]);

      // Граф без секретов не переформатируется.
      final simple = await buildProviderRows(
        args: const <String, Object?>{'path': 'presets'},
        database: db,
        version: '1.2.3',
      );
      final simpleRows = simple['rows']! as List<Map<String, Object?>>;
      expect(
        simpleRows.firstWhere((item) => item['_id'] == 'pipe-1')['graph_json'],
        '{"nodes":[],"edges":[]}',
      );
    });

    test('presets: битый graph_json не раскрывает содержимое', () async {
      await db.savePipeline(
        id: 'pipe-broken',
        name: 'Битый',
        graphJson: '{"nodes":[{"params":{"password":"broken-secret"}}',
      );
      final presets = await buildProviderRows(
        args: const <String, Object?>{'path': 'presets'},
        database: db,
        version: '1.2.3',
      );
      final rows = presets['rows']! as List<Map<String, Object?>>;
      final row = rows.firstWhere((item) => item['_id'] == 'pipe-broken');
      expect(row['graph_json'], '{}');
      expect(row['graph_json'], isNot(contains('broken-secret')));
    });

    test('журнал аудита: PROVIDER accepted без query и содержимого', () async {
      await buildProviderRows(
        args: const <String, Object?>{'path': 'health'},
        database: db,
        version: '1.2.3',
      );
      await buildProviderRows(
        args: const <String, Object?>{
          'path': 'search',
          'q': 'секретный договор',
        },
        database: db,
        version: '1.2.3',
      );
      final audit = await db.recentAudit();
      expect(audit, hasLength(2));
      final operations = audit.map((entry) => entry.operation).toSet();
      expect(operations, <String>{'provider.health', 'provider.search'});
      for (final entry in audit) {
        expect(entry.interfaceName, 'PROVIDER');
        expect(entry.status, 'accepted');
        expect(entry.paths, isEmpty);
        expect(entry.client, isEmpty);
        expect(entry.operation, isNot(contains('секретный')));
      }
    });

    test('ContentProvider: ошибка БД не роняет запрос и логируется', () async {
      final closedDb = AppDatabase.memory();
      await closedDb.close();
      final result = await buildProviderRows(
        args: const <String, Object?>{'path': 'jobs'},
        database: closedDb,
        version: '1.2.3',
      );
      expect(result['rows'], isEmpty);
    });
  });

  testWidgets(
    'IntegrationBootstrap: запускает пайплайн из аргументов запуска',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sandbox = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('omniforge_boot_ui_'),
      ))!;
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = _RecordingQueue(database: db, tempFileManager: tempManager);
      final paths = AppPaths.create(
        dataDir: Directory(p.join(sandbox.path, 'data')),
        systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
      );
      final shell = WindowsShell(isWindowsOverride: false);
      final foreground = AndroidForegroundService(isAndroidOverride: false);
      final intents = AndroidExternalIntents(isAndroidOverride: false);
      final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
      await tester.runAsync(() async {
        await db.savePipeline(
          id: 'p1',
          name: 'Ночной',
          graphJson: '{"nodes":[],"edges":[]}',
        );
        await paths.ensureDirectories();
      });

      final navigatorKey = GlobalKey<NavigatorState>();
      final outDir = p.join(sandbox.path, 'out');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPathsProvider.overrideWithValue(paths),
            databaseProvider.overrideWith((ref) async => db),
            jobQueueProvider.overrideWith((ref) async => queue),
            windowsShellProvider.overrideWithValue(shell),
            androidForegroundServiceProvider.overrideWithValue(foreground),
            androidExternalIntentsProvider.overrideWithValue(intents),
            androidContentProviderBridgeProvider.overrideWithValue(bridge),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: IntegrationBootstrap(
              navigatorKey: navigatorKey,
              startupArgs: <String>[
                '--pipeline',
                'p1',
                p.join(sandbox.path, 'input.pdf'),
                '--out-dir',
                outDir,
              ],
              child: const Scaffold(body: Text('Готово')),
            ),
          ),
        ),
      );

      for (var i = 0; i < 200 && queue.jobs.isEmpty; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(find.text('Готово'), findsOneWidget);
      expect(queue.jobs, hasLength(1));
      final job = queue.jobs.single;
      expect(job.kind, 'pipeline.run');
      expect(job.input['pipelineId'], 'p1');
      expect(job.input['inputs'], <String>[p.join(sandbox.path, 'input.pdf')]);
      expect(job.input['outputDir'], p.normalize(p.absolute(outDir)));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() async {
        await foreground.dispose();
        await intents.dispose();
        await bridge.stop();
        await shell.dispose();
        queue.dispose();
        await db.close();
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
    },
  );

  testWidgets(
    'IntegrationBootstrap: FGS сериализует start/update/stop без гонок',
    (tester) async {
      final startGate = Completer<void>();
      final harness = await _pumpForegroundHarness(
        tester,
        responder: (MethodCall call) async {
          switch (call.method) {
            case 'start':
              await startGate.future;
              return true;
            case 'update':
            case 'stop':
              return true;
            case 'takeOpenScanner':
              return false;
            default:
              return true;
          }
        },
      );
      expect(harness.calls.where((c) => c.method == 'start'), isEmpty);

      harness.queue.setState(busy: true, running: 1, pending: 2);
      await _settleBootstrap(tester);
      expect(harness.calls.where((c) => c.method == 'start'), hasLength(1));
      expect(harness.calls.where((c) => c.method == 'update'), isEmpty);

      // Желаемое состояние меняется, пока start ещё не завершился.
      harness.queue.setState(busy: false);
      harness.queue.setState(busy: true, running: 2, pending: 1);
      await tester.pump();
      expect(harness.calls.where((c) => c.method == 'stop'), isEmpty);
      expect(harness.calls.where((c) => c.method == 'update'), isEmpty);

      startGate.complete();
      await _settleBootstrap(tester);
      expect(harness.calls.where((c) => c.method == 'start'), hasLength(1));
      final updates = harness.calls
          .where((c) => c.method == 'update')
          .toList(growable: false);
      expect(updates, hasLength(1));
      expect(updates.single.arguments, <String, Object?>{
        'title': 'OmniForge',
        'text': 'Выполняется задач: 2, в очереди: 1',
      });

      harness.queue.setState(busy: false);
      await _settleBootstrap(tester);
      expect(harness.calls.where((c) => c.method == 'stop'), hasLength(1));
      final updateIndex = harness.calls.indexWhere((c) => c.method == 'update');
      final stopIndex = harness.calls.indexWhere((c) => c.method == 'stop');
      expect(updateIndex, greaterThanOrEqualTo(0));
      expect(stopIndex, greaterThan(updateIndex));

      await tester.pumpWidget(const SizedBox.shrink());
      await _settleBootstrap(tester);
      await harness.dispose(tester);
    },
  );

  testWidgets(
    'IntegrationBootstrap: dispose во время start дожидается и останавливает FGS',
    (tester) async {
      final startGate = Completer<void>();
      final harness = await _pumpForegroundHarness(
        tester,
        responder: (MethodCall call) async {
          switch (call.method) {
            case 'start':
              await startGate.future;
              return true;
            case 'update':
            case 'stop':
              return true;
            case 'takeOpenScanner':
              return false;
            default:
              return true;
          }
        },
      );

      harness.queue.setState(busy: true, running: 1);
      await _settleBootstrap(tester);
      expect(harness.calls.where((c) => c.method == 'start'), hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(harness.calls.where((c) => c.method == 'stop'), isEmpty);

      startGate.complete();
      await _settleBootstrap(tester);
      await _settleBootstrap(tester);
      final lifecycle = harness.calls
          .map((c) => c.method)
          .where(
            (method) =>
                method == 'start' || method == 'update' || method == 'stop',
          )
          .toList(growable: false);
      expect(lifecycle, <String>['start', 'stop']);
      await harness.dispose(tester);
    },
  );

  testWidgets(
    'IntegrationBootstrap: onStartupArgs от второго запуска ставит пайплайн',
    (tester) async {
      final sandbox = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('omniforge_second_launch_'),
      ))!;
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = _RecordingQueue(database: db, tempFileManager: tempManager);
      final paths = AppPaths.create(
        dataDir: Directory(p.join(sandbox.path, 'data')),
        systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
      );
      final shell = WindowsShell(isWindowsOverride: true);
      final foreground = AndroidForegroundService(isAndroidOverride: false);
      final intents = AndroidExternalIntents(isAndroidOverride: false);
      final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
      await tester.runAsync(() async {
        await db.savePipeline(
          id: 'p1',
          name: 'Ночной',
          graphJson: '{"nodes":[],"edges":[]}',
        );
        await paths.ensureDirectories();
      });
      final navigatorKey = GlobalKey<NavigatorState>();
      final outDir = p.join(sandbox.path, 'out');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPathsProvider.overrideWithValue(paths),
            databaseProvider.overrideWith((ref) async => db),
            jobQueueProvider.overrideWith((ref) async => queue),
            windowsShellProvider.overrideWithValue(shell),
            androidForegroundServiceProvider.overrideWithValue(foreground),
            androidExternalIntentsProvider.overrideWithValue(intents),
            androidContentProviderBridgeProvider.overrideWithValue(bridge),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: IntegrationBootstrap(
              navigatorKey: navigatorKey,
              child: const Scaffold(body: Text('Готово')),
            ),
          ),
        ),
      );
      await _settleBootstrap(tester);
      final call = MethodCall('onStartupArgs', <String>[
        '--pipeline',
        'p1',
        p.join(sandbox.path, 'input.pdf'),
        '--out-dir',
        outDir,
      ]);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            WindowsShell.channelName,
            const StandardMethodCodec().encodeMethodCall(call),
            (ByteData? _) {},
          );
      for (var i = 0; i < 200 && queue.jobs.isEmpty; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(queue.jobs, hasLength(1));
      final job = queue.jobs.single;
      expect(job.kind, 'pipeline.run');
      expect(job.input['pipelineId'], 'p1');
      expect(job.input['inputs'], <String>[p.join(sandbox.path, 'input.pdf')]);
      expect(job.input['outputDir'], p.normalize(p.absolute(outDir)));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() async {
        await foreground.dispose();
        await intents.dispose();
        await bridge.stop();
        await shell.dispose();
        queue.dispose();
        await db.close();
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
    },
  );

  group('AndroidQuickActions', () {
    const channel = MethodChannel(AndroidQuickActions.channelName);
    late List<MethodCall> calls;
    late Future<Object?> Function(MethodCall call)? responder;

    setUp(() {
      calls = <MethodCall>[];
      responder = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            final current = responder;
            return current == null ? null : current(call);
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> sendPlatformCall(String method, Object? arguments) async {
      final call = MethodCall(method, arguments);
      final data = const StandardMethodCodec().encodeMethodCall(call);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            AndroidQuickActions.channelName,
            data,
            (ByteData? _) {},
          );
    }

    test('normalizeTool принимает известные инструменты и отклоняет мусор', () {
      expect(AndroidQuickActions.normalizeTool(' OCR '), 'ocr');
      expect(AndroidQuickActions.normalizeTool('scanner'), 'scanner');
      expect(AndroidQuickActions.normalizeTool('image'), 'image');
      expect(AndroidQuickActions.normalizeTool('tools'), 'tools');
      expect(AndroidQuickActions.normalizeTool(null), isNull);
      expect(AndroidQuickActions.normalizeTool(''), isNull);
      expect(AndroidQuickActions.normalizeTool('shell'), isNull);
    });

    test('доставляет onOpenTool и takePendingTool, фильтрует мусор', () async {
      responder = (MethodCall call) async {
        expect(call.method, 'takePendingTool');
        return 'tools';
      };
      final quickActions = AndroidQuickActions(isAndroidOverride: true);
      addTearDown(quickActions.dispose);
      final events = <String>[];
      final subscription = quickActions.events.listen(events.add);
      addTearDown(subscription.cancel);

      await sendPlatformCall('onOpenTool', 'ocr');
      await sendPlatformCall('onOpenTool', 'bad');
      await sendPlatformCall('onOpenTool', 42);
      await sendPlatformCall('onOther', 'image');
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(events, containsAll(<String>['tools', 'ocr']));
      expect(events, hasLength(2));
      expect(calls.single.method, 'takePendingTool');
    });

    test('на не-Android пустой поток и dispose безопасен', () async {
      final quickActions = AndroidQuickActions(isAndroidOverride: false);
      expect(quickActions.isSupported, isFalse);
      expect(await quickActions.events.isEmpty, isTrue);
      await quickActions.dispose();
    });
  });

  testWidgets(
    'IntegrationBootstrap: --action ocr ставит задание ocr.recognize',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sandbox = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('omniforge_action_ui_'),
      ))!;
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = _RecordingQueue(database: db, tempFileManager: tempManager);
      final paths = AppPaths.create(
        dataDir: Directory(p.join(sandbox.path, 'data')),
        systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
      );
      final shell = WindowsShell(isWindowsOverride: false);
      final foreground = AndroidForegroundService(isAndroidOverride: false);
      final intents = AndroidExternalIntents(isAndroidOverride: false);
      final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
      await tester.runAsync(() => paths.ensureDirectories());

      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPathsProvider.overrideWithValue(paths),
            databaseProvider.overrideWith((ref) async => db),
            jobQueueProvider.overrideWith((ref) async => queue),
            windowsShellProvider.overrideWithValue(shell),
            androidForegroundServiceProvider.overrideWithValue(foreground),
            androidExternalIntentsProvider.overrideWithValue(intents),
            androidContentProviderBridgeProvider.overrideWithValue(bridge),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: IntegrationBootstrap(
              navigatorKey: navigatorKey,
              startupArgs: <String>['--action', 'ocr', '/docs/scan.pdf'],
              child: const Scaffold(body: Text('Готово')),
            ),
          ),
        ),
      );
      for (var i = 0; i < 200 && queue.jobs.isEmpty; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(find.text('Готово'), findsOneWidget);
      expect(queue.jobs, hasLength(1));
      expect(queue.jobs.single.kind, 'ocr.recognize');
      expect(queue.jobs.single.input['source'], '/docs/scan.pdf');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() async {
        await foreground.dispose();
        await intents.dispose();
        await bridge.stop();
        await shell.dispose();
        queue.dispose();
        await db.close();
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
    },
  );

  testWidgets(
    'IntegrationBootstrap: быстрое действие tools выбирает вкладку инструментов',
    (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sandbox = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('omniforge_quick_ui_'),
      ))!;
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final queue = _RecordingQueue(database: db, tempFileManager: tempManager);
      final paths = AppPaths.create(
        dataDir: Directory(p.join(sandbox.path, 'data')),
        systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
      );
      final shell = WindowsShell(isWindowsOverride: false);
      final foreground = AndroidForegroundService(isAndroidOverride: false);
      final intents = AndroidExternalIntents(isAndroidOverride: false);
      final bridge = AndroidContentProviderBridge(isAndroidOverride: false);
      const quickChannel = MethodChannel(AndroidQuickActions.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(quickChannel, (MethodCall call) async {
            if (call.method == 'takePendingTool') return 'tools';
            return null;
          });
      final quickActions = AndroidQuickActions(isAndroidOverride: true);
      await tester.runAsync(() => paths.ensureDirectories());

      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appPathsProvider.overrideWithValue(paths),
            databaseProvider.overrideWith((ref) async => db),
            jobQueueProvider.overrideWith((ref) async => queue),
            windowsShellProvider.overrideWithValue(shell),
            androidForegroundServiceProvider.overrideWithValue(foreground),
            androidExternalIntentsProvider.overrideWithValue(intents),
            androidContentProviderBridgeProvider.overrideWithValue(bridge),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            home: IntegrationBootstrap(
              navigatorKey: navigatorKey,
              quickActions: quickActions,
              child: Consumer(
                builder: (BuildContext context, WidgetRef ref, Widget? child) =>
                    Scaffold(
                      body: Text('tab=${ref.watch(selectedTabProvider)}'),
                    ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 200 && find.text('tab=1').evaluate().isEmpty; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        });
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(find.text('tab=1'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(quickChannel, null);
      await tester.runAsync(() async {
        await foreground.dispose();
        await intents.dispose();
        await bridge.stop();
        await shell.dispose();
        queue.dispose();
        await db.close();
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
    },
  );
}
