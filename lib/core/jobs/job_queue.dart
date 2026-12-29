import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../error/app_exception.dart';
import '../isolate/isolate_pool.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../process/temp_file_manager.dart';
import '../storage/app_database.dart';

export '../isolate/isolate_pool.dart'
    show
        CpuExecutor,
        CpuOffload,
        InlineCpuExecutor,
        IsolatePool,
        IsolateTaskException,
        IsolateTaskHandler,
        IsolateTaskNames,
        OffloadTasks;

/// Итог работы обработчика задания.
class JobOutcome {
  const JobOutcome({
    this.outputs = const <String>[],
    this.outputJson,
    this.bytesIn,
    this.bytesOut,
    this.metrics = const <String, Object?>{},
  });

  final List<String> outputs;
  final String? outputJson;
  final int? bytesIn;
  final int? bytesOut;
  final Map<String, Object?> metrics;
}

/// Описание задания для постановки в очередь.
class JobRequest {
  const JobRequest({
    required this.kind,
    required this.input,
    this.pipelineId,
    this.priority = JobPriority.normal,
    this.id,
  });

  final String kind;
  final Map<String, Object?> input;
  final String? pipelineId;
  final int priority;
  final String? id;
}

/// Контекст выполнения задания, передаваемый обработчику.
class JobRunContext {
  JobRunContext({
    required this.jobId,
    required this.kind,
    required this.input,
    required this.workspace,
    required this.cancel,
    required this.database,
    required this.tempFileManager,
    required this.onProgress,
    required this.onLog,
    this.pipelineId,
    this.offload = const InlineCpuExecutor(),
  });

  final String jobId;
  final String kind;
  final Map<String, Object?> input;
  final JobWorkspace workspace;
  final CancellationToken cancel;
  final AppDatabase database;
  final TempFileManager tempFileManager;
  final void Function(double fraction, {String? stage}) onProgress;
  final void Function(String level, String message) onLog;

  /// Исполнитель CPU-тяжёлых чистых подзадач (пул изолятов в production,
  /// inline в тестах/при отсутствии пула).
  final CpuExecutor offload;

  /// Идентификатор пайплайна, если задание запущено в его составе.
  final String? pipelineId;

  /// Выполняет фоновую задачу [task] через [offload].
  ///
  /// По умолчанию передаётся токен отмены задания: при отмене задача пула
  /// прерывается и воркер пересоздаётся.
  Future<R> offloadTask<R>(
    String task,
    Object? args, {
    CancellationToken? cancel,
  }) {
    return offload.run<R>(task, args, cancel: cancel ?? this.cancel);
  }

  String? get sourcePath {
    final raw = input['source'];
    if (raw == null) return null;
    final value = raw.toString().trim();
    return value.isEmpty ? null : value;
  }

  String? stringOption(String key) {
    final raw = input[key];
    if (raw == null) return null;
    final value = raw.toString().trim();
    return value.isEmpty ? null : value;
  }

  int? intOption(String key) {
    final raw = input[key];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse('${raw ?? ''}');
  }

  bool boolOption(String key, {bool fallback = false}) {
    final raw = input[key];
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final text = '${raw ?? ''}'.trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
    return fallback;
  }

  /// Сообщает прогресс (0..1) — запись в БД троттлится (~150 мс).
  void progress(double fraction, {String? stage}) =>
      onProgress(fraction, stage: stage);

  void log(String level, String message) => onLog(level, message);
}

typedef JobHandler = Future<JobOutcome> Function(JobRunContext context);

class _QueuedJob {
  _QueuedJob(this.id, this.request, this.sequence);

  final String id;
  final JobRequest request;
  final int sequence;
}

class _RunningJob {
  _RunningJob(this.id, this.token);

  final String id;
  final CancellationToken token;
}

/// Многопоточная очередь заданий OmniForge (пул воркеров, приоритеты, пауза, отмена,
/// изоляция сбоев и гарантированная зачистка `.omniforge/temp/<jobId>`).
///
/// Задания хранятся в Drift (`jobs`), выполняются вне UI-изолята (асинхронно: дочерние
/// процессы — через ProcessRunner, файловые операции — через IO). Ошибка одного задания
/// не прерывает остальные: оно помечается `failed` с текстом ошибки и журналом.
class JobQueueService extends ChangeNotifier {
  JobQueueService({
    required this.database,
    required this.tempFileManager,
    int? maxConcurrent,
    this.uuid = const Uuid(),
    CpuExecutor? cpuExecutor,
  }) : maxConcurrent =
           maxConcurrent ?? math.max(1, Platform.numberOfProcessors - 1),
       cpuExecutor = cpuExecutor ?? const InlineCpuExecutor();

