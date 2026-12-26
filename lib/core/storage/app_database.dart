import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';

part 'app_database.g.dart';

/// Статусы задания в очереди.
abstract final class JobStatus {
  static const String queued = 'queued';
  static const String running = 'running';
  static const String paused = 'paused';
  static const String done = 'done';
  static const String failed = 'failed';
  static const String cancelled = 'cancelled';

  static const Set<String> finished = <String>{done, failed, cancelled};
}

/// Приоритеты очереди заданий.
abstract final class JobPriority {
  static const int high = 0;
  static const int normal = 100;
  static const int low = 200;
}

/// Агрегированная статистика заданий для экрана очереди.
class JobSummary {
  const JobSummary({
    required this.total,
    required this.done,
    required this.failed,
    required this.cancelled,
    required this.bytesIn,
    required this.bytesOut,
    required this.durationMs,
  });

  final int total;
  final int done;
  final int failed;
  final int cancelled;
  final int bytesIn;
  final int bytesOut;
  final int durationMs;

  int get savedBytes => bytesIn > bytesOut ? bytesIn - bytesOut : 0;

  double get savedPercent =>
      bytesIn > 0 ? (bytesIn - bytesOut) / bytesIn * 100.0 : 0.0;
}

@DataClassName('SettingEntry')
class SettingsEntries extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{key};
}

@DataClassName('Pipeline')
class Pipelines extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  IntColumn get version => integer().withDefault(const Constant(1))();
  TextColumn get graphJson => text()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

@DataClassName('CompressionProfile')
class CompressionProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();

  /// `pdf`, `image`, `video`, `audio`.
  TextColumn get kind => text()();
  TextColumn get paramsJson => text()();
  BoolColumn get isBuiltin => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

@DataClassName('Job')
class Jobs extends Table {
  TextColumn get id => text()();

