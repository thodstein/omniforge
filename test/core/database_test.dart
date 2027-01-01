import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/dedup/dhash.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/search/ocr_models.dart';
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

    test('схема v3: FTS5 включён, таблицы (включая recent_files), индексы и триггеры создаются', () async {
      final db = AppDatabase.memory(keyHex: _testKey);
      addTearDown(db.close);
      expect(db.schemaVersion, 3);

      final ftsOption = await db
          .customSelect(
            "SELECT sqlite_compileoption_used('ENABLE_FTS5') AS enabled",
          )
          .getSingle();
      expect(
        ftsOption.read<int>('enabled'),
        1,
        reason: 'sqlite3 должен быть собран с FTS5 (ENABLE_FTS5)',
      );

      final objects = await _schemaObjects(db);
      expect(
        objects,
        containsAll(<String>[
          'table:ocr_documents',
          'table:ocr_pages',
          'table:ocr_blocks',
          'table:ocr_entities',
          'table:ocr_fts',
          'table:recent_files',
          'index:idx_ocr_documents_sha256',
          'index:idx_ocr_blocks_doc_page',
          'index:idx_ocr_entities_doc_kind',
          'index:idx_recent_files_added_at',
          'trigger:ocr_documents_fts_ai',
          'trigger:ocr_documents_fts_ad',
          'trigger:ocr_documents_fts_au',
        ]),
      );

      expect(await _tableColumns(db, 'ocr_documents'), <String>{
        'id',
        'path',
        'sha256',
        'title',
        'mime',
        'engine',
        'language',
        'page_count',
        'text',
        'text_norm',
        'confidence',
        'created_at',
        'updated_at',
      });
      expect(await _tableColumns(db, 'ocr_pages'), <String>{
        'doc_id',
        'page_no',
        'width',
        'height',
        'text',
        'text_norm',
        'confidence',
      });
      expect(await _tableColumns(db, 'ocr_blocks'), <String>{
        'id',
        'doc_id',
        'page_no',
        'line_no',
        'x0',
        'y0',
        'x1',
        'y1',
        'text',
        'score',
      });
      expect(await _tableColumns(db, 'ocr_entities'), <String>{
        'id',
        'doc_id',
        'page_no',
        'kind',
        'value',
        'normalized',
        'context',
        'confidence',
      });
      expect(await _tableColumns(db, 'recent_files'), <String>{
        'id',
        'path',
        'name',
        'size_bytes',
        'kind',
        'added_at',
      });

      // FTS-индекс и триггеры работают сразу после onCreate.
      final id = await db.upsertOcrDocument(
        path: '/docs/memory.pdf',
        text: 'Проверка FTS5 в памяти. Ёжик.',
      );
      final hits = await db.searchOcrDocuments('ежик');
      expect(hits.single.id, id);
      await db.customStatement(
        "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
      );
    });

    test('зашифрованный файл v3: OCR-текст скрыт, поиск и каскад работают после переоткрытия', () async {
      final file = File(p.join(sandbox.path, 'ocr_encrypted.sqlite'));
      final db = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      final objects = await _schemaObjects(db);
      expect(objects, contains('table:ocr_documents'));
      expect(objects, contains('table:ocr_fts'));
      expect(objects, contains('trigger:ocr_documents_fts_ai'));

      final id = await db.upsertOcrDocument(
        path: '/docs/secret.pdf',
        text: 'Секретный договор SECRET_MARKER_42 про поставку.',
        title: 'Секретный',
        pageCount: 1,
        pages: const <OcrPageRecord>[
          OcrPageRecord(
            pageNo: 1,
            width: 10,
            height: 10,
            text: 'SECRET_MARKER_42',
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(kind: 'inn', value: '7707083893'),
        ],
      );
      await db.close();

      final raw = String.fromCharCodes(await file.readAsBytes());
      expect(raw, isNot(contains('SECRET_MARKER_42')));
      expect(raw, isNot(contains('secret_marker_42')));
      expect(raw, isNot(contains('Секретный')));

      final reopened = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      addTearDown(reopened.close);
      expect(reopened.schemaVersion, 3);
      final hits = await reopened.searchOcrDocuments('секретный');
      expect(hits.single.id, id);
      expect(hits.single.path, '/docs/secret.pdf');
      expect(hits.single.snippet, contains('[секретный]'));
      expect(await reopened.listOcrEntities(id), hasLength(1));
      expect(await reopened.select(reopened.ocrPages).get(), hasLength(1));

      await reopened.deleteOcrDocument(id);
      expect(await reopened.searchOcrDocuments('секретный'), isEmpty);
      expect(await reopened.select(reopened.ocrPages).get(), isEmpty);
      expect(await reopened.select(reopened.ocrEntities).get(), isEmpty);
      await reopened.customStatement(
        "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
      );
    });

    test('миграция v1→v3: данные сохраняются, OCR-схема/FTS/триггеры и recent_files создаются', () async {
      final file = File(p.join(sandbox.path, 'legacy_v1.sqlite'));
      final v1 = _V1AppDatabase(
        NativeDatabase(file, setup: (raw) => raw.execute(_keyPragma(_testKey))),
      );
      await v1.setSetting('legacy.setting', 'сохранено в v1');
      await v1.putCachedHash(
        path: '/legacy/a.png',
        size: 12,
        mtimeMs: 34,
        sha256: 'legacy-sha',
        phash: '0000000000000000',
      );
      final v1Objects = await _schemaObjects(v1);
      expect(v1Objects, isNot(contains('table:ocr_documents')));
      expect(v1Objects, isNot(contains('table:ocr_fts')));
      expect(v1Objects, contains('index:idx_jobs_status_priority'));
      final versionRow = await v1
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(versionRow.read<int>('user_version'), 1);
      await v1.close();

      final db = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      addTearDown(db.close);
      expect(db.schemaVersion, 3);
      expect(await db.getSetting('legacy.setting'), 'сохранено в v1');
      expect(
        (await db.cachedHash('/legacy/a.png', size: 12, mtimeMs: 34))?.sha256,
        'legacy-sha',
      );

      final migratedObjects = await _schemaObjects(db);
      expect(
        migratedObjects,
        containsAll(<String>[
          'table:ocr_documents',
          'table:ocr_pages',
          'table:ocr_blocks',
          'table:ocr_entities',
          'table:ocr_fts',
          'table:recent_files',
          'index:idx_jobs_status_priority',
          'index:idx_jobs_created_at',
          'index:idx_job_logs_job_id',
          'index:idx_watch_folders_enabled',
          'index:idx_ocr_documents_sha256',
          'index:idx_ocr_blocks_doc_page',
          'index:idx_ocr_entities_doc_kind',
          'index:idx_recent_files_added_at',
          'trigger:ocr_documents_fts_ai',
          'trigger:ocr_documents_fts_ad',
          'trigger:ocr_documents_fts_au',
        ]),
      );

      // Мигрированная схема совпадает со свежей v3 (объекты и колонки).
      final fresh = AppDatabase.memory(keyHex: _testKey);
      addTearDown(fresh.close);
      expect(migratedObjects, await _schemaObjects(fresh));
      for (final table in <String>[
        'ocr_documents',
        'ocr_pages',
        'ocr_blocks',
        'ocr_entities',
        'recent_files',
      ]) {
        expect(
          await _tableColumns(db, table),
          await _tableColumns(fresh, table),
          reason: 'колонки $table после миграции',
        );
      }

      // FTS, триггеры и каскад работают на мигрированной БД.
      final id = await db.upsertOcrDocument(
        path: '/docs/migrated.pdf',
        text: 'Договор после миграции. Ёжик в тумане.',
        title: 'Миграция',
        pageCount: 1,
        pages: const <OcrPageRecord>[
          OcrPageRecord(
            pageNo: 1,
            width: 100,
            height: 200,
            text: 'Договор после миграции',
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(kind: 'contract', value: 'Договор'),
        ],
      );
      final hits = await db.searchOcrDocuments('миграции');
      expect(hits.single.id, id);
      expect(hits.single.title, 'Миграция');
      await db.customStatement(
        "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
      );

      await db.upsertOcrDocument(
        path: '/docs/migrated.pdf',
        text: 'Обновлённый текст после миграции.',
      );
      expect(await db.searchOcrDocuments('ежик'), isEmpty);
      expect((await db.searchOcrDocuments('обновленный')).single.id, id);
      await db.deleteOcrDocument(id);
      expect(await db.searchOcrDocuments('миграции'), isEmpty);
      expect(await db.select(db.ocrPages).get(), isEmpty);
      expect(await db.select(db.ocrEntities).get(), isEmpty);
      await db.customStatement(
        "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
      );
    });

    test('миграция v2→v3: recent_files создаётся без потери данных, схема совпадает со свежей v3', () async {
      final file = File(p.join(sandbox.path, 'legacy_v2.sqlite'));
      final created = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      await created.setSetting('legacy.v2', 'данные v2');
      await created.enqueueJob(
        id: 'job-v2',
        kind: 'ocr.recognize',
        inputJson: '["a.pdf"]',
      );
      await created.upsertOcrDocument(
        path: '/docs/v2.pdf',
        text: 'Документ из версии 2. Ёжик.',
      );
      // Приводим файл к схеме v2: таблицы recent_files тогда ещё не было.
      await created.customStatement(
        'DROP INDEX IF EXISTS idx_recent_files_added_at',
      );
      await created.customStatement('DROP TABLE recent_files');
      await created.customStatement('PRAGMA user_version = 2');
      await created.close();

      final db = await AppDatabase.openEncrypted(
        file: file,
        keyHex: _testKey,
        background: false,
      );
      addTearDown(db.close);
      expect(db.schemaVersion, 3);
      expect(await db.getSetting('legacy.v2'), 'данные v2');
      expect((await db.jobById('job-v2'))!.kind, 'ocr.recognize');
      expect((await db.searchOcrDocuments('ежик')).single.path, '/docs/v2.pdf');

      final migratedObjects = await _schemaObjects(db);
      expect(migratedObjects, contains('table:recent_files'));
      expect(migratedObjects, contains('index:idx_recent_files_added_at'));
      final fresh = AppDatabase.memory(keyHex: _testKey);
      addTearDown(fresh.close);
      expect(migratedObjects, await _schemaObjects(fresh));
      expect(
        await _tableColumns(db, 'recent_files'),
        await _tableColumns(fresh, 'recent_files'),
      );

      await db.recordRecentFile(
        path: '/docs/v2.pdf',
        name: 'v2.pdf',
        sizeBytes: 42,
        kind: 'dashboard.kind.pdf',
      );
      final recent = await db.recentFiles();
      expect(recent.single.path, '/docs/v2.pdf');
      expect(recent.single.name, 'v2.pdf');
      expect(recent.single.sizeBytes, 42);
      expect(recent.single.kind, 'dashboard.kind.pdf');
      expect(recent.single.addedAt, greaterThan(0));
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

    test(
      'недавние файлы: запись, дедупликация, лимит 50, удаление и очистка',
      () async {
        final base = DateTime.fromMillisecondsSinceEpoch(1700000000000);
        await db.recordRecentFile(
          path: '/a/one.pdf',
          name: 'one.pdf',
          sizeBytes: 10,
          kind: 'dashboard.kind.pdf',
          addedAt: base,
        );
        await db.recordRecentFile(
          path: '/a/two.png',
          name: 'two.png',
          sizeBytes: 20,
          kind: 'dashboard.kind.image',
          addedAt: base.add(const Duration(seconds: 1)),
        );
        expect((await db.recentFiles()).map((file) => file.name), <String>[
          'two.png',
          'one.pdf',
        ]);

        // Повторная запись того же пути обновляет запись и поднимает её в
        // начало списка без дубликата.
        await db.recordRecentFile(
          path: '/a/one.pdf',
          name: 'one-renamed.pdf',
          sizeBytes: 11,
          kind: 'dashboard.kind.pdf',
          addedAt: base.add(const Duration(seconds: 2)),
        );
        final afterDedupe = await db.recentFiles();
        expect(afterDedupe.map((file) => file.path), <String>[
          '/a/one.pdf',
          '/a/two.png',
        ]);
        expect(afterDedupe.first.name, 'one-renamed.pdf');
        expect(afterDedupe.first.sizeBytes, 11);

        // Лимит истории: остаются 50 самых свежих записей.
        for (var i = 0; i < 60; i++) {
          await db.recordRecentFile(
            path: '/bulk/f$i.txt',
            name: 'f$i.txt',
            addedAt: base.add(Duration(seconds: 10 + i)),
          );
        }
        final limited = await db.recentFiles(limit: 100);
        expect(limited, hasLength(50));
        expect(limited.first.path, '/bulk/f59.txt');
        expect(limited.last.path, '/bulk/f10.txt');
        expect(await db.recentFiles(limit: 5), hasLength(5));
        expect(await db.recentFiles(limit: 0), isEmpty);

        // Удаление по пути и полная очистка.
        expect(await db.removeRecentFile('/bulk/f59.txt'), 1);
        expect(await db.removeRecentFile('/bulk/f59.txt'), 0);
        expect((await db.recentFiles(limit: 1)).single.path, '/bulk/f58.txt');
        expect(await db.clearRecentFiles(), 49);
        expect(await db.recentFiles(), isEmpty);

        // Пустой путь и пустое имя отклоняются/подставляются корректно.
        await expectLater(
          db.recordRecentFile(path: '   ', name: 'x'),
          throwsArgumentError,
        );
        await db.recordRecentFile(path: r'C:\docs\report.pdf', name: '');
        expect((await db.recentFiles()).single.name, 'report.pdf');
      },
    );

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

    test('saveFileDHash записывает 16 hex-символов dHash в phash', () async {
      await db.putCachedHash(
        path: '/img/a.png',
        size: 100,
        mtimeMs: 5,
        sha256: 'sha-a',
        phash: '0000000000000000',
      );
      expect(
        (await db.cachedHash('/img/a.png', size: 100, mtimeMs: 5))?.phash,
        '0000000000000000',
      );

      final updated = await db.saveFileDHash(
        path: '/img/a.png',
        dHashHex: DHash.toHex(-1),
      );
      expect(updated, 1);
      final row = await db.cachedHash('/img/a.png', size: 100, mtimeMs: 5);
      expect(row!.phash, 'ffffffffffffffff');
      expect(DHash.fromHex(row.phash!), -1);

      expect(
        await db.saveFileDHash(
          path: '/img/missing.png',
          dHashHex: DHash.toHex(7),
        ),
        0,
      );
      expect(
        () => db.saveFileDHash(path: '/img/a.png', dHashHex: 'not-hex'),
        throwsArgumentError,
      );
      expect(
        () => db.saveFileDHash(path: '/img/a.png', dHashHex: '1234'),
        throwsArgumentError,
      );
      expect(
        await db.saveFileDHash(
          path: '/img/a.png',
          dHashHex: '000000000000002A',
        ),
        1,
      );
      expect(
        (await db.cachedHash('/img/a.png', size: 100, mtimeMs: 5))?.phash,
        '000000000000002a',
        reason: 'hex приводится к нижнему регистру',
      );
    });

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

  group('AppDatabase: поиск FTS5 на 1000 документов', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.memory();
      await db.customSelect('SELECT 1').get();
    });

    tearDown(() async {
      await db.close();
    });

    test('индексация 1000 документов и поиск укладываются в разумное время', () async {
      const topics = <String>[
        'договор поставки',
        'счёт на оплату',
        'акт выполненных работ',
        'приказ',
        'доверенность',
        'устав организации',
      ];
      final insertWatch = Stopwatch()..start();
      for (var i = 0; i < 1000; i++) {
        final topic = topics[i % topics.length];
        final text =
            'Документ № $i. $topic. Организация ООО «Ромашка». '
            'ИНН ${7707083893 + i}. Сумма ${(i + 1) * 100} рублей. '
            'Подписано сторонами в городе Москва. '
            'Реквизиты согласованы согласно приложению.';
        await db.upsertOcrDocument(
          path: '/docs/doc_$i.pdf',
          text: text,
          title: '$topic № $i',
          pageCount: 1,
          sha256: 'sha-$i',
        );
      }
      insertWatch.stop();
      expect(await db.select(db.ocrDocuments).get(), hasLength(1000));
      expect(insertWatch.elapsed, lessThan(const Duration(seconds: 60)));

      // Прогрев: компиляция SQL-плана FTS5.
      final warmup = await db.searchOcrDocuments('договор поставки');
      expect(warmup, hasLength(50));

      final searchWatch = Stopwatch()..start();
      final hits = await db.searchOcrDocuments('договор поставки');
      searchWatch.stop();
      expect(hits, hasLength(50));
      expect(hits.first.path, startsWith('/docs/doc_'));
      expect(
        searchWatch.elapsedMilliseconds,
        lessThan(500),
        reason:
            'поиск по 1000 документам занял ${searchWatch.elapsedMilliseconds} мс',
      );

      final common = await db.searchOcrDocuments('ромашка', limit: 100);
      expect(common, hasLength(100));
      final rare = await db.searchOcrDocuments('приказ 777');
      expect(rare, hasLength(1));
      expect(rare.single.path, '/docs/doc_777.pdf');
      await db.customStatement(
        "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
      );
    });
  });
}

