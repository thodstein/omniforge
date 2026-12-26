import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

const String _testKey =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const String _otherKey =
    'ff0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

void main() {
  group('AppDatabase: SQLCipher и файл', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_db_test_');
    });

    tearDown(() async {
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test('in-memory база с ключом использует SQLCipher', () async {
      final db = AppDatabase.memory(keyHex: _testKey);
      addTearDown(db.close);
      final version = await db.cipherVersion();
      expect(
        version,
        isNotNull,
        reason: 'sqlite3 должен быть собран с SQLCipher (hooks.user_defines)',
      );
      expect(version, isNotEmpty);
    });

    test('некорректный ключ отклоняется', () {
      expect(() => AppDatabase.memory(keyHex: 'abc'), throwsArgumentError);
    });

    test('зашифрованный файл открывается с тем же ключом и не открывается с другим', () async {
      final file = File(p.join(sandbox.path, 'omniforge.sqlite'));
      final db = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      await db.setSetting('ui.themeMode', 'dark');
      await db.close();

      // Файл не должен содержать открытый текст (шифрование реально применено).
      final rawBytes = await file.readAsBytes();
      expect(String.fromCharCodes(rawBytes), isNot(contains('dark')));

      final reopened = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      addTearDown(reopened.close);
      expect(await reopened.getSetting('ui.themeMode'), 'dark');

      await expectLater(
        AppDatabase.openEncrypted(
          file: file,
          keyHex: _otherKey,
          background: false,
        ),
        throwsA(anyOf(isA<DatabaseEncryptionException>(), isA<Object>())),
      );
    });
  });

  group('AppDatabase: данные', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.memory(keyHex: _testKey);
      await db.cipherVersion();
    });

    tearDown(() async {
      await db.close();
    });

    test('настройки: запись, чтение, перезапись, allSettings', () async {
      expect(await db.getSetting('missing'), isNull);
      await db.setSetting('ui.themeMode', 'light');
      await db.setSetting('ui.themeMode', 'dark');
      await db.setSetting('security.requirePinOnStart', 'true');
      expect(await db.getSetting('ui.themeMode'), 'dark');
      expect(await db.allSettings(), <String, String>{
        'ui.themeMode': 'dark',
        'security.requirePinOnStart': 'true',
      });
    });

    test('жизненный цикл задания: очередь → выполнение → завершение', () async {
      final job = await db.enqueueJob(
        id: 'job-1',
        kind: 'pdf.compress',
        inputJson: '["C:/docs/a.pdf"]',
        priority: JobPriority.high,
      );
      expect(job.status, JobStatus.queued);
      expect(job.priority, JobPriority.high);
      expect(job.progress, 0);

      await db.addJobLog('job-1', 'info', 'Задание поставлено в очередь');
      await db.markJobRunning('job-1');
      final running = await db.jobById('job-1');
      expect(running!.status, JobStatus.running);
      expect(running.startedAt, isNotNull);

      await db.updateJobProgress('job-1', progress: 0.42, stage: 'ocr');
      await db.addJobLog('job-1', 'info', 'OCR страницы 2');
      final progress = await db.jobById('job-1');
      expect(progress!.progress, closeTo(0.42, 0.0001));
      expect(progress.stage, 'ocr');

      await db.completeJob(
        'job-1',
        outputJson: '["C:/out/a.pdf"]',
        bytesIn: 1000,
        bytesOut: 400,
      );
      final done = await db.jobById('job-1');
      expect(done!.status, JobStatus.done);
      expect(done.progress, 1);
      expect(done.finishedAt, isNotNull);
      expect(done.durationMs, greaterThanOrEqualTo(0));
      expect(done.bytesIn, 1000);
      expect(done.bytesOut, 400);

      final logs = await db.jobLogsFor('job-1');
      expect(logs.map((l) => l.message), <String>[
        'Задание поставлено в очередь',
        'OCR страницы 2',
      ]);
    });

    test('ошибка и отмена задания, очистка завершённых', () async {
      await db.enqueueJob(id: 'job-fail', kind: 'convert', inputJson: '[]');
      await db.markJobRunning('job-fail');
      await db.failJob('job-fail', 'битый файл');
      final failed = await db.jobById('job-fail');
      expect(failed!.status, JobStatus.failed);
      expect(failed.error, 'битый файл');

      await db.enqueueJob(id: 'job-cancel', kind: 'ocr', inputJson: '[]');
      await db.markJobRunning('job-cancel');
      await db.cancelJob('job-cancel');
      expect((await db.jobById('job-cancel'))!.status, JobStatus.cancelled);

      await db.enqueueJob(id: 'job-active', kind: 'ocr', inputJson: '[]');
      await db.enqueueJob(id: 'job-queued', kind: 'ocr', inputJson: '[]');
      final removed = await db.deleteFinishedJobs();
      expect(removed, 2);
      final remaining = await db.recentJobs();
      expect(remaining.map((j) => j.id).toSet(), <String>{
        'job-active',
        'job-queued',
      });
    });

    test(
      'watchRecentJobs транслирует изменения и сортирует по убыванию createdAt',
      () async {
        final emissions = <List<String>>[];
        final sub = db.watchRecentJobs().listen(
          (jobs) => emissions.add(jobs.map((j) => j.id).toList()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await db.enqueueJob(id: 'job-a', kind: 'ocr', inputJson: '[]');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await db.enqueueJob(id: 'job-b', kind: 'ocr', inputJson: '[]');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await sub.cancel();
        expect(emissions, isNotEmpty);
        expect(emissions.last, <String>['job-b', 'job-a']);
      },
    );

    test('пайплайны: CRUD, избранное и SET NULL у заданий', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'p1',
          name: 'Скан в PDF',
          graphJson: '{"nodes":[],"edges":[]}',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await db.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'p2',
          name: 'Архив 3 МБ',
          graphJson: '{"nodes":[],"edges":[]}',
          isFavorite: const Value<bool>(true),
          createdAt: now,
          updatedAt: now,
        ),
      );
      final list = await db.listPipelines();
      expect(list.map((p) => p.id), <String>[
        'p2',
        'p1',
      ], reason: 'избранные идут первыми');

      await db.enqueueJob(
        id: 'job-p',
        kind: 'pipeline',
        inputJson: '[]',
        pipelineId: 'p1',
      );
      expect((await db.jobById('job-p'))!.pipelineId, 'p1');
      await db.deletePipeline('p1');
      expect((await db.jobById('job-p'))!.pipelineId, isNull);
    });

    test('профили сжатия: upsert и фильтр по типу', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.upsertCompressionProfile(
        CompressionProfilesCompanion.insert(
          id: 'pdf-office',
          name: 'Office',
          kind: 'pdf',
          paramsJson: '{"dpi":150,"quality":75}',
          isBuiltin: const Value<bool>(true),
          createdAt: now,
        ),
      );
      await db.upsertCompressionProfile(
        CompressionProfilesCompanion.insert(
          id: 'img-500k',
          name: 'До 500 КБ',
          kind: 'image',
          paramsJson: '{"maxBytes":512000}',
          createdAt: now,
        ),
      );
      expect((await db.listCompressionProfiles()).length, 2);
      expect(
        (await db.listCompressionProfiles(kind: 'pdf')).single.id,
        'pdf-office',
      );
    });

    test(
      'LRU-кэш SHA-256 инвалидируется по size/mtime и ограничивается prune',
      () async {
        await db.putCachedHash(path: 'a', size: 10, mtimeMs: 100, sha256: 'h1');
        expect(
          (await db.cachedHash('a', size: 10, mtimeMs: 100))?.sha256,
          'h1',
        );
        expect(await db.cachedHash('a', size: 11, mtimeMs: 100), isNull);
        expect(await db.cachedHash('a', size: 10, mtimeMs: 101), isNull);
        expect(await db.cachedHash('b', size: 10, mtimeMs: 100), isNull);

        for (var i = 0; i < 5; i++) {
          await db.putCachedHash(
            path: 'p$i',
            size: 1,
            mtimeMs: i,
            sha256: 's$i',
          );
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final pruned = await db.pruneHashCache(maxEntries: 2);
        expect(pruned, 4, reason: '6 записей (a + p0..p4) → оставить 2');
        final remaining = await db.select(db.fileHashes).get();
        expect(remaining.length, 2);
      },
    );

    test('горячие папки, карточки реквизитов и аудит-лог', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'p1',
          name: 'P',
          graphJson: '{}',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await db.upsertWatchFolder(
        WatchFoldersCompanion.insert(
          id: 'w1',
          sourceDir: 'C:/Inbox',
          pipelineId: 'p1',
          destDir: 'C:/Out',
        ),
      );
      final folders = await db.listWatchFolders();
      expect(folders.single.settleMs, 1500);
      expect(folders.single.enabled, isTrue);
      await db.deleteWatchFolder('w1');
      expect(await db.listWatchFolders(), isEmpty);

      await db.upsertSecureCard(
        SecureCardsCompanion.insert(
          id: 'card-1',
          title: 'Паспорт',
          kind: 'passport',
          fieldsEnc: Uint8List.fromList(<int>[1, 2, 3]),
          createdAt: now,
          updatedAt: now,
        ),
      );
      expect((await db.listSecureCards()).single.fieldsEnc, <int>[1, 2, 3]);
      await db.deleteSecureCard('card-1');
      expect(await db.listSecureCards(), isEmpty);

      await db.addAuditEntry(
        interfaceName: 'REST',
        operation: 'jobs.ocr',
        client: 'token-1',
        paths: 'C:/a.pdf',
        status: 'ok',
      );
      final audit = await db.recentAudit();
      expect(audit.single.interfaceName, 'REST');
      expect(audit.single.operation, 'jobs.ocr');
      expect(audit.single.status, 'ok');
    });
  });
}
