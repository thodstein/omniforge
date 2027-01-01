import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../error/app_exception.dart';
import '../jobs/job_statistics.dart';
import '../logging/app_logger.dart';
import '../search/ocr_models.dart';
import '../search/ru_text_normalizer.dart';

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

/// Проиндексированный OCR-документ (или импортированный текст) с полным
/// текстом и нормализованной копией для FTS5 (`ocr_fts`, внешнее содержимое).
@DataClassName('OcrDocumentRow')
class OcrDocuments extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get path => text().unique()();
  TextColumn get sha256 => text().nullable()();
  TextColumn get title => text().nullable()();
  TextColumn get mime => text().nullable()();
  TextColumn get engine => text().nullable()();
  TextColumn get language => text().nullable()();
  IntColumn get pageCount => integer().withDefault(const Constant(0))();

  /// Полный распознанный текст (SQL-колонка `text`; имя `content` выбрано,
  /// чтобы не конфликтовать с методом `Table.text()` Drift).
  TextColumn get content => text().named('text')();

  /// Нормализованный текст ([RuTextNormalizer.normalizeIndex]) — колонка FTS5.
  TextColumn get textNorm => text()();

  /// Средняя уверенность OCR (0..1), если известна.
  RealColumn get confidence => real().nullable()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
}

/// Страницы OCR-документа.
@DataClassName('OcrPageRow')
class OcrPages extends Table {
  IntColumn get docId =>
      integer().references(OcrDocuments, #id, onDelete: KeyAction.cascade)();
  IntColumn get pageNo => integer()();
  IntColumn get width => integer()();
  IntColumn get height => integer()();

  /// Распознанный текст страницы (SQL-колонка `text`).
  TextColumn get content => text().named('text')();

  /// Нормализованный текст страницы (тот же нормализатор, что и у документа).
  TextColumn get textNorm => text()();
  RealColumn get confidence => real().nullable()();

  @override
  Set<Column<Object>> get primaryKey => <Column<Object>>{docId, pageNo};
}

/// Распознанные строки/блоки OCR с координатами.
@DataClassName('OcrBlockRow')
class OcrBlocks extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get docId =>
      integer().references(OcrDocuments, #id, onDelete: KeyAction.cascade)();
  IntColumn get pageNo => integer()();
  IntColumn get lineNo => integer()();
  RealColumn get x0 => real()();
  RealColumn get y0 => real()();
  RealColumn get x1 => real()();
  RealColumn get y1 => real()();

  /// Распознанный текст блока (SQL-колонка `text`).
  TextColumn get content => text().named('text')();
  RealColumn get score => real().withDefault(const Constant(0.0))();
}

/// Недавние входные файлы рабочей области (последние ~50, дедупликация по пути).
@DataClassName('RecentFile')
class RecentFileEntries extends Table {
  @override
  String get tableName => 'recent_files';

  IntColumn get id => integer().autoIncrement()();
  TextColumn get path => text().unique()();
  TextColumn get name => text()();
  IntColumn get sizeBytes => integer().withDefault(const Constant(0))();

