import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

FutureOr<Object?> _testDoubleTask(Object? args) {
  final map = (args! as Map).cast<String, Object?>();
  return (map['value'] as num).toInt() * 2;
}

FutureOr<Object?> _testDelayTask(Object? args) async {
  final map = (args! as Map).cast<String, Object?>();
  final delayMs = (map['delayMs'] as num?)?.toInt() ?? 0;
  await Future<void>.delayed(Duration(milliseconds: delayMs));
  return map['value'];
}

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _waitForAsync(
  Future<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String reason = 'условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory sandbox;
  late TempFileManager tempManager;
  late AppDatabase database;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_jobs_test_');
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
  });

  tearDown(() async {
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('JobQueueService', () {
    test(
      'соблюдает приоритеты и порядок постановки (High → Normal → Low)',
      () async {
        final queue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 1,
        );
        addTearDown(queue.dispose);
        final executed = <String>[];
        queue.registerHandler('test.order', (context) async {
          executed.add('${context.input['value']}');
          return const JobOutcome();
        });
        queue.pause();
        await queue.enqueue(
          const JobRequest(
            kind: 'test.order',
            input: <String, Object?>{'value': 'low'},
            priority: JobPriority.low,
            id: 'low',
          ),
        );
        await queue.enqueue(
          const JobRequest(
            kind: 'test.order',
            input: <String, Object?>{'value': 'normal-1'},
            id: 'n1',
          ),
        );
        await queue.enqueue(
          const JobRequest(
            kind: 'test.order',
            input: <String, Object?>{'value': 'high'},
            priority: JobPriority.high,
            id: 'high',
          ),
        );
        await queue.enqueue(
          const JobRequest(
            kind: 'test.order',
            input: <String, Object?>{'value': 'normal-2'},
            id: 'n2',
          ),
        );
        expect(queue.pendingCount, 4);
        expect(queue.isPaused, isTrue);

        queue.resume();
        await _waitFor(() => executed.length == 4 && !queue.isBusy);
        expect(executed, <String>['high', 'normal-1', 'normal-2', 'low']);
        for (final id in <String>['low', 'n1', 'high', 'n2']) {
          final job = await database.jobById(id);
          expect(job?.status, JobStatus.done);
          expect(job?.progress, 1.0);
        }
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
    );

    test(
      'изоляция сбоев: ошибка одного задания не прерывает остальные',
      () async {
        final queue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 2,
        );
        addTearDown(queue.dispose);
        queue.registerHandler('test.fail', (context) async {
          throw const EngineException('Сбой обработки');
        });
        queue.registerHandler('test.ok', (context) async {
          return const JobOutcome(
            outputs: <String>['out.txt'],
            bytesIn: 100,
            bytesOut: 40,
          );
        });
        await queue.enqueue(
          const JobRequest(
            kind: 'test.fail',
            input: <String, Object?>{},
            id: 'bad',
          ),
        );
        await queue.enqueue(
          const JobRequest(
            kind: 'test.ok',
            input: <String, Object?>{},
            id: 'good',
          ),
        );
        await _waitForAsync(
          () async => !queue.isBusy,
          reason: 'очередь не освободилась',
        );
        final bad = await database.jobById('bad');
        final good = await database.jobById('good');
        expect(bad!.status, JobStatus.failed);
        expect(bad.error, contains('Сбой обработки'));
        expect(good!.status, JobStatus.done);
        expect(good.bytesIn, 100);
        expect(good.bytesOut, 40);
        final logs = await database.jobLogsFor('bad');
        expect(logs.any((log) => log.level == 'error'), isTrue);
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
    );

    test('отмена выполняющегося задания через CancellationToken', () async {
      final queue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      addTearDown(queue.dispose);
      var started = false;
      queue.registerHandler('test.block', (context) async {
        started = true;
        await context.cancel.whenCancelled;
        context.cancel.throwIfCancelled();
        return const JobOutcome();
      });
      await queue.enqueue(
        const JobRequest(
          kind: 'test.block',
          input: <String, Object?>{},
          id: 'block',
        ),
      );
      await _waitFor(() => started);
      await queue.cancel('block');
      await _waitFor(
        () => !queue.isBusy,
        reason: 'отменённое задание не завершилось',
      );
      final job = await database.jobById('block');
      expect(job!.status, JobStatus.cancelled);
      expect(job.error, 'Отменено пользователем');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test(
      'отмена ожидающего задания до запуска не вызывает обработчик',
      () async {
        final queue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 1,
        );
        addTearDown(queue.dispose);
        var called = false;
        queue.registerHandler('test.order', (context) async {
          called = true;
          return const JobOutcome();
        });
        queue.pause();
        await queue.enqueue(
          const JobRequest(
            kind: 'test.order',
            input: <String, Object?>{},
            id: 'pending',
          ),
        );
        await queue.cancel('pending');
        expect(queue.pendingCount, 0);
        final job = await database.jobById('pending');
        expect(job!.status, JobStatus.cancelled);
        expect(job.error, 'Отменено до запуска');
        queue.resume();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(called, isFalse);
      },
    );

    test('пул воркеров ограничивает параллельность maxConcurrent', () async {
      final queue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 2,
      );
      addTearDown(queue.dispose);
      final gates = <String, Completer<void>>{
        'a': Completer<void>(),
        'b': Completer<void>(),
        'c': Completer<void>(),
      };
      final started = <String>[];
      var active = 0;
      var maxActive = 0;
      queue.registerHandler('test.gate', (context) async {
        final id = '${context.input['id']}';
        started.add(id);
        active++;
        if (active > maxActive) maxActive = active;
        await gates[id]!.future;
        active--;
        return const JobOutcome();
      });
      for (final id in <String>['a', 'b', 'c']) {
        await queue.enqueue(
          JobRequest(
            kind: 'test.gate',
            input: <String, Object?>{'id': id},
            id: 'job_$id',
          ),
        );
      }
      await _waitFor(() => started.length == 2);
      expect(maxActive, 2);
      // Порядок старта параллельных воркеров недетерминирован.
      expect(started.toSet(), <String>{'a', 'b'});
      final cJob = await database.jobById('job_c');
      expect(cJob!.status, JobStatus.queued);

      gates['a']!.complete();
      await _waitFor(() => started.length == 3);
      expect(started.toSet(), <String>{'a', 'b', 'c'});
      expect(maxActive, 2);
      gates['b']!.complete();
      gates['c']!.complete();
      await _waitForAsync(() async => !queue.isBusy);
      for (final id in <String>['job_a', 'job_b', 'job_c']) {
        expect((await database.jobById(id))!.status, JobStatus.done);
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('восстановление прерванных заданий прошлой сессии', () async {
      final queue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
      );
      addTearDown(queue.dispose);
      await database.enqueueJob(id: 'running', kind: 'x', inputJson: '{}');
      await database.markJobRunning('running');
      await database.enqueueJob(id: 'queued', kind: 'x', inputJson: '{}');
      await database.enqueueJob(id: 'paused', kind: 'x', inputJson: '{}');
      await database.customStatement(
        "UPDATE jobs SET status = 'paused' WHERE id = 'paused'",
      );
      await database.enqueueJob(id: 'done', kind: 'x', inputJson: '{}');
      await database.markJobRunning('done');
      await database.completeJob('done');

      final recovered = await queue.recoverInterrupted();
      expect(recovered, 3);
      for (final id in <String>['running', 'queued', 'paused']) {
        final job = await database.jobById(id);
        expect(job!.status, JobStatus.failed);
        expect(job.error, contains('Прервано'));
      }
      expect((await database.jobById('done'))!.status, JobStatus.done);
    });

    test('сводная статистика и очистка завершённых заданий', () async {
      await database.enqueueJob(id: 'done1', kind: 'x', inputJson: '{}');
      await database.markJobRunning('done1');
      await database.completeJob('done1', bytesIn: 1000, bytesOut: 400);
      await database.enqueueJob(id: 'fail1', kind: 'x', inputJson: '{}');
      await database.markJobRunning('fail1');
      await database.failJob('fail1', 'ошибка');
      await database.enqueueJob(id: 'cancel1', kind: 'x', inputJson: '{}');
      await database.cancelJob('cancel1');
      await database.enqueueJob(id: 'wait', kind: 'x', inputJson: '{}');

      final summary = await database.jobSummary();
      expect(summary.total, 4);
      expect(summary.done, 1);
      expect(summary.failed, 1);
      expect(summary.cancelled, 1);
      expect(summary.bytesIn, 1000);
      expect(summary.bytesOut, 400);
      expect(summary.savedBytes, 600);
      expect(summary.savedPercent, closeTo(60.0, 1e-9));

      final removed = await database.deleteFinishedJobs();
      expect(removed, 3);
      expect(await database.jobById('done1'), isNull);
      expect(await database.jobById('fail1'), isNull);
      expect(await database.jobById('cancel1'), isNull);
      expect((await database.jobById('wait'))!.status, JobStatus.queued);
    });

    test('отмена во время затирания temp не даёт статус done', () async {
      final slowManager = _SlowWipeTempManager(
        Directory(p.join(sandbox.path, 'slow_temp')),
      );
      final queue = JobQueueService(
        database: database,
        tempFileManager: slowManager,
        maxConcurrent: 1,
      );
      addTearDown(queue.dispose);
      queue.registerHandler(
        'test.instant',
        (context) async => const JobOutcome(outputs: <String>[]),
      );
      await queue.enqueue(
        const JobRequest(
          kind: 'test.instant',
          input: <String, Object?>{},
          id: 'tail-cancel',
        ),
      );
      await _waitFor(
        () => slowManager.wipeStarted.isCompleted,
        reason: 'Затирание temp не началось',
      );
      await queue.cancel('tail-cancel');
      slowManager.releaseWipe.complete();
      await _waitFor(
        () => !queue.isBusy,
        reason: 'Задание не завершилось после отмены',
      );
      final job = await database.jobById('tail-cancel');
      expect(job!.status, JobStatus.cancelled);
    });

    test('offload-задачи выполняются через реальный IsolatePool (очередь и runInline)', () async {
      final pool = IsolatePool(
        maxWorkers: 1,
        tasks: <String, IsolateTaskHandler>{'test.double': _testDoubleTask},
      );
      final queue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 1,
        cpuExecutor: pool,
      );
      var queueDisposed = false;
      addTearDown(() {
        if (!queueDisposed) queue.dispose();
        pool.dispose();
      });
      queue.registerHandler('test.offload', (context) async {
        final value = await context.offloadTask<int>('test.double', {
          'value': context.intOption('value') ?? 0,
        });
        return JobOutcome(metrics: <String, Object?>{'result': value});
      });
      final id = await queue.enqueue(
        const JobRequest(
          kind: 'test.offload',
          input: <String, Object?>{'value': 21},
          id: 'offload',
        ),
      );
      await _waitForAsync(
        () async => !queue.isBusy,
        reason: 'задание не завершилось',
      );
      final job = await database.jobById(id);
      expect(job!.status, JobStatus.done, reason: job.error);
      expect(job.outputJson, contains('"result":42'));
      expect(pool.workerCount, greaterThanOrEqualTo(1));

      final inlineOutcome = await queue.runInline(
        'test.offload',
        const <String, Object?>{'value': 5},
        cancel: CancellationToken(),
      );
      expect(inlineOutcome.metrics['result'], 10);
      expect(tempManager.rootDir.listSync(), isEmpty);

      queue.dispose();
      queueDisposed = true;
      expect(pool.isDisposed, isTrue);
    });

    test(
      'отмена во время offload убивает задачу пула и освобождает очередь',
      () async {
        final pool = IsolatePool(
          maxWorkers: 1,
          tasks: <String, IsolateTaskHandler>{
            'test.delay': _testDelayTask,
            'test.double': _testDoubleTask,
          },
        );
        final queue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 1,
          cpuExecutor: pool,
        );
        addTearDown(() {
          queue.dispose();
          pool.dispose();
        });
        queue.registerHandler('test.offloadDelay', (context) async {
          await context.offloadTask<Object?>('test.delay', {
            'delayMs': 10000,
            'value': 'x',
          });
          return const JobOutcome();
        });
        final id = await queue.enqueue(
          const JobRequest(
            kind: 'test.offloadDelay',
            input: <String, Object?>{},
            id: 'offload-cancel',
          ),
        );
        await _waitFor(
          () => pool.activeTaskCount == 1,
          reason: 'задача не передана в пул',
        );
        await queue.cancel(id);
        await _waitFor(
          () => !queue.isBusy,
          reason: 'отменённое задание не завершилось',
        );
        final job = await database.jobById(id);
        expect(job!.status, JobStatus.cancelled);
        expect(job.error, 'Отменено пользователем');
        expect(pool.activeTaskCount, 0);
        expect(tempManager.rootDir.listSync(), isEmpty);
        // Пул остаётся работоспособным после убийства воркера.
        expect(await pool.run<int>('test.double', {'value': 4}), 8);
      },
    );
  });
}

class _SlowWipeTempManager extends TempFileManager {
  _SlowWipeTempManager(super.rootDir);

  final Completer<void> wipeStarted = Completer<void>();
  final Completer<void> releaseWipe = Completer<void>();

  @override
  Future<void> wipeJob(JobWorkspace workspace) async {
    if (!wipeStarted.isCompleted) wipeStarted.complete();
    await releaseWipe.future;
    await super.wipeJob(workspace);
  }
}
