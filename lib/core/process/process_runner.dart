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

    Future<void> killTree() async {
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

    Future<void> terminate(String reason) async {
      if (terminating) return;
      terminating = true;
      terminateReason = reason;
      await killTree();
    }

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final stdoutSub = process.stdout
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
}
