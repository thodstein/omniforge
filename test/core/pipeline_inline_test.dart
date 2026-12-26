import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late TempFileManager tempManager;
  late AppDatabase database;
  late JobQueueService queue;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_inline_test_');
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 1,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  List<FileSystemEntity> tempEntries() {
    final root = tempManager.rootDir;
    return root.existsSync()
        ? root.listSync(followLinks: false)
        : const <FileSystemEntity>[];
  }

  test(
    'runInline: успешное выполнение, контекст, прогресс/логи, temp и jobs',
    () async {
      JobRunContext? captured;
      queue.registerHandler('test.inline', (context) async {
        captured = context;
        final marker = File(
          p.join(context.workspace.workDir.path, 'marker.txt'),
        );
        await marker.writeAsString('данные', flush: true);
        expect(await marker.exists(), isTrue);
        context.progress(0.4, stage: 'Середина');
        context.log('info', 'Сообщение обработчика');
        return const JobOutcome(
          outputs: <String>['out.txt'],
          bytesIn: 10,
          bytesOut: 4,
        );
      });
      final progress = <(double, String?)>[];
      final logs = <(String, String)>[];
      final token = CancellationToken();
      final outcome = await queue.runInline(
        'test.inline',
        const <String, Object?>{'key': 'value'},
        cancel: token,
        pipelineId: 'pipe-1',
        onProgress: (fraction, {stage}) => progress.add((fraction, stage)),
        onLog: (level, message) => logs.add((level, message)),
      );
      expect(outcome.outputs, <String>['out.txt']);
      expect(outcome.bytesIn, 10);
      expect(outcome.bytesOut, 4);
      expect(captured, isNotNull);
      expect(captured!.jobId, startsWith('inline_'));
      expect(captured!.kind, 'test.inline');
      expect(captured!.input['key'], 'value');
      expect(captured!.pipelineId, 'pipe-1');
      expect(captured!.cancel, same(token));
      expect(
        progress.any((item) => item.$1 == 0.4 && item.$2 == 'Середина'),
        isTrue,
      );
      expect(logs, contains(('info', 'Сообщение обработчика')));
      expect(tempEntries(), isEmpty);
      expect(await database.recentJobs(), isEmpty);
    },
  );

  test('runInline: отсутствующий обработчик — EngineException', () async {
    await expectLater(
      queue.runInline(
        'no.such.kind',
        const <String, Object?>{},
        cancel: CancellationToken(),
      ),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('не зарегистрирован обработчик'),
        ),
      ),
    );
    expect(tempEntries(), isEmpty);
    expect(await database.recentJobs(), isEmpty);
  });

  test(
    'runInline: ошибка обработчика пробрасывается, temp зачищается',
    () async {
      queue.registerHandler('test.fail', (context) async {
        final file = File(p.join(context.workspace.workDir.path, 'secret.txt'));
        await file.writeAsString('временные данные', flush: true);
        throw const EngineException('Бум внутри обработчика');
      });
      await expectLater(
        queue.runInline(
          'test.fail',
          const <String, Object?>{},
          cancel: CancellationToken(),
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('Бум внутри обработчика'),
          ),
        ),
      );
      expect(tempEntries(), isEmpty);
      expect(await database.recentJobs(), isEmpty);
    },
  );

  test('runInline: отмена через CancellationToken', () async {
    final started = Completer<void>();
    queue.registerHandler('test.cancel', (context) async {
      started.complete();
      await context.cancel.whenCancelled;
      context.cancel.throwIfCancelled();
      return const JobOutcome();
    });
    final token = CancellationToken();
    final future = queue.runInline(
      'test.cancel',
      const <String, Object?>{},
      cancel: token,
    );
    await started.future;
    token.cancel('Отменено тестом');
    await expectLater(
      future,
      throwsA(
        isA<CancelledException>().having(
          (error) => error.message,
          'message',
          'Отменено тестом',
        ),
      ),
    );
    expect(tempEntries(), isEmpty);
    expect(await database.recentJobs(), isEmpty);
  });

  test('runInline: уже отменённый токен не запускает обработчик', () async {
    var called = false;
    queue.registerHandler('test.cancel', (context) async {
      called = true;
      return const JobOutcome();
    });
    final token = CancellationToken()..cancel('Заранее отменено');
    await expectLater(
      queue.runInline('test.cancel', const <String, Object?>{}, cancel: token),
      throwsA(isA<CancelledException>()),
    );
    expect(called, isFalse);
    expect(tempEntries(), isEmpty);
  });

  test('runInline не задействует воркеры и не мешает очереди', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    queue.registerHandler('test.queue', (context) async {
      started.complete();
      await gate.future;
      return const JobOutcome();
    });
    queue.registerHandler('test.inline', (context) async {
      return const JobOutcome(outputs: <String>['inline.out']);
    });
    queue.pause();
    await queue.enqueue(
      const JobRequest(
        kind: 'test.queue',
        input: <String, Object?>{},
        id: 'queued-job',
      ),
    );
    expect(queue.pendingCount, 1);
    expect(queue.runningCount, 0);

    final outcome = await queue.runInline(
      'test.inline',
      const <String, Object?>{},
      cancel: CancellationToken(),
    );
    expect(outcome.outputs, <String>['inline.out']);
    expect(queue.pendingCount, 1);
    expect(queue.runningCount, 0);
    expect((await database.jobById('queued-job'))!.status, JobStatus.queued);

    queue.resume();
    await started.future;
    gate.complete();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (queue.isBusy) {
      if (DateTime.now().isAfter(deadline)) fail('Очередь не завершилась');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((await database.jobById('queued-job'))!.status, JobStatus.done);
    expect((await database.recentJobs()).map((job) => job.id), <String>[
      'queued-job',
    ]);
    expect(tempEntries(), isEmpty);
  });
}
