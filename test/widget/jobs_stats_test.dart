import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/jobs/jobs_screen.dart';
import 'package:path/path.dart' as p;

class _JobsHarness {
  _JobsHarness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.queue,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final JobQueueService queue;

  static Future<_JobsHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_jobs_ui_');
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(database: db, tempFileManager: tempManager);
    queue.registerHandler('test.done', (context) async {
      await context.database.setSetting('jobs.test.last', context.jobId);
      return const JobOutcome(bytesIn: 1000, bytesOut: 500);
    });
    return _JobsHarness(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      queue: queue,
    );
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(body: child),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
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
  int attempts = 300,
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

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 300,
}) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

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

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pump();
}

String _tileValue(WidgetTester tester, String id) {
  final finder = find.byKey(ValueKey<String>('jobs-stat-$id'));
  expect(finder, findsOneWidget, reason: 'Плитка статистики $id не найдена');
  final texts = tester
      .widgetList<Text>(
        find.descendant(of: finder, matching: find.byType(Text)),
      )
      .map((widget) => widget.data ?? '')
      .toList(growable: false);
  expect(texts.length, 2, reason: 'Ожидались подпись и значение $id');
  return texts.last;
}

Future<void> _setJobTiming(
  AppDatabase db,
  String id, {
  required int durationMs,
  required int bytesIn,
  required int bytesOut,
}) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  await (db.update(db.jobs)..where((table) => table.id.equals(id))).write(
    JobsCompanion(
      durationMs: Value<int?>(durationMs),
      bytesIn: Value<int?>(bytesIn),
      bytesOut: Value<int?>(bytesOut),
      createdAt: Value<int>(now - durationMs),
      startedAt: Value<int?>(now - durationMs),
      finishedAt: Value<int?>(now),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Статистика задач: счётчики, байты, длительность, скорость, успешность и обновление',
    (tester) async {
      _setSurface(tester, const Size(900, 1700));
      final h = (await tester.runAsync(_JobsHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      await tester.runAsync(() async {
        await h.db.enqueueJob(
          id: 'done-1',
          kind: 'ocr',
          inputJson: '["a.pdf"]',
        );
        await h.db.markJobRunning('done-1');
        await h.db.completeJob('done-1', bytesIn: 8192, bytesOut: 4096);
        await _setJobTiming(
          h.db,
          'done-1',
          durationMs: 2000,
          bytesIn: 8192,
          bytesOut: 4096,
        );
        await h.db.enqueueJob(
          id: 'done-2',
          kind: 'pdf.compress',
          inputJson: '["b.pdf"]',
        );
        await h.db.markJobRunning('done-2');
        await h.db.completeJob('done-2', bytesIn: 2048, bytesOut: 0);
        await _setJobTiming(
          h.db,
          'done-2',
          durationMs: 6000,
          bytesIn: 2048,
          bytesOut: 0,
        );
        await h.db.enqueueJob(
          id: 'failed-1',
          kind: 'convert.file',
          inputJson: '["c.docx"]',
        );
        await h.db.markJobRunning('failed-1');
        await h.db.failJob('failed-1', 'сбой конвертации');
        await h.db.enqueueJob(
          id: 'cancelled-1',
          kind: 'archive.create',
          inputJson: '["d"]',
        );
        await h.db.markJobRunning('cancelled-1');
        await h.db.cancelJob('cancelled-1', reason: 'отменено');
        await h.db.enqueueJob(
          id: 'queued-1',
          kind: 'speech.transcribe',
          inputJson: '["e.mp3"]',
        );
        await h.db.enqueueJob(
          id: 'running-1',
          kind: 'media.extractAudio',
          inputJson: '["f.mp4"]',
        );
        await h.db.markJobRunning('running-1');
        await h.db.enqueueJob(
          id: 'paused-1',
          kind: 'image.resize',
          inputJson: '["g.png"]',
        );
        await (h.db.update(
          h.db.jobs,
        )..where((table) => table.id.equals('paused-1'))).write(
          const JobsCompanion(status: Value<String>(JobStatus.paused)),
        );
      });

      await tester.pumpWidget(h.app(const JobsScreen()));
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('jobs-stat-done'))
            .evaluate()
            .isNotEmpty,
        reason: 'Карточка статистики не загрузилась',
      );
      expect(find.text('Статистика'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // Свёрнутый вид: 4 KPI (обработано, с ошибкой, экономия, активные).
      expect(
        find.byKey(const ValueKey<String>('jobs-stat-total')),
        findsNothing,
      );
      expect(_tileValue(tester, 'done'), '2');
      expect(_tileValue(tester, 'failed'), '1');
      expect(_tileValue(tester, 'active'), '2');
      expect(_tileValue(tester, 'savings'), '60.0%');

      // Разворот показывает полную таблицу из 12 показателей.
      await tester.tap(find.byKey(const ValueKey<String>('jobs-stats-toggle')));
      await tester.pump();
      expect(_tileValue(tester, 'done'), '2');
      expect(_tileValue(tester, 'total'), '7');
      expect(_tileValue(tester, 'failed'), '1');
      expect(_tileValue(tester, 'cancelled'), '1');
      expect(_tileValue(tester, 'active'), '2');
      expect(_tileValue(tester, 'saved'), '6.0 КБ');
      expect(_tileValue(tester, 'in'), '10.0 КБ');
      expect(_tileValue(tester, 'out'), '4.0 КБ');
      expect(_tileValue(tester, 'avgDuration'), '4.0 с');
      expect(_tileValue(tester, 'avgSpeed'), '2.0 КБ/с');
      expect(_tileValue(tester, 'success'), '28.6%');
      expect(find.text('На паузе: 1'), findsOneWidget);

      // История задач не сломана: типы заданий локализованы в списке.
      expect(find.text('OCR: распознавание'), findsOneWidget);
      expect(find.text('PDF: сжатие'), findsOneWidget);

      // Кнопка обновления перечитывает статистику из БД.
      await _runWithPump(tester, () async {
        await h.db.enqueueJob(
          id: 'done-3',
          kind: 'ocr.requisites',
          inputJson: '["h.pdf"]',
        );
        await h.db.markJobRunning('done-3');
        await h.db.completeJob('done-3', bytesIn: 1024, bytesOut: 1024);
        await _setJobTiming(
          h.db,
          'done-3',
          durationMs: 1000,
          bytesIn: 1024,
          bytesOut: 1024,
        );
      }());
      await _tapAsync(tester, find.byTooltip('Обновить статистику'));
      await _waitFor(
        tester,
        () => _tileValue(tester, 'total') == '8',
        reason: 'Статистика не обновилась после нажатия кнопки',
      );
      expect(_tileValue(tester, 'done'), '3');
      expect(_tileValue(tester, 'in'), '11.0 КБ');
      expect(_tileValue(tester, 'out'), '5.0 КБ');
      expect(_tileValue(tester, 'avgDuration'), '3.0 с');
      expect(_tileValue(tester, 'success'), '37.5%');

      // Повторное нажатие сворачивает карточку обратно к 4 KPI.
      await tester.tap(find.byKey(const ValueKey<String>('jobs-stats-toggle')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('jobs-stat-total')),
        findsNothing,
      );
      expect(_tileValue(tester, 'done'), '3');
    },
  );

  testWidgets(
    'Статистика задач: пустое состояние и автообновление по событиям очереди',
    (tester) async {
      _setSurface(tester, const Size(900, 1500));
      final h = (await tester.runAsync(_JobsHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });

      await tester.pumpWidget(h.app(const JobsScreen()));
      await _waitForText(tester, 'Задач пока нет');
      // При нулевом числе заданий статистика скрыта целиком.
      await _waitFor(
        tester,
        () => find.text('Статистика').evaluate().isEmpty,
        reason: 'Статистика должна скрываться при нуле заданий',
      );
      expect(find.text('Статистика'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('jobs-stat-total')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('jobs-stats-toggle')),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // Даём подписке на очередь завершить подключение.
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        });
        await tester.pump(const Duration(milliseconds: 5));
      }

      String? jobId;
      await _runWithPump(
        tester,
        h.queue
            .enqueue(
              const JobRequest(kind: 'test.done', input: <String, Object?>{}),
            )
            .then((value) => jobId = value),
      );
      expect(jobId, isNotNull);
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('jobs-stat-done'))
            .evaluate()
            .isNotEmpty,
        reason: 'Статистика не появилась после постановки задания в очередь',
      );
      await _waitFor(
        tester,
        () => _tileValue(tester, 'done') == '1',
        reason: 'Статистика не обновилась после выполнения задания',
      );
      // Разворачиваем полную таблицу и проверяем все показатели.
      await tester.tap(find.byKey(const ValueKey<String>('jobs-stats-toggle')));
      await tester.pump();
      await _waitFor(
        tester,
        () => _tileValue(tester, 'total') == '1',
        reason: 'Полная статистика не показывает итог',
      );
      expect(_tileValue(tester, 'in'), '1000 Б');
      expect(_tileValue(tester, 'out'), '500 Б');
      expect(_tileValue(tester, 'failed'), '0');
      expect(_tileValue(tester, 'success'), '100.0%');
      await _waitFor(
        tester,
        () => find.text('test.done').evaluate().isNotEmpty,
        reason: 'Задание не появилось в истории',
      );
      expect(find.text('Готово'), findsOneWidget);
    },
  );

  testWidgets('Очередь: кнопка паузы и возобновления в JobsScreen', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 900));
    final h = (await tester.runAsync(_JobsHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.pumpWidget(h.app(const JobsScreen()));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('jobs-pause-queue-button'))
          .evaluate()
          .isNotEmpty,
      reason: 'Кнопка паузы очереди не появилась',
    );
    expect(find.text('Пауза очереди'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('jobs-pause-queue-button')),
    );
    await tester.pump();
    expect(h.queue.isPaused, isTrue);
    expect(find.text('Продолжить очередь'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('jobs-pause-queue-button')),
    );
    await tester.pump();
    expect(h.queue.isPaused, isFalse);
    expect(find.text('Пауза очереди'), findsOneWidget);
  });
}
