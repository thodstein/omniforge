import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/watch/watch_folder_service.dart';
import 'package:path/path.dart' as p;

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 8),
  String reason = 'Условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> _waitForAsync(
  Future<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 8),
  String reason = 'Условие не выполнено вовремя',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> _pause([int ms = 120]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Directory sandbox;
  late Directory sourceDir;
  late Directory destDir;
  late AppDatabase database;
  late TempFileManager tempFileManager;
  late JobQueueService queue;
  late List<Map<String, Object?>> capturedInputs;
  WatchFolderService? service;

  Future<void> insertPipeline(String id) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.upsertPipeline(
      PipelinesCompanion.insert(
        id: id,
        name: 'Пайплайн $id',
        graphJson: '{"nodes":[],"edges":[]}',
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> insertRule({
    required String id,
    required String pipelineId,
    String? source,
    String? dest,
    String extensionFilter = 'pdf,docx',
    int settleMs = 90,
    bool enabled = true,
  }) async {
    await database.upsertWatchFolder(
      WatchFoldersCompanion.insert(
        id: id,
        sourceDir: source ?? sourceDir.path,
        extensionFilter: Value<String>(extensionFilter),
        pipelineId: pipelineId,
        destDir: dest ?? destDir.path,
        settleMs: Value<int>(settleMs),
        enabled: Value<bool>(enabled),
      ),
    );
  }

  void registerHandler(JobQueueService targetQueue) {
    targetQueue.registerHandler('pipeline.run', (context) async {
      capturedInputs.add(context.input);
      return const JobOutcome();
    });
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_watch_test_');
    sourceDir = Directory(p.join(sandbox.path, 'inbox'));
    destDir = Directory(p.join(sandbox.path, 'outbox'));
    await sourceDir.create(recursive: true);
    await destDir.create(recursive: true);
    database = AppDatabase.memory();
    tempFileManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    queue = JobQueueService(
      database: database,
      tempFileManager: tempFileManager,
      maxConcurrent: 1,
    );
    capturedInputs = <Map<String, Object?>>[];
    registerHandler(queue);
  });

  tearDown(() async {
    final active = service;
    service = null;
    if (active != null) {
      await active.dispose();
    }
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('WatchFolderService', () {
    test(
      'ставит pipeline.run с входом файла и обновляет last_event_at',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(
          id: 'rule-1',
          pipelineId: 'pipe-1',
          extensionFilter: '*.pdf; DOCX',
          settleMs: 100,
        );
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();
        expect(svc.isRunning, isTrue);
        expect(svc.statuses, hasLength(1));
        expect(svc.statuses.single.active, isTrue);
        expect(svc.statuses.single.error, isNull);
        await _pause();

        final file = File(p.join(sourceDir.path, 'a.pdf'));
        await file.writeAsString('pdf-content');

        await _waitFor(
          () => capturedInputs.isNotEmpty,
          reason: 'Задание для нового файла не поставлено',
        );
        final input = capturedInputs.single;
        expect(input['pipelineId'], 'pipe-1');
        expect(input['watchFolderId'], 'rule-1');
        expect(input['outputDir'], destDir.path);
        final inputs = input['inputs'] as List<Object?>;
        expect(inputs, hasLength(1));
        expect(p.equals(inputs.single! as String, file.path), isTrue);
        expect(p.equals(input['source']! as String, file.path), isTrue);

        final jobs = await database.recentJobs();
        expect(jobs, hasLength(1));
        expect(jobs.single.kind, 'pipeline.run');
        expect(jobs.single.pipelineId, 'pipe-1');

        await _waitForAsync(() async {
          final folders = await database.listWatchFolders();
          return folders.single.lastEventAt != null;
        }, reason: 'last_event_at не обновился');
        final stored = (await database.listWatchFolders()).single;
        expect(stored.lastEventAt, greaterThan(0));
      },
    );

    test('debounce склеивает серию записей в одно задание', () async {
      await insertPipeline('pipe-1');
      await insertRule(
        id: 'rule-debounce',
        pipelineId: 'pipe-1',
        extensionFilter: 'docx',
        settleMs: 150,
      );
      final svc = WatchFolderService(database: database, queue: queue);
      service = svc;
      await svc.start();
      await _pause();

      final file = File(p.join(sourceDir.path, 'doc.docx'));
      await file.writeAsString('part-1');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await file.writeAsString('part-1-part-2', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await file.writeAsString('part-3', mode: FileMode.append);

      await _waitFor(
        () => capturedInputs.isNotEmpty,
        reason: 'Задание после серии записей не поставлено',
      );
      await _pause(450);
      expect(capturedInputs, hasLength(1));
      final jobs = await database.recentJobs();
      expect(jobs, hasLength(1));
    });

    test(
      'игнорирует фильтр, destDir, .omniforge, каталоги и пустые файлы',
      () async {
        await insertPipeline('pipe-1');
        final nestedDest = Directory(p.join(sourceDir.path, 'out'));
        await nestedDest.create(recursive: true);
        await insertRule(
          id: 'rule-filter',
          pipelineId: 'pipe-1',
          dest: nestedDest.path,
          extensionFilter: 'pdf',
          settleMs: 70,
        );
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();
        await _pause();

        await File(p.join(sourceDir.path, 'skip.txt')).writeAsString('txt');
        await File(p.join(nestedDest.path, 'result.pdf'))
            .writeAsString('result');
        final internalDir = Directory(
          p.join(sourceDir.path, '.omniforge', 'temp'),
        );
        await internalDir.create(recursive: true);
        await File(p.join(internalDir.path, 'tmp.pdf')).writeAsString('tmp');
        await Directory(p.join(sourceDir.path, 'folder.pdf')).create();
        await File(p.join(sourceDir.path, 'empty.pdf')).writeAsBytes(<int>[]);

        await _pause(500);
        expect(
          capturedInputs,
          isEmpty,
          reason: 'Игнорируемые файлы не должны ставить задания',
        );
        expect((await database.recentJobs()), isEmpty);

        final real = File(p.join(sourceDir.path, 'real.PDF'));
        await real.writeAsString('real-pdf');
        await _waitFor(
          () => capturedInputs.isNotEmpty,
          reason: 'PDF с верхним регистром расширения не обработан',
        );
        expect(
          p.equals(
            (capturedInputs.single['inputs']! as List<Object?>).single!
                as String,
            real.path,
          ),
          isTrue,
        );

        final empty = File(p.join(sourceDir.path, 'empty.pdf'));
        await empty.writeAsString('now-not-empty');
        await _waitFor(
          () => capturedInputs.length >= 2,
          reason: 'Пустой файл не обработан после последующей записи',
        );
        expect(
          p.equals(
            (capturedInputs[1]['inputs']! as List<Object?>).single! as String,
            empty.path,
          ),
          isTrue,
        );
      },
    );

    test(
      'отключённое правило не наблюдается и даёт неактивный статус',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(id: 'rule-off', pipelineId: 'pipe-1', enabled: false);
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();
        expect(svc.statuses.single.active, isFalse);
        expect(svc.statuses.single.error, isNull);
        await _pause();
        await File(p.join(sourceDir.path, 'a.pdf')).writeAsString('data');
        await _pause(450);
        expect(capturedInputs, isEmpty);
      },
    );

    test('reload подхватывает новые и отключённые правила', () async {
      final sourceA = Directory(p.join(sandbox.path, 'source_a'));
      final sourceB = Directory(p.join(sandbox.path, 'source_b'));
      await sourceA.create(recursive: true);
      await sourceB.create(recursive: true);
      await insertPipeline('pipe-1');
      await insertRule(
        id: 'rule-a',
        pipelineId: 'pipe-1',
        source: sourceA.path,
      );
      final svc = WatchFolderService(database: database, queue: queue);
      service = svc;
      await svc.start();
      await _pause();

      await File(p.join(sourceA.path, 'first.pdf')).writeAsString('one');
      await _waitFor(() => capturedInputs.length == 1);

      await insertRule(
        id: 'rule-b',
        pipelineId: 'pipe-1',
        source: sourceB.path,
      );
      await svc.reload();
      expect(svc.statuses, hasLength(2));
      await _pause();

      await File(p.join(sourceB.path, 'second.pdf')).writeAsString('two');
      await _waitFor(
        () => capturedInputs.length == 2,
        reason: 'Новое правило не заработало после reload',
      );
      expect(
        p.equals(
          (capturedInputs[1]['inputs']! as List<Object?>).single! as String,
          p.join(sourceB.path, 'second.pdf'),
        ),
        isTrue,
      );

      final current = (await database.listWatchFolders()).firstWhere(
        (folder) => folder.id == 'rule-a',
      );
      await database.upsertWatchFolder(
        current.copyWith(enabled: false).toCompanion(true),
      );
      await svc.reload();
      await _pause();
      await File(p.join(sourceA.path, 'third.pdf')).writeAsString('three');
      await _pause(450);
      expect(
        capturedInputs,
        hasLength(2),
        reason: 'Отключённое после reload правило продолжило наблюдение',
      );
    });

    test(
      'отсутствующая папка даёт ошибку в статусе, не ломая остальные',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(
          id: 'bad',
          pipelineId: 'pipe-1',
          source: p.join(sandbox.path, 'does-not-exist'),
        );
        await insertRule(id: 'good', pipelineId: 'pipe-1');
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();

        final bad = svc.statusFor('bad');
        expect(bad, isNotNull);
        expect(bad!.active, isFalse);
        expect(bad.error, isNotNull);
        expect(bad.error, isNotEmpty);
        final good = svc.statusFor('good');
        expect(good, isNotNull);
        expect(good!.active, isTrue);
        expect(good.error, isNull);
        await _pause();

        await File(p.join(sourceDir.path, 'ok.pdf')).writeAsString('ok');
        await _waitFor(
          () => capturedInputs.length == 1,
          reason: 'Соседнее правило не работает при ошибке другого',
        );
      },
    );

    test(
      'ошибка постановки задания сохраняется в статусе и не ломает watcher',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(id: 'rule-err', pipelineId: 'pipe-1');
        final isolatedQueue = JobQueueService(
          database: database,
          tempFileManager: tempFileManager,
          maxConcurrent: 1,
        );
        addTearDown(isolatedQueue.dispose);
        final svc = WatchFolderService(
          database: database,
          queue: isolatedQueue,
        );
        service = svc;
        await svc.start();
        await _pause();

        await File(p.join(sourceDir.path, 'fail.pdf')).writeAsString('fail');
        await _waitForAsync(
          () async => svc.statusFor('rule-err')?.error != null,
          reason: 'Ошибка enqueue не отражена в статусе',
        );
        expect(svc.statusFor('rule-err')?.active, isTrue);
        expect(svc.lastError, isNull);

        registerHandler(isolatedQueue);
        await File(p.join(sourceDir.path, 'ok.pdf')).writeAsString('ok');
        await _waitFor(
          () => capturedInputs.length == 1,
          reason: 'Watcher не продолжил работу после ошибки enqueue',
        );
        await _waitForAsync(
          () async => svc.statusFor('rule-err')?.error == null,
          reason: 'Ошибка статуса не сброшена после успешной постановки',
        );
        expect(
          (await database.listWatchFolders()).single.lastEventAt,
          isNotNull,
        );
      },
    );

    test('settleOverride переопределяет задержку из БД', () async {
      await insertPipeline('pipe-1');
      await insertRule(
        id: 'rule-override',
        pipelineId: 'pipe-1',
        settleMs: 10000,
      );
      final svc = WatchFolderService(
        database: database,
        queue: queue,
        settleOverride: const Duration(milliseconds: 60),
      );
      service = svc;
      await svc.start();
      await _pause();
      await File(p.join(sourceDir.path, 'fast.pdf')).writeAsString('fast');
      await _waitFor(
        () => capturedInputs.length == 1,
        timeout: const Duration(seconds: 4),
        reason: 'settleOverride не применён',
      );
    });

    test(
      'dispose отменяет таймеры и снимает наблюдение (идемпотентно)',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(id: 'rule-dispose', pipelineId: 'pipe-1');
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();
        await _pause();

        await File(p.join(sourceDir.path, 'first.pdf')).writeAsString('first');
        await _waitFor(() => capturedInputs.length == 1);

        await svc.dispose();
        expect(svc.isRunning, isFalse);
        expect(svc.statuses, isEmpty);
        await svc.dispose();

        await File(p.join(sourceDir.path, 'second.pdf'))
            .writeAsString('second');
        await _pause(450);
        expect(capturedInputs, hasLength(1));
      },
    );

    test(
      'dispose до срабатывания debounce отменяет отложенное задание',
      () async {
        await insertPipeline('pipe-1');
        await insertRule(
          id: 'rule-pending',
          pipelineId: 'pipe-1',
          settleMs: 300,
        );
        final svc = WatchFolderService(database: database, queue: queue);
        service = svc;
        await svc.start();
        await _pause();

        await File(p.join(sourceDir.path, 'pending.pdf')).writeAsString('data');
        await _pause(80);
        await svc.dispose();
        await _pause(500);
        expect(capturedInputs, isEmpty);
      },
    );
  });
}
