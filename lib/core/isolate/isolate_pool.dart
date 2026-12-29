import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../error/app_exception.dart';
import '../process/cancellation.dart';
import 'cpu_executor.dart';
import 'isolate_tasks.dart';
import 'isolate_wire.dart';

export 'cpu_executor.dart';
export 'isolate_tasks.dart'
    show IsolateTaskHandler, IsolateTaskNames, OffloadTasks;
export 'isolate_wire.dart' show IsolateTaskException;

/// Выполнение фоновых задач в текущем изоляте (без изолятов-воркеров).
///
/// Используется как значение по умолчанию в `JobQueueService` (для
/// совместимости с widget/fake-async тестами и статическими зависимостями вроде
/// `PdfFonts`) и для сравнения результатов с реальным пулом.
class InlineCpuExecutor implements CpuExecutor {
  const InlineCpuExecutor({this.tasks});

  final Map<String, IsolateTaskHandler>? tasks;

  @override
  Future<R> run<R>(
    String task,
    Object? args, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final result = await executeIsolateTask(task, args, overrides: tasks);
    cancel?.throwIfCancelled();
    return result as R;
  }

  @override
  void dispose() {}
}

/// Переиспользуемый пул изолятов для CPU-тяжёлых чистых Dart-задач.
///
/// Воркеры создаются лениво (не более [maxWorkers]), переиспользуются после
/// выполнения задач и автоматически пересоздаются после отмены/аварийного
/// завершения. После [dispose] запуск новых задач завершается ошибкой
/// [StateError], а незавершённые задачи — [CancelledException].
class IsolatePool implements CpuExecutor {
  IsolatePool({
    int? maxWorkers,
    this.idleTimeout = const Duration(seconds: 30),
    Map<String, IsolateTaskHandler>? tasks,
    this.debugLabel = 'omniforge',
  }) : maxWorkers = maxWorkers ?? defaultWorkerCount,
       _taskOverrides = Map<String, IsolateTaskHandler>.unmodifiable(
         tasks ?? const <String, IsolateTaskHandler>{},
       ) {
    assert(this.maxWorkers > 0, 'maxWorkers должен быть положительным');
    assert(!idleTimeout.isNegative, 'idleTimeout не может быть отрицательным');
  }

  /// Разумный размер пула по умолчанию: min(max(1, ядра - 1), 4).
  static int get defaultWorkerCount {
    final cores = Platform.numberOfProcessors;
    final computed = cores <= 1 ? 1 : cores - 1;
    return computed > 4 ? 4 : computed;
  }

  final int maxWorkers;
  final Duration idleTimeout;
  final String debugLabel;
  final Map<String, IsolateTaskHandler> _taskOverrides;

  final List<_PendingTask> _queue = <_PendingTask>[];
  final Set<_WorkerHandle> _workers = <_WorkerHandle>{};
  final List<_WorkerHandle> _idleWorkers = <_WorkerHandle>[];
  bool _disposed = false;
  bool _dispatching = false;
  int _nextWorkerId = 1;
  int _nextTaskId = 1;

  bool get isDisposed => _disposed;

  /// Количество живых воркеров (включая запускающихся и занятых).
  int get workerCount => _workers.length;

  /// Количество простаивающих воркеров.
  int get idleWorkerCount => _idleWorkers.length;

  /// Количество задач, переданных воркерам (включая ожидание handshake).
  int get activeTaskCount {
    var count = 0;
    for (final worker in _workers) {
      if (worker.current != null) count++;
    }
    return count;
  }

  /// Количество задач в очереди ожидания.
  int get pendingTaskCount => _queue.length;

