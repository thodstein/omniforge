import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/features/jobs/job_result_sheet.dart';
import 'package:omniforge/features/jobs/jobs_screen.dart';
import 'package:path/path.dart' as p;

const AppLocalizations _ru = AppLocalizations(AppLocalizations.russian);

final List<int> _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _Harness {
  _Harness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.queue,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final JobQueueService queue;
  bool _disposed = false;

  static Future<_Harness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_jobs_ui_');
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(
      database: db,
      tempFileManager: tempManager,
      maxConcurrent: 1,
    );
    queue.registerHandler(
      'test.done',
      (context) async => const JobOutcome(bytesIn: 1000, bytesOut: 500),
    );
    return _Harness(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      queue: queue,
    );
  }

  Widget app(
    Widget child, {
    double textScale = 1.0,
    List<Override> overrides = const <Override>[],
  }) {
    return ProviderScope(
      overrides: <Override>[
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        ...overrides,
      ],
      child: _materialApp(child, textScale: textScale),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
    if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
      for (final state in tester.stateList<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      )) {
        if (state.mounted) state.removeCurrentSnackBar();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    for (var i = 0; i < 200 && queue.isBusy; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump(const Duration(milliseconds: 2));
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    queue.dispose();
    var closed = false;
    unawaited(
      db.close().then(
        (_) {
          closed = true;
        },
        onError: (Object error, StackTrace stackTrace) {
          closed = true;
        },
      ),
    );
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 3));
      });
      await tester.pump(const Duration(milliseconds: 5));
    }
    await tester.runAsync(() async {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

Widget _materialApp(Widget child, {double textScale = 1.0}) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: <LocalizationsDelegate<dynamic>>[
      ...GlobalMaterialLocalizations.delegates,
      AppLocalizations.delegate,
    ],
    builder: (context, child) {
      final data = MediaQuery.of(context);
      return MediaQuery(
        data: data.copyWith(textScaler: TextScaler.linear(textScale)),
        child: child ?? const SizedBox.shrink(),
      );
    },
    home: Scaffold(body: child),
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 400,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 8));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
  fail(reason);
}

Future<void> _pumpAsync(WidgetTester tester, {int rounds = 10}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
}

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pump();
}

Future<void> _removeSnackBars(WidgetTester tester) async {
  for (final state in tester.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    if (state.mounted) state.removeCurrentSnackBar();
  }
  await tester.pump(const Duration(milliseconds: 300));
}

/// Выполняет асинхронную операцию в тестовой зоне, продвигая кадры, чтобы
/// не блокировать очередь запросов Drift (в отличие от `tester.runAsync`
/// после UI-действий с активными stream-запросами).
Future<void> _runWithPump(WidgetTester tester, Future<void> future) async {
  var done = false;
  Object? error;
  unawaited(
    future.then(
      (_) => done = true,
      onError: (Object e, StackTrace stackTrace) {
        error = e;
        done = true;
      },
    ),
  );
  await _waitFor(
    tester,
    () => done,
    reason: 'Асинхронная операция с БД не завершилась',
  );
  if (error != null) throw error!;
}

List<Object> _takeExceptions(WidgetTester tester) {
  final errors = <Object>[];
  Object? error;
  while ((error = tester.takeException()) != null) {
    errors.add(error!);
  }
  return errors;
}

bool _hasText(String text) {
  if (find.textContaining(text).evaluate().isNotEmpty) return true;
  return find
      .byWidgetPredicate(
        (widget) =>
            widget is SelectableText && (widget.data ?? '').contains(text),
      )
      .evaluate()
      .isNotEmpty;
}

List<MethodCall> _mockClipboard(WidgetTester tester) {
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      calls.add(call);
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return calls;
}

String _clipboardText(List<MethodCall> calls) {
  final data = calls.lastWhere(
    (call) => call.method == 'Clipboard.setData',
    orElse: () => const MethodCall('none'),
  );
  if (data.method == 'none') return '';
  final arguments = data.arguments;
  if (arguments is Map) return '${arguments['text'] ?? ''}';
  return '';
}

