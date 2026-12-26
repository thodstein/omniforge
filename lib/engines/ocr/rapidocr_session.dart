import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import 'rapidocr_protocol.dart';

/// Сессия work-loop процесса RapidOCR-json.
///
/// Один долгоживущий процесс обслуживает последовательные запросы
/// (`{"image_path": ...}` / `{"image_base64": ...}` → JSON-строка ответа).
/// Закрытие stdin процесс не завершает, поэтому при отмене, ошибке, таймауте и
/// в [dispose] дерево процессов убивается через [ProcessSession.close].
class RapidOcrSession {
  RapidOcrSession({
    required this.executablePath,
    required this.config,
    this.runner = const ProcessRunner(),
    this.startupTimeout = const Duration(seconds: 60),
  });

  final String executablePath;
  final RapidOcrConfig config;
  final ProcessRunner runner;
  final Duration startupTimeout;

  final List<String> _recentStdout = <String>[];
  ProcessSession? _process;
  String? _version;
  Future<void> _queue = Future<void>.value();
  bool _disposed = false;
  bool _initialized = false;

  /// Версия из баннера `RapidOCR-json vX.Y.Z` (если процесс уже стартовал).
  String? get version => _version;

  /// Процесс запущен и готов принимать запросы.
  bool get isAlive =>
      !_disposed && _initialized && (_process?.isRunning ?? false);

  /// PID текущего процесса (если запущен).
  int? get pid => _process?.pid;

  bool get isDisposed => _disposed;

  /// Распознаёт изображение через work-loop (один активный запрос за раз).
  Future<RapidOcrResponse> recognize(
    File image, {
    Duration timeout = const Duration(seconds: 30),
    CancellationToken? cancel,
    void Function(String line)? onStdoutLine,
  }) async {
    if (_disposed) {
      throw const EngineException('OCR-сессия уже закрыта.');
    }
    cancel?.throwIfCancelled();
    return _locked(() async {
      if (_disposed) {
        throw const EngineException('OCR-сессия уже закрыта.');
      }
      cancel?.throwIfCancelled();
      try {
        final session = await _ensureStarted(cancel: cancel);
        final requestLine = await _buildRequestLine(image);
        await session.writeLine(requestLine);
        final responseLine = await session.waitForStdoutLine(
          (line) => line.trimLeft().startsWith('{'),
          timeout: timeout,
          cancel: cancel,
          description: 'JSON-ответа RapidOCR',
        );
        onStdoutLine?.call(responseLine);
        return RapidOcrProtocol.parseResponse(responseLine);
      } on Object {
        await _kill();
        rethrow;
      }
    });
  }

  /// Завершает процесс и освобождает ресурсы сессии (идемпотентно).
  Future<void> dispose() async {
    _disposed = true;
    await _kill();
    try {
      // Дожидаемся завершения активного запроса очереди (он получит ошибку
      // закрытой сессии), чтобы не оставить незавершённых future.
      await _locked(() async {});
    } on Object catch (error) {
      AppLogger.debug('ocr', 'dispose: $error');
    }
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _queue;
    final gate = Completer<void>();
    _queue = gate.future;
    unawaited(() async {
      try {
        await previous;
        final result = await action();
        completer.complete(result);
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        gate.complete();
      }
    }());
    return completer.future;
  }

  Future<ProcessSession> _ensureStarted({CancellationToken? cancel}) async {
    cancel?.throwIfCancelled();
    final existing = _process;
    if (existing != null && existing.isRunning && _initialized) {
      return existing;
    }
    if (existing != null) {
      await existing.close();
      _process = null;
      _initialized = false;
    }
    final session = await runner.openSession(
      ProcessSessionRequest(
        executable: executablePath,
        arguments: config.toArguments(),
        workingDirectory: File(executablePath).parent.path,
      ),
      cancel: cancel,
    );
    if (_disposed) {
      await session.close();
      throw const EngineException('OCR-сессия уже закрыта.');
    }
    _process = session;
    _initialized = false;
    try {
      await session.waitForStdoutLine(
        RapidOcrProtocol.isInitCompletedLine,
        timeout: startupTimeout,
        cancel: cancel,
        description:
            'строки инициализации RapidOCR «${RapidOcrProtocol.initCompletedLine}»',
      );
      _initialized = true;
      _recentStdout
        ..clear()
        ..addAll(session.recentStdout);
      for (final line in _recentStdout) {
        final version = RapidOcrProtocol.parseVersionLine(line);
        if (version != null) {
          _version = version;
          break;
        }
      }
      return session;
    } on ProcessTimeoutException catch (error) {
      await _kill();
      throw EngineException(
        'RapidOCR-json не завершил инициализацию за '
        '${_formatSeconds(startupTimeout)} с: не получена строка '
        '«${RapidOcrProtocol.initCompletedLine}».',
        cause: error,
      );
    } on Object {
      await _kill();
      rethrow;
    }
  }

  Future<void> _kill() async {
    final session = _process;
    _process = null;
    _initialized = false;
    if (session != null) {
      await session.close();
    }
  }

  Future<String> _buildRequestLine(File image) async {
    final absolutePath = image.absolute.path;
    if (_isAsciiSafePath(absolutePath)) {
      final normalizedPath = absolutePath.replaceAll('\\', '/');
      return RapidOcrProtocol.buildImagePathRequest(normalizedPath);
    }
    final bytes = await image.readAsBytes();
    return RapidOcrProtocol.buildImageBase64Request(base64Encode(bytes));
  }

  static final RegExp _safePathPattern = RegExp(r'^[A-Za-z0-9 ._\-/\\:]+$');

  /// Путь только из ASCII без кавычек и спецсимволов — можно передавать как
  /// `image_path`; иначе используем `image_base64`.
  static bool _isAsciiSafePath(String path) {
    if (path.isEmpty) return false;
    return _safePathPattern.hasMatch(path);
  }

  static String _formatSeconds(Duration duration) {
    final seconds = duration.inMilliseconds / 1000;
    return seconds == seconds.roundToDouble()
        ? seconds.toStringAsFixed(0)
        : seconds.toStringAsFixed(1);
  }
}