  /// Ключ вида файла (`dashboard.kind.pdf`, `dashboard.kind.image`, ...).
  TextColumn get kind => text()();
  IntColumn get addedAt => integer()();
}

/// Извлечённые реквизиты документа.
@DataClassName('OcrEntityRow')
class OcrEntities extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get docId =>
      integer().references(OcrDocuments, #id, onDelete: KeyAction.cascade)();
  IntColumn get pageNo => integer().nullable()();

  /// Тип реквизита: `inn`, `ogrn`, `snils`, `kpp`, `bik`, `account`, `date`,
  /// `amount`, `contract`, `org`, `fio` и т.п.
  TextColumn get kind => text()();
  TextColumn get value => text()();
  TextColumn get normalized => text().nullable()();
  TextColumn get context => text().nullable()();
  RealColumn get confidence => real().nullable()();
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
    OcrDocuments,
    OcrPages,
    OcrBlocks,
    OcrEntities,
    RecentFileEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  int _jobLogWrites = 0;
  int _hashWrites = 0;
  int _auditWrites = 0;

  /// Версия схемы: 2 — таблицы OCR и внешний FTS5-индекс `ocr_fts`;
  /// 3 — таблица `recent_files` (недавние входные файлы рабочей области).
  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (details) async {
      // Внешние ключи (ON DELETE SET NULL / CASCADE) в SQLite выключены по умолчанию.
      await customStatement('PRAGMA foreign_keys = ON');
    },
    onCreate: (m) async {
      await m.createAll();
      await _createV1Indexes();
      await _createOcrIndexesAndFts();
      await _createRecentFileIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(ocrDocuments);
        await m.createTable(ocrPages);
        await m.createTable(ocrBlocks);
        await m.createTable(ocrEntities);
        await _createOcrIndexesAndFts();
      }
      if (from < 3) {
        await m.createTable(recentFileEntries);
        await _createRecentFileIndexes();
      }
    },
  );

  /// Индекс недавних файлов по времени добавления (идемпотентно).
  Future<void> _createRecentFileIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_recent_files_added_at '
      'ON recent_files (added_at)',
    );
  }

  Future<void> _createV1Indexes() async {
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
  }

  /// Индексы новых таблиц и внешний FTS5-индекс с триггерами синхронизации.
  ///
  /// Вызывается и при создании базы, и при миграции v1→v2; все операторы
  /// идемпотентны (`IF NOT EXISTS`). Строковые литералы SQL — только в
  /// одинарных кавычках (`SQLITE_DQS=0`).
  Future<void> _createOcrIndexesAndFts() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ocr_documents_sha256 ON ocr_documents (sha256)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ocr_blocks_doc_page ON ocr_blocks (doc_id, page_no)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ocr_entities_doc_kind ON ocr_entities (doc_id, kind)',
    );
    await customStatement('''
CREATE VIRTUAL TABLE IF NOT EXISTS ocr_fts USING fts5(
  text_norm,
  content='ocr_documents',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2',
  prefix='2 3'
)
''');
    await customStatement('''
CREATE TRIGGER IF NOT EXISTS ocr_documents_fts_ai AFTER INSERT ON ocr_documents
BEGIN
  INSERT INTO ocr_fts(rowid, text_norm) VALUES (new.id, new.text_norm);
END
''');
    await customStatement('''
CREATE TRIGGER IF NOT EXISTS ocr_documents_fts_ad AFTER DELETE ON ocr_documents
BEGIN
  INSERT INTO ocr_fts(ocr_fts, rowid, text_norm) VALUES ('delete', old.id, old.text_norm);
END
''');
    await customStatement('''
CREATE TRIGGER IF NOT EXISTS ocr_documents_fts_au AFTER UPDATE ON ocr_documents
BEGIN
  INSERT INTO ocr_fts(ocr_fts, rowid, text_norm) VALUES ('delete', old.id, old.text_norm);
  INSERT INTO ocr_fts(rowid, text_norm) VALUES (new.id, new.text_norm);
END
''');
  }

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

  /// Расширенная статистика по заданиям для экрана статистики очереди.
  ///
  /// Считается по строкам `jobs` без сырого SQL. Байты, длительность и
  /// скорость учитываются только для успешных (`done`) заданий; `savedBytes`
  /// — `max(0, totalBytesIn - totalBytesOut)`; средняя длительность — по
  /// успешным заданиям; средняя скорость — по успешным заданиям с
  /// положительной длительностью и ненулевым `bytesOut`.
  Future<JobStatistics> jobStatistics() async {
    final rows = await select(jobs).get();
    var queued = 0;
    var running = 0;
    var paused = 0;
    var done = 0;
    var failed = 0;
    var cancelled = 0;
    var bytesIn = 0;
    var bytesOut = 0;
    var durationMs = 0;
    var timedBytesOut = 0;
    var timedDurationMs = 0;
    int? lastCompletedAt;
    for (final row in rows) {
      switch (row.status) {
        case JobStatus.queued:
          queued++;
        case JobStatus.running:
          running++;
        case JobStatus.paused:
          paused++;
        case JobStatus.done:
          done++;
          bytesIn += row.bytesIn ?? 0;
          bytesOut += row.bytesOut ?? 0;
          var duration = row.durationMs;
          if ((duration == null || duration <= 0) && row.finishedAt != null) {
            duration = row.finishedAt! - row.createdAt;
          }
          if (duration != null && duration > 0) {
            durationMs += duration;
            final out = row.bytesOut ?? 0;
            if (out > 0) {
              timedBytesOut += out;
              timedDurationMs += duration;
            }
          }
          if (row.finishedAt != null &&
              (lastCompletedAt == null || row.finishedAt! > lastCompletedAt)) {
            lastCompletedAt = row.finishedAt;
          }
        case JobStatus.failed:
          failed++;
        case JobStatus.cancelled:
          cancelled++;
      }
    }
    return JobStatistics(
      total: rows.length,
      queued: queued,
      running: running,
      paused: paused,
      done: done,
      failed: failed,
      cancelled: cancelled,
      totalBytesIn: bytesIn,
      totalBytesOut: bytesOut,
      savedBytes: bytesIn > bytesOut ? bytesIn - bytesOut : 0,
      totalDurationMs: durationMs,
      averageDurationMs: done > 0 ? durationMs / done : 0,
      averageBytesPerSecond: timedDurationMs > 0
          ? timedBytesOut * 1000 / timedDurationMs
          : 0,
      lastCompletedAt: lastCompletedAt,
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
    _jobLogWrites++;
    if (_jobLogWrites % 200 == 0) {
      await trimJobLogs();
    }
  }

  /// Ограничивает таблицу журналов заданий последними [maxEntries] записями.
  Future<void> trimJobLogs({int maxEntries = 50000}) async {
    if (maxEntries < 1) return;
    await customStatement(
      'DELETE FROM job_logs WHERE id NOT IN '
      '(SELECT id FROM job_logs ORDER BY id DESC LIMIT $maxEntries)',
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

  /// Сохраняет пайплайн (вставка или обновление по [id]).
  ///
  /// При обновлении `createdAt` сохраняется, `updatedAt` обновляется; признак
  /// избранного не сбрасывается, если [isFavorite] не `true` (для управления
  /// избранным используйте [setPipelineFavorite]). [graphJson] сохраняется как
  /// есть. Пустые [id]/[name]/[graphJson] отклоняются.
  Future<void> savePipeline({
    required String id,
    required String name,
    String description = '',
    required String graphJson,
    bool isFavorite = false,
    int version = 1,
  }) async {
    final trimmedId = id.trim();
    if (trimmedId.isEmpty) {
      throw ArgumentError.value(
        id,
        'id',
        'Идентификатор пайплайна не может быть пустым',
      );
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(
        name,
        'name',
        'Название пайплайна не может быть пустым',
      );
    }
    if (graphJson.trim().isEmpty) {
      throw ArgumentError.value(
        graphJson,
        'graphJson',
        'Граф пайплайна не может быть пустым',
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = await pipelineById(trimmedId);
    await into(pipelines).insertOnConflictUpdate(
      PipelinesCompanion.insert(
        id: trimmedId,
        name: trimmedName,
        description: Value<String>(description),
        version: Value<int>(version),
        graphJson: graphJson,
        isFavorite: Value<bool>(
          existing?.isFavorite == true ? true : isFavorite,
        ),
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
      ),
    );
  }

  /// Возвращает пайплайн по [id] или `null`, если не найден.
  Future<Pipeline?> pipelineById(String id) {
    return (select(pipelines)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// Устанавливает или снимает признак избранного у пайплайна [id].
  Future<void> setPipelineFavorite(String id, bool favorite) async {
    await (update(pipelines)..where((t) => t.id.equals(id))).write(
      PipelinesCompanion(
        isFavorite: Value<bool>(favorite),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// Избранные пайплайны (сначала недавно обновлённые), не более [limit].
  Future<List<Pipeline>> favoritePipelines({int limit = 5}) {
    if (limit <= 0) return Future<List<Pipeline>>.value(const <Pipeline>[]);
    return (select(pipelines)
          ..where((t) => t.isFavorite.equals(true))
          ..orderBy(<OrderClauseGenerator<$PipelinesTable>>[
            (t) => OrderingTerm.desc(t.updatedAt),
          ])
          ..limit(limit))
        .get();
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
    _hashWrites++;
    if (_hashWrites % 100 == 0) {
      final rows = await customSelect('SELECT COUNT(*) AS c FROM file_hashes')
          .getSingle();
      final count = rows.data['c'] as int? ?? 0;
      if (count > 5200) {
        await pruneHashCache(maxEntries: 5000);
      }
    }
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

  /// Записывает dHash (16 hex-символов, как в `phash`) в кэш `file_hashes`.
  ///
  /// Возвращает число обновлённых записей (0, если файла ещё нет в кэше —
  /// сначала нужен [putCachedHash]). Формат hex проверяется до записи.
  Future<int> saveFileDHash({required String path, required String dHashHex}) {
    final normalized = dHashHex.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(normalized)) {
      throw ArgumentError.value(
        dHashHex,
        'dHashHex',
        'Ожидается 16 hex-символов dHash',
      );
    }
    return (update(fileHashes)..where((t) => t.path.equals(path))).write(
      FileHashesCompanion(
        phash: Value<String?>(normalized),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
      ),
    );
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
    _auditWrites++;
    if (_auditWrites % 100 == 0) {
      await pruneAuditLogs();
    }
  }

  /// Ограничивает журнал аудита последними [maxEntries] записями.
  Future<void> pruneAuditLogs({int maxEntries = 5000}) async {
    if (maxEntries < 1) return;
    await customStatement(
      'DELETE FROM audit_logs WHERE id NOT IN '
      '(SELECT id FROM audit_logs ORDER BY id DESC LIMIT $maxEntries)',
    );
  }

  Future<List<AuditLog>> recentAudit({int limit = 100}) {
    return (select(auditLogs)
          ..orderBy(<OrderClauseGenerator<$AuditLogsTable>>[
            (t) => OrderingTerm.desc(t.ts),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(limit))
        .get();
  }

  /* --------------------------------------------------------- OCR и поиск */

  /// Вставляет или обновляет OCR-документ (уникальность по [path]).
  ///
  /// Текст нормализуется [RuTextNormalizer.normalizeIndex] и сохраняется в
  /// `text_norm`; FTS5-индекс обновляется триггерами `ocr_documents_fts_*`.
  /// Дочерние страницы, блоки и реквизиты заменяются целиком в одной
  /// транзакции; при обновлении `createdAt` сохраняется, `updatedAt`
  /// обновляется. Возвращает идентификатор документа.
  Future<int> upsertOcrDocument({
    required String path,
    required String text,
    String? sha256,
    String? title,
    String? mime,
    String? engine,
    String? language,
    int pageCount = 0,
    double? confidence,
    List<OcrPageRecord> pages = const <OcrPageRecord>[],
    List<OcrBlockRecord> blocks = const <OcrBlockRecord>[],
    List<OcrEntityRecord> entities = const <OcrEntityRecord>[],
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final textNorm = RuTextNormalizer.normalizeIndex(text);
    return transaction(() async {
      final existing = await (select(
        ocrDocuments,
      )..where((t) => t.path.equals(path))).getSingleOrNull();
      final int docId;
      if (existing == null) {
        docId = await into(ocrDocuments).insert(
          OcrDocumentsCompanion.insert(
            path: path,
            sha256: Value<String?>(sha256),
            title: Value<String?>(title),
            mime: Value<String?>(mime),
            engine: Value<String?>(engine),
            language: Value<String?>(language),
            pageCount: Value<int>(pageCount),
            content: text,
            textNorm: textNorm,
            confidence: Value<double?>(confidence),
            createdAt: now,
            updatedAt: now,
          ),
        );
      } else {
        docId = existing.id;
        await (update(ocrDocuments)..where((t) => t.id.equals(docId))).write(
          OcrDocumentsCompanion(
            sha256: Value<String?>(sha256),
            title: Value<String?>(title),
            mime: Value<String?>(mime),
            engine: Value<String?>(engine),
            language: Value<String?>(language),
            pageCount: Value<int>(pageCount),
            content: Value<String>(text),
            textNorm: Value<String>(textNorm),
            confidence: Value<double?>(confidence),
            updatedAt: Value<int>(now),
          ),
        );
        await (delete(ocrPages)..where((t) => t.docId.equals(docId))).go();
        await (delete(ocrBlocks)..where((t) => t.docId.equals(docId))).go();
        await (delete(ocrEntities)..where((t) => t.docId.equals(docId))).go();
      }
      for (final page in pages) {
        await into(ocrPages).insert(
          OcrPagesCompanion.insert(
            docId: docId,
            pageNo: page.pageNo,
            width: page.width,
            height: page.height,
            content: page.text,
            textNorm: RuTextNormalizer.normalizeIndex(page.text),
            confidence: Value<double?>(page.confidence),
          ),
        );
      }
      for (final block in blocks) {
        await into(ocrBlocks).insert(
          OcrBlocksCompanion.insert(
            docId: docId,
            pageNo: block.pageNo,
            lineNo: block.lineNo,
            x0: block.x0,
            y0: block.y0,
            x1: block.x1,
            y1: block.y1,
            content: block.text,
            score: Value<double>(block.score),
          ),
        );
      }
      for (final entity in entities) {
        await into(ocrEntities).insert(
          OcrEntitiesCompanion.insert(
            docId: docId,
            pageNo: Value<int?>(entity.pageNo),
            kind: entity.kind,
            value: entity.value,
            normalized: Value<String?>(entity.normalized),
            context: Value<String?>(entity.context),
            confidence: Value<double?>(entity.confidence),
          ),
        );
      }
      return docId;
    });
  }

  /// Удаляет OCR-документ; страницы, блоки и реквизиты удаляются каскадно,
  /// запись FTS5 — триггером `ocr_documents_fts_ad`.
  Future<void> deleteOcrDocument(int id) async {
    await (delete(ocrDocuments)..where((t) => t.id.equals(id))).go();
  }

  /// Полнотекстовый поиск по OCR-документам (FTS5, `bm25`).
  ///
  /// Запрос санитизируется [RuTextNormalizer.buildFtsMatchQuery]; пустой или
  /// состоящий только из операторов/пунктуации запрос возвращает пустой
  /// список без выполнения `MATCH`. Фрагмент — `snippet(ocr_fts, 0, '[', ']',
  /// '…', 12)` по нормализованному тексту; сортировка — по `rank`
  /// (чем меньше, тем релевантнее).
  Future<List<OcrSearchHit>> searchOcrDocuments(
    String query, {
    int limit = 50,
  }) async {
    final match = RuTextNormalizer.buildFtsMatchQuery(query);
    if (match == null || limit <= 0) return const <OcrSearchHit>[];
    final rows = await customSelect(
      'SELECT d.id AS id, d.path AS path, d.title AS title, '
      "snippet(ocr_fts, 0, '[', ']', '…', 12) AS snippet, "
      'bm25(ocr_fts) AS rank '
      'FROM ocr_fts '
      'JOIN ocr_documents d ON d.id = ocr_fts.rowid '
      'WHERE ocr_fts MATCH ? '
      'ORDER BY rank '
      'LIMIT ?',
      variables: <Variable<Object>>[
        Variable<String>(match),
        Variable<int>(limit),
      ],
    ).get();
    return rows
        .map((row) {
          final title = row.data['title'];
          final snippet = row.data['snippet'];
          final rank = row.data['rank'];
          return OcrSearchHit(
            id: row.read<int>('id'),
            path: row.read<String>('path'),
            title: title is String ? title : null,
            snippet: snippet is String ? snippet : '',
            rank: rank is num ? rank.toDouble() : 0.0,
          );
        })
        .toList(growable: false);
  }

  /* --------------------------------------------------------- недавние файлы */

  /// Записывает входной файл в «недавние» (дедупликация по [path]).
  ///
  /// Повторная запись того же пути обновляет имя/размер/вид и `added_at`,
  /// поднимая запись в начало списка. История ограничена [maxEntries]
  /// последними записями (по умолчанию 50) — более старые удаляются.
  Future<void> recordRecentFile({
    required String path,
    required String name,
    int sizeBytes = 0,
    String kind = 'dashboard.kind.other',
    DateTime? addedAt,
    int maxEntries = 50,
  }) async {
    final trimmedPath = path.trim();
    if (trimmedPath.isEmpty) {
      throw ArgumentError.value(
        path,
        'path',
        'Путь недавнего файла не может быть пустым',
      );
    }
    final trimmedName = name.trim();
    final effectiveName = trimmedName.isEmpty
        ? _pathBasename(trimmedPath)
        : trimmedName;
    final trimmedKind = kind.trim();
    final effectiveKind = trimmedKind.isEmpty
        ? 'dashboard.kind.other'
        : trimmedKind;
    final safeSize = sizeBytes < 0 ? 0 : sizeBytes;
    final limit = maxEntries < 1 ? 1 : maxEntries;
    final timestamp = (addedAt ?? DateTime.now()).millisecondsSinceEpoch;
    await transaction(() async {
      await (delete(
        recentFileEntries,
      )..where((t) => t.path.equals(trimmedPath))).go();
      await into(recentFileEntries).insert(
        RecentFileEntriesCompanion.insert(
          path: trimmedPath,
          name: effectiveName,
          sizeBytes: Value<int>(safeSize),
          kind: effectiveKind,
          addedAt: timestamp,
        ),
      );
      await customStatement(
        'DELETE FROM recent_files WHERE id NOT IN '
        '(SELECT id FROM recent_files '
        'ORDER BY added_at DESC, id DESC LIMIT ?)',
        <Object?>[limit],
      );
    });
  }

  /// Последние входные файлы (сначала недавно добавленные), не более [limit].
  Future<List<RecentFile>> recentFiles({int limit = 20}) {
    if (limit <= 0) {
      return Future<List<RecentFile>>.value(const <RecentFile>[]);
    }
    return (select(recentFileEntries)
          ..orderBy(<OrderClauseGenerator<$RecentFileEntriesTable>>[
            (t) => OrderingTerm.desc(t.addedAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(limit))
        .get();
  }

  /// Удаляет файл [path] из недавних; возвращает число удалённых записей.
  Future<int> removeRecentFile(String path) {
    return (delete(
      recentFileEntries,
    )..where((t) => t.path.equals(path.trim()))).go();
  }

  /// Полностью очищает список недавних файлов.
  Future<int> clearRecentFiles() => delete(recentFileEntries).go();

  static String _pathBasename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    if (slash < 0) return normalized;
    final tail = normalized.substring(slash + 1);
    return tail.isEmpty ? normalized : tail;
  }

  /// Возвращает реквизиты документа [docId] (опционально только типа [kind]).
  Future<List<OcrEntityRecord>> listOcrEntities(
    int docId, {
    String? kind,
  }) async {
    final query = select(ocrEntities)
      ..where((t) {
        final byDoc = t.docId.equals(docId);
        return kind == null ? byDoc : byDoc & t.kind.equals(kind);
      })
      ..orderBy(<OrderClauseGenerator<$OcrEntitiesTable>>[
        (t) => OrderingTerm.asc(t.pageNo),
        (t) => OrderingTerm.asc(t.id),
      ]);
    final rows = await query.get();
    return rows
        .map(
          (row) => OcrEntityRecord(
            id: row.id,
            docId: row.docId,
            pageNo: row.pageNo,
            kind: row.kind,
            value: row.value,
            normalized: row.normalized,
            context: row.context,
            confidence: row.confidence,
          ),
        )
        .toList(growable: false);
  }
}