  final AppDatabase database;
  final TempFileManager tempFileManager;

  /// Исполнитель фоновых CPU-задач для обработчиков (`context.offloadTask`).
  ///
  /// Владелец — очередь: [dispose] освобождает исполнителя.
  final CpuExecutor cpuExecutor;

  /// Число одновременно выполняемых заданий (по умолчанию N = Threads_Count - 1).
  final int maxConcurrent;
  final Uuid uuid;

  final Map<String, JobHandler> _handlers = <String, JobHandler>{};
  final List<_QueuedJob> _pending = <_QueuedJob>[];
  final Map<String, _RunningJob> _running = <String, _RunningJob>{};
  bool _paused = false;
  bool _disposed = false;
  int _sequence = 0;
  final StreamController<Job> _terminalController =
      StreamController<Job>.broadcast();

  bool get isPaused => _paused;
  int get pendingCount => _pending.length;
  int get runningCount => _running.length;
  bool get isBusy => _pending.isNotEmpty || _running.isNotEmpty;
  Set<String> get runningJobIds => Set<String>.unmodifiable(_running.keys);
  List<String> get pendingJobIds =>
      _pending.map((job) => job.id).toList(growable: false);

  /// Поток заданий, достигших терминального статуса (`done`/`failed`/
  /// `cancelled`). Используется локальными webhooks и интеграциями.
  Stream<Job> get terminalJobs => _terminalController.stream;

  void _emitTerminal(String jobId) {
    if (_disposed || _terminalController.isClosed) return;
    unawaited(() async {
      try {
        final job = await database.jobById(jobId);
        if (job == null || _disposed || _terminalController.isClosed) return;
        _terminalController.add(job);
      } on Object catch (error) {
        AppLogger.debug(
          'jobs',
          'Не удалось прочитать завершённое задание $jobId: '
              '${error.runtimeType}',
        );
      }
    }());
  }

  void registerHandler(String kind, JobHandler handler) {
    _handlers[kind] = handler;
  }

  /// Выполняет зарегистрированный обработчик [kind] вне очереди (inline).
  ///
  /// Используется исполнителем пайплайнов для промежуточных шагов: создаётся
  /// отдельный временный workspace `inline_<uuid>` в [tempFileManager], который
  /// затирается в `finally` (включая случай ошибки или отмены). Прогресс и
  /// журнал транслируются в [onProgress]/[onLog]. Запись в таблице `jobs` **не**
  /// создаётся, чтобы не засорять историю и статистику, а воркеры очереди не
  /// задействуются (ожидающие задания не блокируются). Ошибки обработчика и
  /// [CancelledException] пробрасываются вызывающему.
  Future<JobOutcome> runInline(
    String kind,
    Map<String, Object?> input, {
    required CancellationToken cancel,
    void Function(double fraction, {String? stage})? onProgress,
    void Function(String level, String message)? onLog,
    String? pipelineId,
  }) async {
    final handler = _handlers[kind];
    if (handler == null) {
      throw EngineException(
        'Для задания «$kind» не зарегистрирован обработчик.',
      );
    }
    final inlineId = 'inline_${uuid.v4()}';
    final workspace = await tempFileManager.createJob(inlineId);
    try {
      cancel.throwIfCancelled();
      final context = JobRunContext(
        jobId: inlineId,
        kind: kind,
        input: input,
        workspace: workspace,
        cancel: cancel,
        database: database,
        tempFileManager: tempFileManager,
        pipelineId: pipelineId,
        offload: cpuExecutor,
        onProgress: (fraction, {stage}) {
          final clamped = fraction.isFinite
              ? fraction.clamp(0.0, 1.0).toDouble()
              : 0.0;
          onProgress?.call(clamped, stage: stage);
        },
        onLog: (level, message) => onLog?.call(level, message),
      );
      final outcome = await handler(context);
      cancel.throwIfCancelled();
      return outcome;
    } finally {
      try {
        await tempFileManager.wipeJob(workspace);
      } on Object catch (error) {
        AppLogger.warn(
          'jobs',
          'Не удалось зачистить temp inline-задания $inlineId: $error',
        );
      }
    }
  }