  @override
  Future<R> run<R>(String task, Object? args, {CancellationToken? cancel}) {
    if (_disposed) {
      return Future<R>.error(StateError('Пул изолятов остановлен.'));
    }
    if (cancel != null && cancel.isCancelled) {
      return Future<R>.error(
        CancelledException(cancel.reason ?? 'Операция отменена.'),
      );
    }
    final completer = Completer<R>();
    late final _PendingTask pending;
    pending = _PendingTask(
      id: _nextTaskId++,
      task: task,
      args: args,
      cancel: cancel,
      complete: (Object? value) {
        if (completer.isCompleted) return;
        try {
          completer.complete(value as R);
        } on Object catch (error, stack) {
          completer.completeError(error, stack);
        }
      },
      completeError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    if (cancel != null) {
      void onCancel() => _handleCancel(pending);
      pending.cancelListener = onCancel;
      cancel.onCancel(onCancel);
    }
    _queue.add(pending);
    _dispatch();
    return completer.future;
  }

  void _handleCancel(_PendingTask task) {
    if (task.done) return;
    final reason = task.cancel?.reason ?? 'Операция отменена.';
    if (_queue.remove(task)) {
      task.done = true;
      _detachCancel(task);
      task.completeError(CancelledException(reason), StackTrace.current);
      return;
    }
    _WorkerHandle? owner;
    for (final worker in _workers) {
      if (identical(worker.current, task)) {
        owner = worker;
        break;
      }
    }
    if (owner == null) return;
    task.done = true;
    _detachCancel(task);
    _discardWorker(owner);
    task.completeError(CancelledException(reason), StackTrace.current);
    _dispatch();
  }

  void _detachCancel(_PendingTask task) {
    final listener = task.cancelListener;
    if (listener == null) return;
    task.cancel?.removeOnCancel(listener);
    task.cancelListener = null;
  }

  void _dispatch() {
    if (_disposed || _dispatching) return;
    _dispatching = true;
    try {
      while (_queue.isNotEmpty) {
        if (_idleWorkers.isNotEmpty) {
          final worker = _idleWorkers.removeAt(0);
          _cancelIdleTimer(worker);
          _assignTask(worker, _queue.removeAt(0));
          continue;
        }
        if (_workers.length < maxWorkers) {
          final worker = _spawnWorker();
          _assignTask(worker, _queue.removeAt(0));
          continue;
        }
        break;
      }
    } finally {
      _dispatching = false;
    }
  }

  _WorkerHandle _spawnWorker() {
    final port = ReceivePort();
    final worker = _WorkerHandle(id: _nextWorkerId++, port: port);
    _workers.add(worker);
    port.listen((Object? message) => _onWorkerMessage(worker, message));
    unawaited(_startIsolate(worker));
    return worker;
  }

  Future<void> _startIsolate(_WorkerHandle worker) async {
    try {
      final isolate = await Isolate.spawn<_WorkerBootstrap>(
        _isolateWorkerMain,
        _WorkerBootstrap(
          replyPort: worker.port.sendPort,
          taskOverrides: _taskOverrides,
        ),
        errorsAreFatal: true,
        onError: worker.port.sendPort,
        onExit: worker.port.sendPort,
        debugName: '$debugLabel-worker-${worker.id}',
      );
      if (worker.disposed || _disposed) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      worker.isolate = isolate;
    } on Object catch (error, stack) {
      if (worker.disposed) return;
      _handleWorkerFailure(
        worker,
        EngineException('Не удалось запустить изолят-воркер: $error'),
        stack,
      );
    }
  }

  void _assignTask(_WorkerHandle worker, _PendingTask task) {
    if (worker.disposed || _disposed) return;
    _idleWorkers.remove(worker);
    _cancelIdleTimer(worker);
    worker.current = task;
    if (worker.sendPort != null) {
      _sendPending(worker, task);
    }
  }

  void _sendPending(_WorkerHandle worker, _PendingTask task) {
    final port = worker.sendPort;
    if (port == null) return;
    try {
      port.send(_TaskRequest(task.id, task.task, task.args));
    } on Object catch (error, stack) {
      _handleWorkerFailure(
        worker,
        EngineException(
          'Не удалось передать задачу «${task.task}» в изолят-воркер: $error',
        ),
        stack,
      );
    }
  }

  void _onWorkerMessage(_WorkerHandle worker, Object? message) {
    if (worker.disposed || !_workers.contains(worker)) return;
    if (message is SendPort) {
      worker.sendPort = message;
      final current = worker.current;
      if (current != null) {
        _sendPending(worker, current);
      } else {
        _markIdle(worker);
      }
      return;
    }
    if (message is _TaskReply) {
      final task = worker.current;
      if (task == null || task.id != message.id) return;
      worker.current = null;
      if (!task.done) {
        task.done = true;
        _detachCancel(task);
        final errorInfo = message.error;
        if (errorInfo == null) {
          task.complete(message.result);
        } else {
          final error = restoreIsolateError(task.task, errorInfo);
          task.completeError(error, restoreIsolateStackTrace(errorInfo));
        }
      }
      if (_disposed || worker.disposed) return;
      if (_queue.isNotEmpty) {
        _assignTask(worker, _queue.removeAt(0));
      } else {
        _markIdle(worker);
      }
      return;
    }
    if (message == null) {
      _handleWorkerFailure(
        worker,
        EngineException(
          worker.current == null
              ? 'Изолят-воркер завершился неожиданно.'
              : 'Изолят-воркер завершился неожиданно во время задачи '
                    '«${worker.current!.task}».',
        ),
        StackTrace.current,
      );
      return;
    }
    if (message is List && message.length == 2 && message.first is String) {
      final taskName = worker.current?.task ?? '?';
      final description = '${message[0]}';
      final rawStack = '${message[1]}';
      final stack = rawStack.trim().isEmpty
          ? StackTrace.current
          : StackTrace.fromString(rawStack);
      _handleWorkerFailure(
        worker,
        EngineException(
          'Фоновая задача «$taskName» завершилась аварийно: $description',
        ),
        stack,
      );
    }
  }

  void _markIdle(_WorkerHandle worker) {
    if (worker.disposed || _disposed) return;
    if (worker.current != null || worker.sendPort == null) return;
    if (_idleWorkers.contains(worker)) return;
    _idleWorkers.add(worker);
    worker.idleTimer = Timer(idleTimeout, () => _onIdleTimeout(worker));
  }

  void _cancelIdleTimer(_WorkerHandle worker) {
    final timer = worker.idleTimer;
    worker.idleTimer = null;
    timer?.cancel();
  }

  void _onIdleTimeout(_WorkerHandle worker) {
    worker.idleTimer = null;
    if (worker.disposed || _disposed) return;
    if (!_idleWorkers.remove(worker)) return;
    if (_queue.isNotEmpty) {
      _assignTask(worker, _queue.removeAt(0));
      return;
    }
    _discardWorker(worker);
  }

  void _handleWorkerFailure(
    _WorkerHandle worker,
    Object error,
    StackTrace stack,
  ) {
    if (worker.disposed) return;
    final task = worker.current;
    _discardWorker(worker);
    if (task != null && !task.done) {
      task.done = true;
      _detachCancel(task);
      task.completeError(error, stack);
    }
    if (!_disposed) _dispatch();
  }

  void _discardWorker(_WorkerHandle worker) {
    worker.disposed = true;
    _workers.remove(worker);
    _idleWorkers.remove(worker);
    _cancelIdleTimer(worker);
    worker.current = null;
    final isolate = worker.isolate;
    worker.isolate = null;
    if (isolate != null) {
      isolate.kill(priority: Isolate.immediate);
    }
    worker.port.close();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final queued = List<_PendingTask>.of(_queue);
    _queue.clear();
    for (final task in queued) {
      if (task.done) continue;
      task.done = true;
      _detachCancel(task);
      task.completeError(
        const CancelledException('Пул изолятов остановлен.'),
        StackTrace.current,
      );
    }
    final workers = List<_WorkerHandle>.of(_workers);
    for (final worker in workers) {
      final task = worker.current;
      _discardWorker(worker);
      if (task != null && !task.done) {
        task.done = true;
        _detachCancel(task);
        task.completeError(
          const CancelledException('Пул изолятов остановлен.'),
          StackTrace.current,
        );
      }
    }
  }
}

class _PendingTask {
  _PendingTask({
    required this.id,
    required this.task,
    required this.args,
    required this.complete,
    required this.completeError,
    this.cancel,
  });

