import '../core/process/cancellation.dart';
import '../core/process/process_runner.dart';

/// Категория движка (соответствует таблице движков в `AGENT_PLAYBOOK.md` §3).
enum EngineKind {
  pdf,
  ocr,
  image,
  media,
  archive,
  office,
  speech,
  qr,
  signature,
  other,
}

/// Состояние готовности движка (результат health-check).
class EngineHealth {
  const EngineHealth({
    required this.engineId,
    required this.available,
    this.version,
    this.path,
    this.message = '',
    this.details = const <String, Object?>{},
  });

  const EngineHealth.unavailable(
    this.engineId, {
    this.message = 'не установлен',
    this.path,
  }) : available = false,
       version = null,
       details = const <String, Object?>{};

  final String engineId;
  final bool available;
  final String? version;
  final String? path;
  final String message;
  final Map<String, Object?> details;
}

/// Прогресс выполнения операции движком.
class EngineProgress {
  const EngineProgress({required this.percent, this.stage});

  /// Процент выполнения 0..100.
  final double percent;
  final String? stage;

  @override
  String toString() =>
      'EngineProgress(${percent.toStringAsFixed(1)}%${stage == null ? '' : ', $stage'})';

  @override
  bool operator ==(Object other) =>
      other is EngineProgress &&
      other.percent == percent &&
      other.stage == stage;

  @override
  int get hashCode => Object.hash(percent, stage);
}

/// Типизированный запрос к движку.
class EngineRequest {
  const EngineRequest({
    required this.operation,
    this.inputs = const <String>[],
    this.outputDir,
    this.options = const <String, Object?>{},
    this.progressParser,
    this.timeout = const Duration(minutes: 30),
    this.onOutput,
  });

  /// Имя операции: `merge`, `split`, `compress`, `ocr`, `transcode`, ...
  final String operation;
  final List<String> inputs;
  final String? outputDir;
  final Map<String, Object?> options;

  /// Парсер прогресса из строк вывода процесса (например, `FfmpegProgressParser`).
  final ProgressParser? progressParser;
  final Duration timeout;

  /// Колбэк для каждой строки stdout/stderr (лог задания).
  final void Function(String stream, String line)? onOutput;
}

/// Результат выполнения операции движком.
class EngineResult {
  const EngineResult({
    required this.exitCode,
    this.outputs = const <String>[],
    this.metrics = const <String, Object?>{},
    this.metadata = const <String, Object?>{},
    this.stdout = '',
    this.stderr = '',
  });

  final int exitCode;
  final List<String> outputs;
  final Map<String, Object?> metrics;
  final Map<String, Object?> metadata;
  final String stdout;
  final String stderr;

  bool get success => exitCode == 0;
}

/// Унифицированный контракт низкоуровневого движка (Windows sidecar / Android native).
///
/// UI и пайплайны работают только через этот интерфейс и не зависят от платформы.
abstract interface class ProcessingEngineAdapter {
  /// Стабильный идентификатор: `mutool`, `qpdf`, `ffmpeg`, `ocr`, ...
  String get id;

  /// Отображаемое имя для UI (русский).
  String get displayName;

  EngineKind get kind;

  /// Проверка доступности движка (наличие бинарника/библиотеки, версия).
  Future<EngineHealth> probe();

  /// Выполнение операции с отменой и потоком прогресса.
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  });

  /// Освобождение ресурсов адаптера.
  Future<void> dispose();
}