  /// Помечает задания, прерванные завершением прошлого запуска, как failed.
  Future<int> recoverInterrupted() async {
    try {
      final recovered = await database.failInterruptedJobs();
      // Плановая ротация/ограничение журналов и LRU-кэша при холодном старте.
      await database.trimJobLogs();
      await database.pruneAuditLogs();
      final hashCount = await database
          .customSelect('SELECT COUNT(*) AS c FROM file_hashes')
          .getSingle();
      if ((hashCount.data['c'] as int? ?? 0) > 5000) {
        await database.pruneHashCache(maxEntries: 5000);
      }
      return recovered;
    } on Object catch (error) {
      AppLogger.warn(
        'jobs',
        'Не удалось восстановить прерванные задания: $error',
      );
      return 0;
    }
  }

  /// Ставит задание в очередь и дожидается только записи в БД (не выполнения).
  Future<String> enqueue(JobRequest request) async {
    if (!_handlers.containsKey(request.kind)) {
      throw EngineException(
        'Для задания «${request.kind}» не зарегистрирован обработчик.',
      );
    }
    final id = request.id?.trim().isNotEmpty == true
        ? request.id!.trim()
        : 'job_${uuid.v4()}';
    await database.enqueueJob(
      id: id,
      kind: request.kind,
      inputJson: jsonEncode(request.input),
      pipelineId: request.pipelineId,
      priority: request.priority,
    );
    _pending.add(_QueuedJob(id, request, _sequence++));
    _sortPending();
    notifyListeners();
    _pump();
    return id;
  }

  void _sortPending() {
    _pending.sort((a, b) {
      final byPriority = a.request.priority.compareTo(b.request.priority);
      if (byPriority != 0) return byPriority;
      return a.sequence.compareTo(b.sequence);
    });
  }

  void pause() {
    if (_paused) return;
    _paused = true;
    notifyListeners();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    notifyListeners();
    _pump();
  }

  void togglePause() => _paused ? resume() : pause();

  /// Отменяет задание: ожидающее — сразу, выполняющееся — через CancellationToken.
  Future<void> cancel(String jobId) async {
    final queuedIndex = _pending.indexWhere((job) => job.id == jobId);
    if (queuedIndex >= 0) {
      _pending.removeAt(queuedIndex);
      try {
        await database.cancelJob(jobId, reason: 'Отменено до запуска');
        _emitTerminal(jobId);
      } on Object catch (error) {
        AppLogger.warn('jobs', 'Не удалось отметить отмену $jobId: $error');
      }
      notifyListeners();
      return;
    }
    final running = _running[jobId];
    if (running != null) {
      running.token.cancel('Отменено пользователем');
      notifyListeners();
    }
  }

  void _pump() {
    if (_disposed || _paused) return;
    while (_running.length < maxConcurrent && _pending.isNotEmpty) {
      final job = _pending.removeAt(0);
      final token = CancellationToken();
      _running[job.id] = _RunningJob(job.id, token);
      notifyListeners();
      unawaited(_run(job, token));
    }
  }

