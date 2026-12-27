import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import 'cancellation.dart';

/// Извлекает процент выполнения (0..100) из строки вывода процесса.
typedef ProgressParser = double? Function(String line);

/// Описание запуска внешнего процесса.
class ProcessRequest {
  const ProcessRequest({
    required this.executable,
    this.arguments = const <String>[],
    this.workingDirectory,
    this.environment,
    this.timeout = const Duration(minutes: 10),
    this.progressParser,
    this.onLine,
    this.maxOutputBytes = 4 * 1024 * 1024,
    this.stdoutFile,
    this.maxStdoutFileBytes = 64 * 1024 * 1024,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;
  final Duration timeout;
  final ProgressParser? progressParser;

  /// Колбэк для каждой строки stdout/stderr в реальном времени.
  final void Function(String stream, String line)? onLine;
  final int maxOutputBytes;

  /// Если задан — бинарный stdout пишется в этот файл (для вложений/ресурсов),
  /// а [ProcessResult.stdout] остаётся пустым. Лимит — [maxStdoutFileBytes].
  final File? stdoutFile;
  final int maxStdoutFileBytes;
}

/// Результат завершённого процесса.
class ProcessResult {
  const ProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.duration,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final Duration duration;

  bool get success => exitCode == 0;
}

/// Запущенный процесс с потоком прогресса и возможностью отмены.
class ProcessExecution {
  ProcessExecution({
    required this.pid,
    required this.progress,
    required this.result,
    required this.cancel,
  });

  /// Идентификатор процесса ОС.
  final int pid;

  /// Поток процентов выполнения (0..100), извлечённых [ProcessRequest.progressParser].
  final Stream<double> progress;

  /// Итог выполнения; завершается ошибкой [CancelledException] / [ProcessTimeoutException].
  final Future<ProcessResult> result;

  /// Отменяет процесс (убивает дерево процессов).
  final Future<void> Function() cancel;
}

/// Запуск внешних sidecar-процессов с неблокирующим чтением stdout/stderr,
/// парсингом прогресса, таймаутом и гарантированным убийством дерева процессов.
///
/// Никогда не использует shell-конкатенацию: аргументы передаются списком.
class ProcessRunner {
  const ProcessRunner();

  /// Запускает процесс и сразу возвращает управление с [ProcessExecution].
  Future<ProcessExecution> start(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final Process process;
    try {
      process = await Process.start(
        request.executable,
        request.arguments,
        workingDirectory: request.workingDirectory,
        environment: request.environment,
        runInShell: false,
      );
    } on ProcessException catch (error) {
      throw EngineException(
        'Не удалось запустить «${request.executable}»: ${error.message}',
        cause: error,
      );
    }

    final stopwatch = Stopwatch()..start();
    final progressController = StreamController<double>.broadcast();
    final resultCompleter = Completer<ProcessResult>();
    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    var stdoutSize = 0;
    var stderrSize = 0;
    var truncated = false;
    String? terminateReason;
    var terminating = false;
    Timer? timeoutTimer;

    void addChunk(StringBuffer buffer, String line, bool isStdout) {
      final size = utf8.encode(line).length + 1;
      if (isStdout) {
        if (stdoutSize + size > request.maxOutputBytes) {
          truncated = true;
          return;
        }
        stdoutSize += size;
      } else {
        if (stderrSize + size > request.maxOutputBytes) {
          truncated = true;
          return;
        }
        stderrSize += size;
      }
      buffer.writeln(line);
    }

    void handleLine(String line, bool isStdout) {
      addChunk(isStdout ? stdoutBuffer : stderrBuffer, line, isStdout);
      request.onLine?.call(isStdout ? 'stdout' : 'stderr', line);
      final parser = request.progressParser;
      if (parser != null && !progressController.isClosed) {
        final value = parser(line);
        if (value != null) {
          progressController.add(value.clamp(0, 100).toDouble());
        }
      }
    }

    Future<void> terminate(String reason) async {
      if (terminating) return;
      terminating = true;
      terminateReason = reason;
      await _killProcessTree(process);
    }

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final StreamSubscription<dynamic> stdoutSub;
    IOSink? stdoutFileSink;
    Future<void>? stdoutFileClose;
    var stdoutFileBytes = 0;
    final stdoutFileTarget = request.stdoutFile;
    if (stdoutFileTarget != null) {
      try {
        await stdoutFileTarget.parent.create(recursive: true);
        stdoutFileSink = stdoutFileTarget.openWrite();
      } on Object catch (error) {
        await terminate('cancel');
        await process.exitCode;
        throw EngineException(
          'Не удалось открыть файл вывода stdout «${stdoutFileTarget.path}»: '
          '$error',
          cause: error,
        );
      }
      final sink = stdoutFileSink;
      stdoutSub = process.stdout.listen(
        (chunk) {
          stdoutFileBytes += chunk.length;
          if (stdoutFileBytes > request.maxStdoutFileBytes) {
            truncated = true;
            unawaited(terminate('stdout_limit'));
            return;
          }
          sink.add(chunk);
        },
        onError: (Object _) {
          if (!stdoutDone.isCompleted) stdoutDone.complete();
        },
        onDone: () {
          stdoutFileClose = sink
              .flush()
              .then<void>((_) => sink.close())
              .catchError((Object _) {});
          stdoutFileClose!.whenComplete(() {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          });
        },
        cancelOnError: false,
      );
    } else {
      stdoutSub = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            (line) => handleLine(line, true),
            onError: (Object _) {
              if (!stdoutDone.isCompleted) stdoutDone.complete();
            },
            onDone: () {
              if (!stdoutDone.isCompleted) stdoutDone.complete();
            },
            cancelOnError: false,
          );
    }
    final stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) => handleLine(line, false),
          onError: (Object _) {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
          onDone: () {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
          cancelOnError: false,
        );

    void onCancel() {
      unawaited(terminate('cancel'));
    }

    cancel?.onCancel(onCancel);

    if (request.timeout > Duration.zero) {
      timeoutTimer = Timer(request.timeout, () {
        unawaited(terminate('timeout'));
      });
    }

    Future<void> finish() async {
      timeoutTimer?.cancel();
      cancel?.removeOnCancel(onCancel);
      await stdoutSub.cancel();
      await stderrSub.cancel();
      try {
        await stdoutFileClose?.timeout(const Duration(seconds: 5));
        await stdoutFileSink?.close();
      } on Object {
        // Файл вывода мог быть уже закрыт/удалён.
      }
      if (!progressController.isClosed) {
        await progressController.close();
      }
    }

    unawaited(() async {
      try {
        final exitCode = await process.exitCode;
        // Даём потокам дочитать оставшиеся байты после выхода процесса.
        await Future.wait<void>(<Future<void>>[
          stdoutDone.future,
          stderrDone.future,
        ]).timeout(const Duration(seconds: 5), onTimeout: () => const <void>[]);
        await finish();
        stopwatch.stop();
        final reason =
            terminateReason ?? (cancel?.isCancelled == true ? 'cancel' : null);
        if (reason == 'cancel') {
          resultCompleter.completeError(
            CancelledException(
              cancel?.reason ?? 'Операция отменена пользователем.',
            ),
          );
          return;
        }
        if (reason == 'timeout') {
          resultCompleter.completeError(
            ProcessTimeoutException(
              'Операция «${request.executable}» превысила таймаут ${request.timeout.inSeconds} с.',
            ),
          );
          return;
        }
        if (reason == 'stdout_limit') {
          resultCompleter.completeError(
            EngineException(
              'Вывод «${request.executable}» превысил лимит '
              '${request.maxStdoutFileBytes ~/ (1024 * 1024)} МиБ.',
            ),
          );
          return;
        }
        var stdoutText = stdoutBuffer.toString();
        var stderrText = stderrBuffer.toString();
        if (truncated) {
          stdoutText =
              '$stdoutText\n… вывод обрезан (лимит ${request.maxOutputBytes} байт)';
          stderrText = '$stderrText\n… вывод обрезан';
        }
        resultCompleter.complete(
          ProcessResult(
            exitCode: exitCode,
            stdout: stdoutText,
            stderr: stderrText,
            duration: stopwatch.elapsed,
          ),
        );
      } on Object catch (error, stackTrace) {
        await finish();
        if (!resultCompleter.isCompleted) {
          resultCompleter.completeError(error, stackTrace);
        }
      }
    }());

    return ProcessExecution(
      pid: process.pid,
      progress: progressController.stream,
      result: resultCompleter.future,
      cancel: () => terminate('cancel'),
    );
  }

  /// Запускает процесс и ожидает его завершения.
  Future<ProcessResult> run(
    ProcessRequest request, {
    CancellationToken? cancel,
  }) async {
    final execution = await start(request, cancel: cancel);
    return execution.result;
  }

  /// Запускает долгоживущий процесс (work-loop) и возвращает [ProcessSession].
  ///
  /// Сессия читает stdout/stderr построчно в UTF-8, позволяет писать строки в
  /// stdin и ждать строку по предикату с таймаутом. Обязательно закрывайте
  /// сессию через [ProcessSession.close] (или передавайте [CancellationToken]).
  Future<ProcessSession> openSession(
    ProcessSessionRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final Process process;
    try {
      process = await Process.start(
        request.executable,
        request.arguments,
        workingDirectory: request.workingDirectory,
        environment: request.environment,
        runInShell: false,
      );
    } on ProcessException catch (error) {
      throw EngineException(
        'Не удалось запустить «${request.executable}»: ${error.message}',
        cause: error,
      );
    }
    final session = ProcessSession._(process);
    session._start(cancel);
    return session;
  }
}

/// Убивает дерево процессов (Windows — `taskkill /F /T /PID`, затем сигнал).
Future<void> _killProcessTree(Process process) async {
  if (Platform.isWindows) {
    try {
      await Process.run('taskkill', <String>[
        '/F',
        '/T',
        '/PID',
        '${process.pid}',
      ], runInShell: false).timeout(const Duration(seconds: 5));
    } on Object catch (error) {
      AppLogger.warn('process', 'taskkill не сработал: $error');
    }
  }
  try {
    process.kill(ProcessSignal.sigkill);
  } on Object catch (error) {
    // Процесс мог уже завершиться — это нормально.
    AppLogger.debug('process', 'kill: $error');
  }
}

String _formatTimeout(Duration timeout) {
  if (timeout.inMilliseconds < 1000) {
    return '${timeout.inMilliseconds} мс';
  }
  final seconds = timeout.inMilliseconds / 1000;
  return '${seconds.toStringAsFixed(seconds == seconds.roundToDouble() ? 0 : 1)} с';
}

/// Описание запуска долгоживущего процесса (work-loop через stdin/stdout).
class ProcessSessionRequest {
  const ProcessSessionRequest({
    required this.executable,
    this.arguments = const <String>[],
    this.workingDirectory,
    this.environment,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;
}

class _SessionWaiter {
  _SessionWaiter({
    required this.predicate,
    required this.isStdout,
    required this.completer,
  });

  final bool Function(String line) predicate;
  final bool isStdout;
  final Completer<String> completer;
  Timer? timer;
}

/// Долгоживущий процесс с построчным чтением stdout/stderr (UTF-8), записью
/// строк в stdin, ожиданием ответа по предикату с таймаутом и гарантированным
/// убийством дерева процессов при закрытии/отмене/таймауте.
class ProcessSession {
  ProcessSession._(this._process);

  final Process _process;

  static const int _maxBufferedLines = 256;
  static const int _maxRecentLines = 128;

  final StreamController<String> _stdoutController =
      StreamController<String>.broadcast();
  final StreamController<String> _stderrController =
      StreamController<String>.broadcast();
  final Completer<int> _exitCompleter = Completer<int>();
  final Completer<void> _stdoutDone = Completer<void>();
  final Completer<void> _stderrDone = Completer<void>();
  final List<_SessionWaiter> _waiters = <_SessionWaiter>[];
  final List<String> _pendingStdout = <String>[];
  final List<String> _pendingStderr = <String>[];
  final List<String> _recentStdout = <String>[];
  final List<String> _recentStderr = <String>[];

  // Подписки создаются в _start и гарантированно отменяются в _closeImpl.
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _stdoutSub;
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _stderrSub;
  Future<void>? _closeFuture;
  CancellationToken? _cancelToken;
  void Function()? _cancelHandler;
  bool _closed = false;
  bool _exited = false;
  int? _exitCode;

  /// Идентификатор процесса ОС.
  int get pid => _process.pid;

  /// Процесс запущен и сессия ещё не закрыта.
  bool get isRunning => !_closed && !_exited;

  bool get isClosed => _closed;

  /// Код выхода процесса, если он уже завершился.
  int? get lastExitCode => _exitCode;

  /// Завершается кодом выхода процесса (или `-1`, если сессия закрыта до выхода).
  Future<int> get exitCode => _exitCompleter.future;

  /// Поток строк stdout (для диагностики/логирования).
  Stream<String> get stdoutLines => _stdoutController.stream;

  /// Поток строк stderr (для диагностики/логирования).
  Stream<String> get stderrLines => _stderrController.stream;

  /// Последние полученные строки stdout (кольцевой буфер).
  List<String> get recentStdout => List<String>.unmodifiable(_recentStdout);

  /// Последние полученные строки stderr (кольцевой буфер).
  List<String> get recentStderr => List<String>.unmodifiable(_recentStderr);

  void _start(CancellationToken? cancelToken) {
    _cancelToken = cancelToken;
    _stdoutSub = _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) => _onLine(line, isStdout: true),
          onError: (Object _) => _completeDone(_stdoutDone),
          onDone: () => _completeDone(_stdoutDone),
          cancelOnError: false,
        );
    _stderrSub = _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) => _onLine(line, isStdout: false),
          onError: (Object _) => _completeDone(_stderrDone),
          onDone: () => _completeDone(_stderrDone),
          cancelOnError: false,
        );
    if (cancelToken != null) {
      void handler() {
        _failWaiters(
          CancelledException(
            cancelToken.reason ?? 'Операция отменена пользователем.',
          ),
        );
        unawaited(close());
      }

      _cancelHandler = handler;
      cancelToken.onCancel(handler);
    }
    unawaited(_watchExit());
  }

  Future<void> _watchExit() async {
    final code = await _process.exitCode;
    await Future.wait<void>(<Future<void>>[
      _stdoutDone.future,
      _stderrDone.future,
    ]).timeout(const Duration(seconds: 3), onTimeout: () => const <void>[]);
    _exitCode = code;
    _exited = true;
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
    if (!_closed && _waiters.isNotEmpty) {
      final tail = _recentStderr.isEmpty ? '' : _recentStderr.last.trim();
      _failWaiters(
        EngineException(
          'Процесс завершился с кодом $code${tail.isEmpty ? '' : ': $tail'}.',
          exitCode: code,
        ),
      );
    }
  }

  void _completeDone(Completer<void> completer) {
    if (!completer.isCompleted) completer.complete();
  }

  void _onLine(String line, {required bool isStdout}) {
    if (_closed) return;
    final recent = isStdout ? _recentStdout : _recentStderr;
    recent.add(line);
    if (recent.length > _maxRecentLines) recent.removeAt(0);
    if (isStdout) {
      if (!_stdoutController.isClosed) _stdoutController.add(line);
    } else {
      if (!_stderrController.isClosed) _stderrController.add(line);
    }
    for (final waiter in List<_SessionWaiter>.of(_waiters)) {
      if (waiter.isStdout == isStdout && waiter.predicate(line)) {
        _waiters.remove(waiter);
        waiter.timer?.cancel();
        if (!waiter.completer.isCompleted) {
          waiter.completer.complete(line);
        }
        return;
      }
    }
    final pending = isStdout ? _pendingStdout : _pendingStderr;
    pending.add(line);
    if (pending.length > _maxBufferedLines) pending.removeAt(0);
  }

  void _failWaiters(Object error) {
    if (_waiters.isEmpty) return;
    final snapshot = List<_SessionWaiter>.of(_waiters);
    _waiters.clear();
    for (final waiter in snapshot) {
      waiter.timer?.cancel();
      if (!waiter.completer.isCompleted) {
        waiter.completer.completeError(error);
      }
    }
  }

  /// Записывает строку в stdin процесса (UTF-8, с переводом строки и flush).
  Future<void> writeLine(String line) => write('$line\n');

  /// Записывает данные в stdin процесса (UTF-8) и сбрасывает буфер.
  Future<void> write(String data) async {
    if (_closed || _exited) {
      throw EngineException(
        'Процесс уже завершён${_exitCode == null ? '' : ' (код $_exitCode)'}; '
        'запись в stdin невозможна.',
        exitCode: _exitCode,
      );
    }
    try {
      _process.stdin.add(utf8.encode(data));
      await _process.stdin.flush();
    } on Object catch (error) {
      throw EngineException(
        'Не удалось записать данные в stdin процесса: $error',
        cause: error,
      );
    }
  }

  /// Ждёт строку stdout, удовлетворяющую [predicate].
  ///
  /// По таймауту или отмене бросает [ProcessTimeoutException] /
  /// [CancelledException] и убивает дерево процессов.
  Future<String> waitForStdoutLine(
    bool Function(String line) predicate, {
    Duration timeout = const Duration(seconds: 30),
    CancellationToken? cancel,
    String description = 'строки stdout',
  }) {
    return _waitForLine(
      predicate,
      isStdout: true,
      timeout: timeout,
      cancel: cancel,
      description: description,
    );
  }

  /// Ждёт строку stderr, удовлетворяющую [predicate].
  Future<String> waitForStderrLine(
    bool Function(String line) predicate, {
    Duration timeout = const Duration(seconds: 30),
    CancellationToken? cancel,
    String description = 'строки stderr',
  }) {
    return _waitForLine(
      predicate,
      isStdout: false,
      timeout: timeout,
      cancel: cancel,
      description: description,
    );
  }

  Future<String> _waitForLine(
    bool Function(String line) predicate, {
    required bool isStdout,
    required Duration timeout,
    required CancellationToken? cancel,
    required String description,
  }) async {
    if (cancel?.isCancelled == true) {
      await close();
      throw CancelledException(cancel?.reason ?? 'Операция отменена.');
    }
    final pending = isStdout ? _pendingStdout : _pendingStderr;
    for (var i = 0; i < pending.length; i++) {
      if (predicate(pending[i])) {
        return pending.removeAt(i);
      }
    }
    if (_closed || _exited) {
      throw EngineException(
        'Процесс уже завершён${_exitCode == null ? '' : ' (код $_exitCode)'}; '
        'невозможно дождаться $description.',
        exitCode: _exitCode,
      );
    }
    final completer = Completer<String>();
    final waiter = _SessionWaiter(
      predicate: predicate,
      isStdout: isStdout,
      completer: completer,
    );
    _waiters.add(waiter);

    void onCancel() {
      if (completer.isCompleted) return;
      _waiters.remove(waiter);
      waiter.timer?.cancel();
      completer.completeError(
        CancelledException(cancel?.reason ?? 'Операция отменена.'),
      );
      unawaited(close());
    }

    cancel?.onCancel(onCancel);
    if (timeout > Duration.zero) {
      waiter.timer = Timer(timeout, () {
        if (completer.isCompleted) return;
        _waiters.remove(waiter);
        completer.completeError(
          ProcessTimeoutException(
            'Не получен $description за ${_formatTimeout(timeout)}.',
          ),
        );
        unawaited(close());
      });
    }
    try {
      return await completer.future;
    } finally {
      waiter.timer?.cancel();
      cancel?.removeOnCancel(onCancel);
      _waiters.remove(waiter);
    }
  }

  /// Закрывает stdin, убивает дерево процессов и освобождает потоки.
  ///
  /// Идемпотентно: повторные вызовы возвращают тот же [Future].
  Future<void> close() => _closeFuture ??= _closeImpl();

  Future<void> _closeImpl() async {
    _closed = true;
    final cancelToken = _cancelToken;
    final cancelHandler = _cancelHandler;
    if (cancelToken != null && cancelHandler != null) {
      cancelToken.removeOnCancel(cancelHandler);
    }
    _failWaiters(const EngineException('Сессия процесса закрыта.'));
    try {
      await _process.stdin.close().timeout(const Duration(seconds: 2));
    } on Object catch (error) {
      AppLogger.debug('process', 'stdin.close: $error');
    }
    if (!_exited) {
      await _killProcessTree(_process);
      try {
        final code = await _process.exitCode.timeout(
          const Duration(seconds: 5),
        );
        _exitCode ??= code;
        _exited = true;
      } on TimeoutException {
        AppLogger.warn(
          'process',
          'Процесс ${_process.pid} не завершился после kill за 5 с.',
        );
      }
    }
    final stdoutSub = _stdoutSub;
    if (stdoutSub != null) await stdoutSub.cancel();
    final stderrSub = _stderrSub;
    if (stderrSub != null) await stderrSub.cancel();
    _completeDone(_stdoutDone);
    _completeDone(_stderrDone);
    if (!_stdoutController.isClosed) await _stdoutController.close();
    if (!_stderrController.isClosed) await _stderrController.close();
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(_exitCode ?? -1);
    }
  }
}