/// Имена объектов схемы (без внутренних `sqlite_*` и теневых таблиц FTS5).
Future<Set<String>> _schemaObjects(AppDatabase db) async {
  final rows = await db
      .customSelect(
        "SELECT type, name FROM sqlite_master "
        "WHERE name NOT LIKE 'sqlite_%' AND name NOT LIKE 'ocr_fts_%' "
        'ORDER BY type, name',
      )
      .get();
  return rows.map((row) => '${row.data['type']}:${row.data['name']}').toSet();
}

Future<Set<String>> _tableColumns(AppDatabase db, String table) async {
  final rows = await db.customSelect('PRAGMA table_info($table)').get();
  return rows.map((row) => row.data['name']! as String).toSet();
}

String _keyPragma(String keyHex) =>
    'PRAGMA key = "x\'${keyHex.trim().toLowerCase()}\'"';

/// Тестовая БД со схемой v1 (как до Этапа 4) для проверки миграции v1→v2.
class _V1AppDatabase extends AppDatabase {
  _V1AppDatabase(super.e);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
    onCreate: (m) async {
      await m.createTable(settingsEntries);
      await m.createTable(pipelines);
      await m.createTable(compressionProfiles);
      await m.createTable(jobs);
      await m.createTable(jobLogs);
      await m.createTable(fileHashes);
      await m.createTable(watchFolders);
      await m.createTable(secureCards);
      await m.createTable(auditLogs);
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_jobs_status_priority ON jobs (status, priority)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_jobs_created_at ON jobs (created_at)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_job_logs_job_id ON job_logs (job_id)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_watch_folders_enabled ON watch_folders (enabled)',
      );
    },
  );
}
