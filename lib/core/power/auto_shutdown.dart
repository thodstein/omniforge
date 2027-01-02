import 'dart:io';

import '../process/process_runner.dart';

/// Ошибка управления автовыключением компьютера.
class AutoShutdownException implements Exception {
  const AutoShutdownException(this.message, {this.cause});

  /// Русское сообщение для пользователя.
  final String message;

  /// Исходная ошибка (процесс, код выхода), если есть.
  final Object? cause;

  @override
  String toString() => message;
}

/// Исполнитель команды управления питанием: получает полную команду списком
/// (без shell-конкатенации) и завершается успешно при коде выхода 0.
typedef AutoShutdownExecutor = Future<void> Function(List<String> command);

/// Планирование отложенного выключения компьютера после завершения
/// длительных операций (например, распознавания книг/пакетного OCR).
///
/// Поддерживается только в Windows (`shutdown.exe`):
/// * [schedule] — `shutdown /s /t <секунды> /c "<комментарий>"`;
/// * [cancel] — `shutdown /a`.
///
/// Сервис не использует таймеры Dart: обратный отсчёт ведёт сама Windows,
/// поэтому приложение может быть закрыто. Исполнитель инжектируется, чтобы
/// тесты проверяли сформированные команды без реального выключения.
class AutoShutdownService {
  AutoShutdownService({
    AutoShutdownExecutor? executor,
    bool? isSupportedOverride,
  }) : _executor = executor ?? _runViaProcessRunner,
       _supported = isSupportedOverride ?? Platform.isWindows;

  /// Команда Windows для управления завершением работы.
  static const String shutdownExecutable = 'shutdown';

  /// Комментарий по умолчанию, отображаемый Windows перед выключением.
  static const String defaultComment = 'OmniForge: распознавание завершено';

  /// Минимальная задержка — 1 секунда.
  static const int minDelaySeconds = 1;

  /// Максимальная задержка — 24 часа.
  static const int maxDelaySeconds = 24 * 60 * 60;

  final AutoShutdownExecutor _executor;
  final bool _supported;

  int? _scheduledSeconds;

  /// Поддерживается ли автовыключение на текущей платформе (Windows).
  bool get isSupported => _supported;

  /// Запланировано ли выключение через этот сервис.
  bool get isScheduled => _scheduledSeconds != null;

  /// Задержка запланированного выключения в секундах (или `null`).
  int? get scheduledSeconds => _scheduledSeconds;

  /// Команда планирования (для журналирования/диагностики).
  static List<String> scheduleCommand(
    int seconds, {
    String comment = defaultComment,
  }) => <String>[shutdownExecutable, '/s', '/t', '$seconds', '/c', comment];

  /// Команда отмены запланированного выключения.
  static List<String> cancelCommand() => const <String>[
    shutdownExecutable,
    '/a',
  ];

  /// Планирует выключение через [delay] (по умолчанию 60 секунд).
  ///
  /// Повторный вызов заменяет ранее запланированное выключение: сначала
  /// выполняется отмена (`shutdown /a`), затем новое планирование.
  Future<void> schedule({
    Duration delay = const Duration(seconds: 60),
    String comment = defaultComment,
  }) async {
    if (!_supported) {
      throw const AutoShutdownException(
        'Автовыключение поддерживается только в Windows.',
      );
    }
    final seconds = delay.inSeconds;
    if (delay <= Duration.zero || seconds < minDelaySeconds) {
      throw const AutoShutdownException(
        'Задержка автовыключения должна быть не меньше 1 секунды.',
      );
    }
    if (seconds > maxDelaySeconds) {
      throw const AutoShutdownException(
        'Задержка автовыключения не может превышать 24 часа (86400 с).',
      );
    }
    final text = comment.trim();
    if (text.isEmpty) {
      throw const AutoShutdownException(
        'Комментарий автовыключения не может быть пустым.',
      );
    }
    if (isScheduled) {
      await _run(cancelCommand(), action: 'отменить предыдущее выключение');
    }
    await _run(
      scheduleCommand(seconds, comment: text),
      action: 'запланировать выключение',
    );
    _scheduledSeconds = seconds;
  }

  /// Отменяет запланированное выключение (`shutdown /a`).
  ///
  /// Если выключение не было запланировано через этот сервис, команда всё
  /// равно выполняется (на случай сброса внешнего таймера пользователя).
  Future<void> cancel() async {
    if (!_supported) {
      throw const AutoShutdownException(
        'Автовыключение поддерживается только в Windows.',
      );
    }
    await _run(cancelCommand(), action: 'отменить выключение');
    _scheduledSeconds = null;
  }

  Future<void> _run(List<String> command, {required String action}) async {
    try {
      await _executor(command);
    } on AutoShutdownException {
      rethrow;
    } on Object catch (error) {
      throw AutoShutdownException('Не удалось $action: $error', cause: error);
    }
  }

  static Future<void> _runViaProcessRunner(List<String> command) async {
    if (command.isEmpty) {
      throw const AutoShutdownException('Пустая команда управления питанием.');
    }
    final result = await const ProcessRunner().run(
      ProcessRequest(
        executable: command.first,
        arguments: command.sublist(1),
        timeout: const Duration(seconds: 20),
      ),
    );
    if (result.exitCode != 0) {
      final details = <String>[
        result.stderr.trim(),
        result.stdout.trim(),
      ].where((line) => line.isNotEmpty).join(' ');
      throw AutoShutdownException(
        'Команда «${command.join(' ')}» завершилась с кодом '
        '${result.exitCode}${details.isEmpty ? '' : ': $details'}',
      );
    }
  }
}