  final int id;
  final String task;
  final Object? args;
  final void Function(Object? value) complete;
  final void Function(Object error, StackTrace stack) completeError;
  final CancellationToken? cancel;
  void Function()? cancelListener;
  bool done = false;
}

class _WorkerHandle {
  _WorkerHandle({required this.id, required this.port});

  final int id;
  final ReceivePort port;
  Isolate? isolate;
  SendPort? sendPort;
  _PendingTask? current;
  Timer? idleTimer;
  bool disposed = false;
}

class _WorkerBootstrap {
  const _WorkerBootstrap({
    required this.replyPort,
    required this.taskOverrides,
  });

  final SendPort replyPort;
  final Map<String, IsolateTaskHandler> taskOverrides;
}

class _TaskRequest {
  const _TaskRequest(this.id, this.task, this.args);

  final int id;
  final String task;
  final Object? args;
}

class _TaskReply {
  const _TaskReply.success(this.id, this.result) : error = null;

  const _TaskReply.failure(this.id, this.error) : result = null;

  final int id;
  final Object? result;
  final IsolateErrorInfo? error;
}

/// Точка входа изолят-воркера: handshake SendPort и последовательная обработка
/// задач с передачей результата/ошибки обратно.
Future<void> _isolateWorkerMain(_WorkerBootstrap init) async {
  final receivePort = ReceivePort();
  init.replyPort.send(receivePort.sendPort);
  try {
    await for (final message in receivePort) {
      if (message is! _TaskRequest) continue;
      _TaskReply reply;
      try {
        final result = await executeIsolateTask(
          message.task,
          message.args,
          overrides: init.taskOverrides,
        );
        reply = _TaskReply.success(message.id, result);
      } on Object catch (error, stack) {
        reply = _TaskReply.failure(
          message.id,
          serializeIsolateError(error, stack),
        );
      }
      try {
        init.replyPort.send(reply);
      } on Object catch (error, stack) {
        init.replyPort.send(
          _TaskReply.failure(
            message.id,
            serializeIsolateError(
              EngineException(
                'Не удалось отправить результат фоновой задачи: $error',
              ),
              stack,
            ),
          ),
        );
      }
    }
  } finally {
    receivePort.close();
  }
}