  Future<void> _run(_QueuedJob job, CancellationToken token) async {
    JobWorkspace? workspace;
    var finalized = false;

    Future<void> wipeWorkspace() async {
      final current = workspace;
      if (current == null) return;
      workspace = null;
      try {
        await tempFileManager.wipeJob(current);
      } on Object catch (error) {
        AppLogger.warn(
          'jobs',
          'Не удалось зачистить temp задания ${job.id}: $error',
        );
      }
    }

    Future<void> finalize(
      Future<void> Function() action,
      String logMessage,
    ) async {
      if (finalized) return;
      finalized = true;
      try {
        await action();
      } on Object catch (error) {
        AppLogger.warn('jobs', '$logMessage (${job.id}): $error');
      }
    }

    try {
      try {
        await database.markJobRunning(job.id);
      } on Object catch (error) {
        AppLogger.warn(
          'jobs',
          'Не удалось отметить задание выполняющимся (${job.id}): $error',
        );
      }
      try {
        await database.addJobLog(job.id, 'info', 'Задание запущено');
      } on Object catch (error) {
        AppLogger.debug('jobs', 'log: $error');
      }
      final jobWorkspace = await tempFileManager.createJob(job.id);
      workspace = jobWorkspace;

      DateTime? lastProgressAt;
      double? lastPercent;
      String? lastStage;

      void reportProgress(double fraction, {String? stage}) {
        final now = DateTime.now();
        final pct = fraction.isFinite
            ? fraction.clamp(0.0, 1.0).toDouble()
            : 0.0;
        final changedEnough =
            lastPercent == null ||
            (pct - lastPercent!).abs() >= 0.01 ||
            lastStage != stage;
        if (!changedEnough &&
            lastProgressAt != null &&
            now.difference(lastProgressAt!) <
                const Duration(milliseconds: 150)) {
          return;
        }
        lastProgressAt = now;
        lastPercent = pct;
        lastStage = stage;
        unawaited(
          database
              .updateJobProgress(job.id, progress: pct, stage: stage)
              .catchError((Object error) {
                AppLogger.debug('jobs', 'progress: $error');
              }),
        );
      }

      void reportLog(String level, String message) {
        unawaited(
          database.addJobLog(job.id, level, message).catchError((Object error) {
            AppLogger.debug('jobs', 'log: $error');
          }),
        );
      }

      final handler = _handlers[job.request.kind];
      if (handler == null) {
        throw EngineException(
          'Обработчик «${job.request.kind}» не зарегистрирован.',
        );
      }
      final context = JobRunContext(
        jobId: job.id,
        kind: job.request.kind,
        input: job.request.input,
        workspace: jobWorkspace,
        cancel: token,
        database: database,
        tempFileManager: tempFileManager,
        onProgress: reportProgress,
        onLog: reportLog,
        pipelineId: job.request.pipelineId,
        offload: cpuExecutor,
      );
      token.throwIfCancelled();
      final outcome = await handler(context);

      if (token.isCancelled) {
        await wipeWorkspace();
        await finalize(
          () => database.cancelJob(
            job.id,
            reason: token.reason ?? 'Отменено пользователем',
          ),
          'Не удалось отметить отмену',
        );
        _emitTerminal(job.id);
        return;
      }
      await wipeWorkspace();
      // Отмена могла прийти уже во время затирания временного каталога —
      // не помечаем задание успешным после отмены.
      if (token.isCancelled) {
        await finalize(
          () => database.cancelJob(
            job.id,
            reason: token.reason ?? 'Отменено пользователем',
          ),
          'Не удалось отметить отмену',
        );
        _emitTerminal(job.id);
        return;
      }
      final outputJson =
          outcome.outputJson ??
          jsonEncode(<String, Object?>{
            'outputs': outcome.outputs,
            if (outcome.metrics.isNotEmpty) 'metrics': outcome.metrics,
          });
      await finalize(
        () => database.completeJob(
          job.id,
          outputJson: outputJson,
          bytesIn: outcome.bytesIn,
          bytesOut: outcome.bytesOut,
        ),
        'Не удалось завершить задание',
      );
      try {
        await database.addJobLog(
          job.id,
          'info',
          outcome.outputs.isEmpty
              ? 'Задание завершено'
              : 'Готово: ${outcome.outputs.join(', ')}',
        );
      } on Object catch (error) {
        AppLogger.debug('jobs', 'log: $error');
      }
      _emitTerminal(job.id);
    } on CancelledException catch (error) {
      await wipeWorkspace();
      await finalize(
        () => database.cancelJob(job.id, reason: token.reason ?? error.message),
        'Не удалось отметить отмену',
      );
      _emitTerminal(job.id);
    } on Object catch (error) {
      AppLogger.error(
        'jobs',
        'Задание ${job.id} завершилось ошибкой',
        error: error,
      );
      await wipeWorkspace();
      final message = error is AppException ? error.message : '$error';
      await finalize(
        () => token.isCancelled
            ? database.cancelJob(
                job.id,
                reason: token.reason ?? 'Отменено пользователем',
              )
            : database.failJob(job.id, message),
        'Не удалось записать ошибку задания',
      );
      if (!token.isCancelled) {
        try {
          await database.addJobLog(job.id, 'error', message);
        } on Object catch (logError) {
          AppLogger.debug('jobs', 'log: $logError');
        }
      }
      _emitTerminal(job.id);
    } finally {
      await wipeWorkspace();
      _running.remove(job.id);
      if (!_disposed) {
        notifyListeners();
        _pump();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final running in _running.values) {
      running.token.cancel('Приложение закрывается');
    }
    _pending.clear();
    cpuExecutor.dispose();
    unawaited(_terminalController.close());
    super.dispose();
  }
}