Job _doneJob(
  String id,
  String outputPath, {
  String kind = 'convert.file',
  Map<String, Object?>? metrics,
}) {
  return Job(
    id: id,
    kind: kind,
    status: JobStatus.done,
    priority: JobPriority.normal,
    progress: 1,
    inputJson: '{}',
    outputJson: jsonEncode(<String, Object?>{
      'outputs': <String>[outputPath],
      'metrics': ?metrics,
    }),
    createdAt: 1700000000000,
    startedAt: 1700000000100,
    finishedAt: 1700000001000,
    durationMs: 900,
    bytesIn: 100,
    bytesOut: 50,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Лист результата: текст, копирование пути/текста, открытие и папка',
    (tester) async {
      _setSurface(tester, const Size(800, 1000));
      final sandbox = Directory.systemTemp.createTempSync('of_result_sheet_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final output = File(p.join(sandbox.path, 'summary.md'))
        ..writeAsStringSync('# Итог\nстрока результата');
      final calls = _mockClipboard(tester);
      final opened = <String>[];
      final revealed = <String>[];
      final job = _doneJob('job-text', output.path);
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: job,
            openFile: (path) async => opened.add(path),
            revealFile: (path) async => revealed.add(path),
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-text'))
            .evaluate()
            .isNotEmpty,
        reason: 'Текстовый предпросмотр результата не загрузился',
      );
      expect(_hasText('строка результата'), isTrue);
      expect(
        find.byKey(const ValueKey<String>('job-result-copy-text')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-lan-drop')),
        findsOneWidget,
      );
      expect(_hasText('summary.md'), isTrue);

      // Копировать путь.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-copy-path')),
      );
      await _waitFor(
        tester,
        () => find.text(_ru.tr('jobs.result.pathCopied')).evaluate().isNotEmpty,
        reason: 'Подтверждение копирования пути не показано',
      );
      expect(_clipboardText(calls), output.path);
      await _removeSnackBars(tester);

      // Копировать текст.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-copy-text')),
      );
      await _waitFor(
        tester,
        () => find.text(_ru.tr('jobs.result.textCopied')).evaluate().isNotEmpty,
        reason: 'Подтверждение копирования текста не показано',
      );
      expect(_clipboardText(calls), contains('строка результата'));
      await _removeSnackBars(tester);

      // Открыть и показать в папке (подменённые обработчики).
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-open')),
      );
      await _pumpAsync(tester, rounds: 3);
      expect(opened, <String>[output.path]);
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-reveal')),
      );
      await _pumpAsync(tester, rounds: 3);
      expect(revealed, <String>[output.path]);
    },
  );

  testWidgets(
    'Лист результата: изображение, PDF, переключение файлов и архив',
    (tester) async {
      _setSurface(tester, const Size(800, 1100));
      final sandbox = Directory.systemTemp.createTempSync('of_result_multi_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final pdf = File(p.join(sandbox.path, 'doc.pdf'))
        ..writeAsBytesSync(<int>[37, 80, 68, 70]);
      final png = File(p.join(sandbox.path, 'preview.png'))
        ..writeAsBytesSync(_tinyPng);
      final multiJob = Job(
        id: 'job-multi',
        kind: 'convert.file',
        status: JobStatus.done,
        priority: JobPriority.normal,
        progress: 1,
        inputJson: '{}',
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[pdf.path, png.path],
        }),
        createdAt: 1700000000000,
      );
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: multiJob,
            openFile: (path) async {},
            revealFile: (path) async {},
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-file-info'))
            .evaluate()
            .isNotEmpty,
        reason: 'Информация о PDF не показана',
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-output-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-output-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-copy-text')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('job-result-output-1')),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-image'))
            .evaluate()
            .isNotEmpty,
        reason: 'Предпросмотр изображения не показан',
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-copy-text')),
        findsNothing,
      );
      await _pumpAsync(tester, rounds: 4);
      expect(_takeExceptions(tester), isEmpty);

      // Архив: сводка из metrics задания.
      final archive = File(p.join(sandbox.path, 'bundle.zip'))
        ..writeAsBytesSync(<int>[80, 75, 5, 6]);
      final archiveJob = _doneJob(
        'job-archive',
        archive.path,
        kind: 'archive.create',
        metrics: <String, Object?>{
          'format': 'zip',
          'entries': 4,
          'volumes': 2,
          'encrypted': true,
          'encrypt_headers': true,
        },
      );
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: archiveJob,
            openFile: (path) async {},
            revealFile: (path) async {},
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-archive'))
            .evaluate()
            .isNotEmpty,
        reason: 'Сводка архива не показана',
      );
      expect(
        find.text(
          _ru.tr(
            'jobs.result.archive.format',
            params: <String, String>{'format': 'zip'},
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          _ru.tr(
            'jobs.result.archive.entries',
            params: <String, String>{'count': '4'},
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          _ru.tr(
            'jobs.result.archive.volumes',
            params: <String, String>{'count': '2'},
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.text(_ru.tr('jobs.result.archive.encrypted')),
        findsOneWidget,
      );
      expect(
        find.text(_ru.tr('jobs.result.archive.encryptedHeaders')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-result-copy-text')),
        findsNothing,
      );
      expect(_takeExceptions(tester), isEmpty);
    },
  );

  testWidgets(
    'Лист результата: отсутствующий файл, ошибка, нет результатов и LAN Drop',
    (tester) async {
      _setSurface(tester, const Size(800, 1000));
      final sandbox = Directory.systemTemp.createTempSync('of_result_missing_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final calls = _mockClipboard(tester);
      final missingPath = p.join(sandbox.path, 'gone.pdf');
      final job = _doneJob('job-missing', missingPath);
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: job,
            openFile: (path) async {
              fail('Открытие отсутствующего файла не должно вызываться');
            },
            revealFile: (path) async {},
          ),
        ),
      );
      final missingText = _ru.tr(
        'jobs.result.missing',
        params: <String, String>{'name': 'gone.pdf'},
      );
      await _waitFor(
        tester,
        () => find.text(missingText).evaluate().isNotEmpty,
        reason: 'Сообщение об отсутствующем файле не показано',
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('job-result-open')),
            )
            .onPressed,
        isNull,
      );
      // Копирование пути доступно и для отсутствующего файла.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-copy-path')),
      );
      await _waitFor(
        tester,
        () => find.text(_ru.tr('jobs.result.pathCopied')).evaluate().isNotEmpty,
        reason: 'Путь отсутствующего файла не скопирован',
      );
      expect(_clipboardText(calls), missingPath);
      await _removeSnackBars(tester);
      // LAN Drop без существующих файлов показывает русское уведомление.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-result-lan-drop')),
      );
      await _waitFor(
        tester,
        () => find.text(_ru.tr('lanDrop.noFiles')).evaluate().isNotEmpty,
        reason: 'Уведомление LAN Drop об отсутствии файлов не показано',
      );
      await _removeSnackBars(tester);

      // Каталог вместо файла приводит к ошибке чтения и кнопке «Повторить».
      final directoryJob = Job(
        id: 'job-dir',
        kind: 'convert.file',
        status: JobStatus.done,
        priority: JobPriority.normal,
        progress: 1,
        inputJson: '{}',
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[sandbox.path],
        }),
        createdAt: 1700000000000,
      );
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: directoryJob,
            openFile: (path) async {},
            revealFile: (path) async {},
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-retry'))
            .evaluate()
            .isNotEmpty,
        reason: 'Ошибка чтения результата не показана',
      );
      expect(
        find.textContaining(
          _ru.tr('jobs.result.loadError').split('{error}').first.trim(),
        ),
        findsOneWidget,
      );

      // Задание без выходных файлов.
      final emptyJob = Job(
        id: 'job-empty',
        kind: 'ocr.recognize',
        status: JobStatus.done,
        priority: JobPriority.normal,
        progress: 1,
        inputJson: '{}',
        outputJson: jsonEncode(<String, Object?>{'outputs': <String>[]}),
        createdAt: 1700000000000,
      );
      await tester.pumpWidget(
        _materialApp(
          JobResultSheet(
            job: emptyJob,
            openFile: (path) async {},
            revealFile: (path) async {},
          ),
        ),
      );
      expect(find.text(_ru.tr('jobs.result.noOutputs')), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('job-result-open')),
        findsNothing,
      );
    },
  );

  testWidgets('Лист результата 430px + масштаб 2.0: без переполнений', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 900));
    final sandbox = Directory.systemTemp.createTempSync('of_result_scale_');
    addTearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
    final output = File(p.join(sandbox.path, 'long-result-file-name.md'))
      ..writeAsStringSync('Текст результата\n' * 40);
    final job = _doneJob('job-scale', output.path);
    await tester.pumpWidget(
      _materialApp(
        JobResultSheet(
          job: job,
          openFile: (path) async {},
          revealFile: (path) async {},
        ),
        textScale: 2.0,
      ),
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('job-result-text'))
          .evaluate()
          .isNotEmpty,
      reason: 'Текст результата не загрузился',
    );
    await _pumpAsync(tester, rounds: 4);
    expect(_takeExceptions(tester), isEmpty);
  });

  testWidgets(
    'Задачи 430px + масштаб 2.0: плитки, действия и меню без переполнений',
    (tester) async {
      _setSurface(tester, const Size(430, 1400));
      final h = (await tester.runAsync(_Harness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final output = File(p.join(h.sandbox.path, 'result.pdf'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await tester.runAsync(() async {
        await h.db.enqueueJob(
          id: 'done-1',
          kind: 'pdf.compress',
          inputJson: '{"source":"in.pdf"}',
        );
        await h.db.markJobRunning('done-1');
        await h.db.completeJob(
          'done-1',
          bytesIn: 2048,
          bytesOut: 1024,
          outputJson: jsonEncode(<String, Object?>{
            'outputs': <String>[output.path],
          }),
        );
        await h.db.enqueueJob(
          id: 'failed-1',
          kind: 'convert.file',
          inputJson: '{"source":"in.docx"}',
        );
        await h.db.markJobRunning('failed-1');
        await h.db.failJob('failed-1', 'сбой конвертации');
        await h.db.enqueueJob(
          id: 'paused-1',
          kind: 'image.resize',
          inputJson: '{"source":"in.png"}',
        );
        await (h.db.update(
          h.db.jobs,
        )..where((t) => t.id.equals('paused-1'))).write(
          const JobsCompanion(status: Value<String>(JobStatus.paused)),
        );
        h.queue.pause();
        await h.queue.enqueue(
          const JobRequest(
            kind: 'test.done',
            input: <String, Object?>{'source': 'live'},
            id: 'live-1',
          ),
        );
        // Фиксируем порядок плиток: готовое задание первым.
        await (h.db.update(h.db.jobs)..where((t) => t.id.equals('done-1')))
            .write(const JobsCompanion(createdAt: Value<int>(4000)));
        await (h.db.update(h.db.jobs)..where((t) => t.id.equals('failed-1')))
            .write(const JobsCompanion(createdAt: Value<int>(3000)));
        await (h.db.update(h.db.jobs)..where((t) => t.id.equals('paused-1')))
            .write(const JobsCompanion(createdAt: Value<int>(2000)));
        await (h.db.update(h.db.jobs)..where((t) => t.id.equals('live-1')))
            .write(const JobsCompanion(createdAt: Value<int>(1000)));
      });
      await tester.pumpWidget(h.app(const JobsScreen(), textScale: 2.0));
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-primary-done-1'))
            .evaluate()
            .isNotEmpty,
        reason: 'Плитки заданий не загрузились',
      );
      await _pumpAsync(tester, rounds: 4);
      expect(_takeExceptions(tester), isEmpty);
      expect(
        find.byKey(const ValueKey<String>('job-select-done-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-primary-done-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-actions-done-1')),
        findsOneWidget,
      );

      // Меню действий открывается и не переполняется при крупном тексте.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-actions-done-1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('job-open-folder-done-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('job-lan-drop-done-1')),
        findsOneWidget,
      );
      expect(_takeExceptions(tester), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('Задачи: основные действия плитки (результат, отмена, повтор)', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1300));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final output = File(p.join(h.sandbox.path, 'result.txt'))
      ..writeAsStringSync('готовый результат');
    await tester.runAsync(() async {
      await h.db.enqueueJob(
        id: 'done-1',
        kind: 'convert.file',
        inputJson: '{}',
      );
      await h.db.markJobRunning('done-1');
      await h.db.completeJob(
        'done-1',
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[output.path],
        }),
      );
      await h.db.enqueueJob(
        id: 'failed-1',
        kind: 'test.done',
        inputJson: '{"source":"retry"}',
      );
      await h.db.markJobRunning('failed-1');
      await h.db.failJob('failed-1', 'сбой');
      h.queue.pause();
      await h.queue.enqueue(
        const JobRequest(
          kind: 'test.done',
          input: <String, Object?>{'source': 'live'},
          id: 'live-1',
        ),
      );
    });
    await tester.pumpWidget(h.app(const JobsScreen()));
    await _waitFor(
      tester,
      () =>
          find
              .byKey(const ValueKey<String>('job-primary-done-1'))
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const ValueKey<String>('job-primary-live-1'))
              .evaluate()
              .isNotEmpty,
      reason: 'Задания не загрузились',
    );

    // Готовое задание: основное действие открывает лист результата.
    final primaryDone = find.byKey(
      const ValueKey<String>('job-primary-done-1'),
    );
    await tester.ensureVisible(primaryDone);
    await tester.pump();
    await tester.tap(primaryDone);
    await tester.pump();
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('job-result-close'))
          .evaluate()
          .isNotEmpty,
      reason: 'Лист результата не открылся из плитки',
    );
    await _pumpAsync(tester, rounds: 5);
    expect(_hasText('готовый результат'), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('job-result-close')));
    await tester.pumpAndSettle();

    // Активное задание: основное действие отменяет его.
    final primaryLive = find.byKey(
      const ValueKey<String>('job-primary-live-1'),
    );
    await tester.ensureVisible(primaryLive);
    await tester.pump();
    await tester.tap(primaryLive);
    await tester.pump();
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.cancelRequested')).evaluate().isNotEmpty,
      reason: 'Подтверждение отмены не показано',
    );
    Job? cancelled;
    await _runWithPump(
      tester,
      h.db.jobById('live-1').then((job) => cancelled = job),
    );
    expect(cancelled!.status, JobStatus.cancelled);
    await _removeSnackBars(tester);

    // Ошибочное задание: основное действие повторяет его в очередь.
    final pendingBefore = h.queue.pendingCount;
    final primaryFailed = find.byKey(
      const ValueKey<String>('job-primary-failed-1'),
    );
    await tester.ensureVisible(primaryFailed);
    await tester.pump();
    await tester.tap(primaryFailed);
    await tester.pump();
    await _waitFor(
      tester,
      () => h.queue.pendingCount > pendingBefore,
      reason: 'Повтор задания не поставил его в очередь',
    );
    await _removeSnackBars(tester);
  });

  testWidgets('Задачи: меню — копирование ошибки, журнала и путей', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1300));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final calls = _mockClipboard(tester);
    final output = File(p.join(h.sandbox.path, 'result.pdf'))
      ..writeAsBytesSync(<int>[1, 2]);
    await tester.runAsync(() async {
      await h.db.enqueueJob(
        id: 'done-1',
        kind: 'pdf.compress',
        inputJson: '{}',
      );
      await h.db.markJobRunning('done-1');
      await h.db.completeJob(
        'done-1',
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[output.path],
        }),
      );
      await h.db.enqueueJob(
        id: 'failed-1',
        kind: 'convert.file',
        inputJson: '{}',
      );
      await h.db.markJobRunning('failed-1');
      await h.db.failJob('failed-1', 'ошибка конвертации');
      await h.db.addJobLog('failed-1', 'error', 'лог ошибки конвертации');
    });
    await tester.pumpWidget(h.app(const JobsScreen()));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('job-actions-failed-1'))
          .evaluate()
          .isNotEmpty,
      reason: 'Задания не загрузились',
    );

    // Копировать ошибку.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-actions-failed-1')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('job-copy-error-failed-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('job-copy-logs-failed-1')),
      findsOneWidget,
    );
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-copy-error-failed-1')),
    );
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.errorCopied')).evaluate().isNotEmpty,
      reason: 'Подтверждение копирования ошибки не показано',
    );
    expect(_clipboardText(calls), 'ошибка конвертации');
    await _removeSnackBars(tester);

    // Копировать журнал.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-actions-failed-1')),
    );
    await tester.pumpAndSettle();
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-copy-logs-failed-1')),
    );
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.logsCopied')).evaluate().isNotEmpty,
      reason: 'Подтверждение копирования журнала не показано',
    );
    expect(_clipboardText(calls), contains('[error] лог ошибки конвертации'));
    await _removeSnackBars(tester);

    // Копировать пути готового задания.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-actions-done-1')),
    );
    await tester.pumpAndSettle();
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('job-copy-paths-done-1')),
    );
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.pathsCopied')).evaluate().isNotEmpty,
      reason: 'Подтверждение копирования путей не показано',
    );
    expect(_clipboardText(calls), output.path);
    await _removeSnackBars(tester);
  });

  testWidgets('Задачи: пакетный выбор — все, копирование, отмена и повтор', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1400));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final calls = _mockClipboard(tester);
    final output = File(p.join(h.sandbox.path, 'batch.pdf'))
      ..writeAsBytesSync(<int>[3, 4]);
    await tester.runAsync(() async {
      await h.db.enqueueJob(
        id: 'done-1',
        kind: 'pdf.compress',
        inputJson: '{}',
      );
      await h.db.markJobRunning('done-1');
      await h.db.completeJob(
        'done-1',
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[output.path],
        }),
      );
      await h.db.enqueueJob(
        id: 'failed-1',
        kind: 'test.done',
        inputJson: '{"source":"retry"}',
      );
      await h.db.markJobRunning('failed-1');
      await h.db.failJob('failed-1', 'сбой');
      h.queue.pause();
      await h.queue.enqueue(
        const JobRequest(
          kind: 'test.done',
          input: <String, Object?>{'source': 'live'},
          id: 'live-1',
        ),
      );
    });
    await tester.pumpWidget(h.app(const JobsScreen()));
    await _waitFor(
      tester,
      () =>
          find
              .byKey(const ValueKey<String>('job-select-failed-1'))
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const ValueKey<String>('job-select-live-1'))
              .evaluate()
              .isNotEmpty,
      reason: 'Задания не загрузились',
    );

    // Выбрать все и скопировать пути выбранных.
    await tester.tap(find.byKey(const ValueKey<String>('jobs-select-all')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('jobs-selection-bar')),
      findsOneWidget,
    );
    expect(
      find.text(
        _ru.tr(
          'jobs.selection.selected',
          params: <String, String>{'count': '3'},
        ),
      ),
      findsOneWidget,
    );
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('jobs-batch-copy-paths')),
    );
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.pathsCopied')).evaluate().isNotEmpty,
      reason: 'Пути выбранных заданий не скопированы',
    );
    expect(_clipboardText(calls), output.path);
    await _removeSnackBars(tester);

    // Пакетная отмена активного задания.
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('jobs-batch-cancel')),
    );
    await _waitFor(
      tester,
      () => find
          .text(
            _ru.tr(
              'jobs.batch.cancelled',
              params: <String, String>{'count': '1'},
            ),
          )
          .evaluate()
          .isNotEmpty,
      reason: 'Подтверждение пакетной отмены не показано',
    );
    Job? live;
    await _runWithPump(
      tester,
      h.db.jobById('live-1').then((job) => live = job),
    );
    expect(live!.status, JobStatus.cancelled);
    await _removeSnackBars(tester);

    // Снять выбор, выбрать только ошибочное задание и повторить его.
    await tester.tap(
      find.byKey(const ValueKey<String>('jobs-clear-selection')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('jobs-selection-bar')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey<String>('job-select-failed-1')));
    await tester.pump();
    await _tapAsync(
      tester,
      find.byKey(const ValueKey<String>('jobs-batch-retry')),
    );
    await _waitFor(
      tester,
      () => find
          .text(
            _ru.tr(
              'jobs.batch.requeued',
              params: <String, String>{'count': '1'},
            ),
          )
          .evaluate()
          .isNotEmpty,
      reason: 'Подтверждение пакетного повтора не показано',
    );
    expect(h.queue.pendingCount, 1);
    await _removeSnackBars(tester);
  });
}