  /// `ocr`, `pdf.merge`, `pdf.compress`, `image.compress`, `convert`, `transcribe` и т.д.
  TextColumn get kind => text()();
  TextColumn get pipelineId => text().nullable().references(
    Pipelines,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get status =>
      text().withDefault(const Constant(JobStatus.queued))();
  IntColumn get priority =>
      integer().withDefault(const Constant(JobPriority.normal))();
  RealColumn get progress => real().withDefault(const Constant(0.0))();
  TextColumn get stage => text().nullable()();
  TextColumn get inputJson => text()();
  TextColumn get outputJson => text().nullable()();
  TextColumn get error => text().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get startedAt => integer().nullable()();
  IntColumn get finishedAt => integer().nullable()();
  IntColumn get durationMs => integer().nullable()();
  IntColumn get bytesIn => integer().nullable()();
  IntColumn get bytesOut => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

@DataClassName('JobLog')
class JobLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get jobId =>
      text().references(Jobs, #id, onDelete: KeyAction.cascade)();
  TextColumn get level => text()();
  TextColumn get message => text()();
  IntColumn get createdAt => integer()();
}

@DataClassName('FileHash')
class FileHashes extends Table {
  TextColumn get path => text()();
  IntColumn get size => integer()();
  IntColumn get mtimeMs => integer()();
  TextColumn get sha256 => text()();
  TextColumn get phash => text().nullable()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{path};
}

@DataClassName('WatchFolder')
class WatchFolders extends Table {
  TextColumn get id => text()();
  TextColumn get sourceDir => text()();
  TextColumn get extensionFilter => text().withDefault(const Constant('*'))();
  TextColumn get pipelineId =>
      text().references(Pipelines, #id, onDelete: KeyAction.cascade)();
  TextColumn get destDir => text()();
  IntColumn get settleMs => integer().withDefault(const Constant(1500))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  IntColumn get lastEventAt => integer().nullable()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

@DataClassName('SecureCard')
class SecureCards extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get kind => text()();

  /// Зашифрованные поля карточки (AES-GCM, ключ из защищённого хранилища).
  BlobColumn get fieldsEnc => blob()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{id};
}

@DataClassName('AuditLog')
class AuditLogs extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Интерфейс вызова: `REST`, `CLI`, `INTENT`, `UI`.
  TextColumn get interfaceName => text().named('interface')();
  TextColumn get client => text().withDefault(const Constant(''))();
  TextColumn get operation => text()();
  TextColumn get paths => text().withDefault(const Constant(''))();
  TextColumn get status => text()();
  IntColumn get ts => integer()();
}

@DriftDatabase(
  tables: <Type>[
    SettingsEntries,
    Pipelines,
    CompressionProfiles,
    Jobs,
    JobLogs,
    FileHashes,
    WatchFolders,
    SecureCards,
    AuditLogs,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (details) async {
      // Внешние ключи (ON DELETE SET NULL / CASCADE) в SQLite выключены по умолчанию.
      await customStatement('PRAGMA foreign_keys = ON');
    },
    onCreate: (m) async {
      await m.createAll();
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

  /// Открывает зашифрованную (SQLCipher) базу данных в файле [file].
  ///
  /// Ключ передаётся в hex-виде (32 байта). Если SQLCipher недоступен,
  /// бросает [DatabaseEncryptionException] — работать без шифрования запрещено.
  static Future<AppDatabase> openEncrypted({
    required File file,
    required String keyHex,
    bool background = true,
  }) async {
    await file.parent.create(recursive: true);
    final pragma = _keyPragma(keyHex);
    final QueryExecutor executor;
    if (background) {
      executor = NativeDatabase.createInBackground(
        file,
        setup: (raw) => raw.execute(pragma),
      );
    } else {
      executor = NativeDatabase(file, setup: (raw) => raw.execute(pragma));
    }
    final database = AppDatabase(executor);
    try {
      final version = await database.cipherVersion();
      if (version == null || version.isEmpty) {
        await database.close();
        throw const DatabaseEncryptionException(
          'SQLCipher недоступен: база данных не может быть открыта без шифрования.',
        );
      }
      return database;
    } on DatabaseEncryptionException {
      rethrow;
    } on Object catch (error) {
      await database.close();
      throw DatabaseEncryptionException(
        'Не удалось открыть зашифрованную базу данных: $error',
        cause: error,
      );
    }
  }

  /// Открывает базу в памяти (тесты/изолированные сценарии).
  ///
  /// При [keyHex] применяется `PRAGMA key` (проверка SQLCipher — [cipherVersion]).
  static AppDatabase memory({String? keyHex}) {
    if (keyHex == null) {
      return AppDatabase(NativeDatabase.memory());
    }
    final pragma = _keyPragma(keyHex);
    return AppDatabase(
      NativeDatabase.memory(setup: (raw) => raw.execute(pragma)),
    );
  }

  static String _keyPragma(String keyHex) {
    final normalized = keyHex.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalized)) {
      throw ArgumentError('Ключ базы данных должен быть 64 hex-символами.');
    }
    return 'PRAGMA key = "x\'$normalized\'"';
  }

  /// Версия SQLCipher или `null`, если шифрование не активно.
  Future<String?> cipherVersion() async {
    try {
      final rows = await customSelect('PRAGMA cipher_version;').get();
      if (rows.isEmpty) return null;
      final value = rows.first.data.values.first;
      final text = value?.toString().trim() ?? '';
      return text.isEmpty ? null : text;
    } on Object catch (error) {
      AppLogger.warn('db', 'PRAGMA cipher_version недоступен: $error');
      return null;
    }
  }

  /* ------------------------------------------------------------ settings */

  Future<String?> getSetting(String key) async {
    final row = await (select(
      settingsEntries,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setSetting(String key, String value) async {
    await into(settingsEntries).insertOnConflictUpdate(
      SettingsEntriesCompanion.insert(
        key: key,
        value: value,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<Map<String, String>> allSettings() async {
    final rows = await select(settingsEntries).get();
    return <String, String>{for (final row in rows) row.key: row.value};
  }

  /* --------------------------------------------------------------- jobs */

  Future<Job> enqueueJob({
    required String id,
    required String kind,
    required String inputJson,
    String? pipelineId,
    int priority = JobPriority.normal,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await into(jobs).insert(
      JobsCompanion.insert(
        id: id,
        kind: kind,
        pipelineId: Value<String?>(pipelineId),
        priority: Value<int>(priority),
        inputJson: inputJson,
        createdAt: now,
      ),
    );
    return (select(jobs)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> markJobRunning(String id) async {
    await (update(jobs)..where((t) => t.id.equals(id))).write(
      JobsCompanion(
        status: const Value<String>(JobStatus.running),
        startedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
        error: const Value<String?>(null),
      ),
    );
  }

  Future<void> updateJobProgress(
    String id, {
    required double progress,
    String? stage,
  }) async {
    await (update(jobs)..where((t) => t.id.equals(id))).write(
      JobsCompanion(
        progress: Value<double>(progress.clamp(0, 1).toDouble()),
        stage: Value<String?>(stage),
      ),
    );
  }

  Future<void> completeJob(
    String id, {
    String? outputJson,
    int? bytesIn,
    int? bytesOut,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final job = await jobById(id);
    await (update(jobs)..where((t) => t.id.equals(id))).write(
      JobsCompanion(
        status: const Value<String>(JobStatus.done),
        progress: const Value<double>(1),
        finishedAt: Value<int>(now),
        durationMs: Value<int?>(
          job?.startedAt == null ? null : now - job!.startedAt!,
        ),
        outputJson: Value<String?>(outputJson),
        bytesIn: Value<int?>(bytesIn),
        bytesOut: Value<int?>(bytesOut),
        stage: const Value<String?>(null),
      ),
    );
  }

  Future<void> failJob(String id, String error) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final job = await jobById(id);
    await (update(jobs)..where((t) => t.id.equals(id))).write(
      JobsCompanion(
        status: const Value<String>(JobStatus.failed),
        error: Value<String?>(error),
        finishedAt: Value<int>(now),
        durationMs: Value<int?>(
          job?.startedAt == null ? null : now - job!.startedAt!,
        ),
      ),
    );
  }

  Future<void> cancelJob(String id, {String? reason}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await (update(jobs)..where((t) => t.id.equals(id))).write(
      JobsCompanion(
        status: const Value<String>(JobStatus.cancelled),
        error: Value<String?>(reason ?? 'Отменено пользователем'),
        finishedAt: Value<int>(now),
      ),
    );
  }

  Future<Job?> jobById(String id) =>
      (select(jobs)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<List<Job>> recentJobs({int limit = 100}) {
    return (select(jobs)
          ..orderBy(<OrderClauseGenerator<$JobsTable>>[
            (t) => OrderingTerm.desc(t.createdAt),
          ])
          ..limit(limit))
        .get();
  }

  Stream<List<Job>> watchRecentJobs({int limit = 100}) {
    return (select(jobs)
          ..orderBy(<OrderClauseGenerator<$JobsTable>>[
            (t) => OrderingTerm.desc(t.createdAt),
          ])
          ..limit(limit))
        .watch();
  }

  /// Удаляет завершённые задания (done/failed/cancelled) вместе с их логами.
  Future<int> deleteFinishedJobs() {
    return (delete(
      jobs,
    )..where((t) => t.status.isIn(JobStatus.finished.toList()))).go();
  }

  /// При старте приложения: незавершённые задания прошлой сессии (running/queued/paused)
  /// помечаются как failed — их временные каталоги уже зачищены «холодным» sweepStale.
  Future<int> failInterruptedJobs([
    String reason = 'Прервано завершением приложения',
  ]) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return (update(jobs)..where(
          (t) => t.status.isIn(<String>[
            JobStatus.running,
            JobStatus.queued,
            JobStatus.paused,
          ]),
        ))
        .write(
          JobsCompanion(
            status: const Value<String>(JobStatus.failed),
            error: Value<String?>(reason),
            finishedAt: Value<int>(now),
          ),
        );
  }

  /// Сводная статистика по заданиям (для экрана очереди).
  Future<JobSummary> jobSummary() async {
    final rows = await select(jobs).get();
    var done = 0;
    var failed = 0;
    var cancelled = 0;
    var bytesIn = 0;
    var bytesOut = 0;
    var durationMs = 0;
    for (final row in rows) {
      switch (row.status) {
        case JobStatus.done:
          done++;
          bytesIn += row.bytesIn ?? 0;
          bytesOut += row.bytesOut ?? 0;
          durationMs += row.durationMs ?? 0;
        case JobStatus.failed:
          failed++;
        case JobStatus.cancelled:
          cancelled++;
      }
    }
    return JobSummary(
      total: rows.length,
      done: done,
      failed: failed,
      cancelled: cancelled,
      bytesIn: bytesIn,
      bytesOut: bytesOut,
      durationMs: durationMs,
    );
  }

  Future<void> addJobLog(String jobId, String level, String message) async {
    await into(jobLogs).insert(
      JobLogsCompanion.insert(
        jobId: jobId,
        level: level,
        message: message,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<List<JobLog>> jobLogsFor(String jobId) {
    return (select(jobLogs)
          ..where((t) => t.jobId.equals(jobId))
          ..orderBy(<OrderClauseGenerator<$JobLogsTable>>[
            (t) => OrderingTerm.asc(t.id),
          ]))
        .get();
  }

  /* ---------------------------------------------------------- pipelines */

  Future<void> upsertPipeline(PipelinesCompanion pipeline) async {
    await into(pipelines).insertOnConflictUpdate(pipeline);
  }

  Stream<List<Pipeline>> watchPipelines() {
    return (select(pipelines)..orderBy(<OrderClauseGenerator<$PipelinesTable>>[
          (t) => OrderingTerm.desc(t.isFavorite),
          (t) => OrderingTerm.asc(t.name),
        ]))
        .watch();
  }

  Future<List<Pipeline>> listPipelines() {
    return (select(pipelines)..orderBy(<OrderClauseGenerator<$PipelinesTable>>[
          (t) => OrderingTerm.desc(t.isFavorite),
          (t) => OrderingTerm.asc(t.name),
        ]))
        .get();
  }

  Future<int> deletePipeline(String id) {
    return (delete(pipelines)..where((t) => t.id.equals(id))).go();
  }

  /* -------------------------------------------------- compression profiles */

  Future<void> upsertCompressionProfile(
    CompressionProfilesCompanion profile,
  ) async {
    await into(compressionProfiles).insertOnConflictUpdate(profile);
  }

  Future<List<CompressionProfile>> listCompressionProfiles({String? kind}) {
    final query = select(compressionProfiles);
    if (kind != null) {
      query.where((t) => t.kind.equals(kind));
    }
    return (query..orderBy(<OrderClauseGenerator<$CompressionProfilesTable>>[
          (t) => OrderingTerm.asc(t.name),
        ]))
        .get();
  }

  /* -------------------------------------------------------- file hashes */

  Future<FileHash?> cachedHash(
    String path, {
    required int size,
    required int mtimeMs,
  }) async {
    final row = await (select(
      fileHashes,
    )..where((t) => t.path.equals(path))).getSingleOrNull();
    if (row == null) return null;
    if (row.size != size || row.mtimeMs != mtimeMs) return null;
    return row;
  }

  Future<void> putCachedHash({
    required String path,
    required int size,
    required int mtimeMs,
    required String sha256,
    String? phash,
  }) async {
    await into(fileHashes).insertOnConflictUpdate(
      FileHashesCompanion.insert(
        path: path,
        size: size,
        mtimeMs: mtimeMs,
        sha256: sha256,
        phash: Value<String?>(phash),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// Ограничивает LRU-кэш хешей [maxEntries] самыми свежими записями.
  Future<int> pruneHashCache({int maxEntries = 5000}) async {
    final rows =
        await (select(fileHashes)
              ..orderBy(<OrderClauseGenerator<$FileHashesTable>>[
                (t) => OrderingTerm.desc(t.updatedAt),
              ]))
            .get();
    if (rows.length <= maxEntries) return 0;
    final stale = rows.skip(maxEntries).map((row) => row.path).toList();
    await (delete(fileHashes)..where((t) => t.path.isIn(stale))).go();
    return stale.length;
  }

  /* -------------------------------------------------------- watch folders */

  Future<void> upsertWatchFolder(WatchFoldersCompanion folder) async {
    await into(watchFolders).insertOnConflictUpdate(folder);
  }

  Future<List<WatchFolder>> listWatchFolders() => select(watchFolders).get();

  Future<int> deleteWatchFolder(String id) {
    return (delete(watchFolders)..where((t) => t.id.equals(id))).go();
  }

  /* ------------------------------------------------------------ secure cards */

  Future<void> upsertSecureCard(SecureCardsCompanion card) async {
    await into(secureCards).insertOnConflictUpdate(card);
  }

  Future<List<SecureCard>> listSecureCards() => select(secureCards).get();

  Future<SecureCard?> secureCardById(String id) {
    return (select(
      secureCards,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<int> deleteSecureCard(String id) {
    return (delete(secureCards)..where((t) => t.id.equals(id))).go();
  }

  /* -------------------------------------------------------------- audit */

  Future<void> addAuditEntry({
    required String interfaceName,
    required String operation,
    String client = '',
    String paths = '',
    required String status,
  }) async {
    await into(auditLogs).insert(
      AuditLogsCompanion.insert(
        interfaceName: interfaceName,
        operation: operation,
        client: Value<String>(client),
        paths: Value<String>(paths),
        status: status,
        ts: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<List<AuditLog>> recentAudit({int limit = 100}) {
    return (select(auditLogs)
          ..orderBy(<OrderClauseGenerator<$AuditLogsTable>>[
            (t) => OrderingTerm.desc(t.ts),
          ])
          ..limit(limit))
        .get();
  }
}
