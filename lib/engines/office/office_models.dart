import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';

/// Пара фильтров импорта/экспорта LibreOffice.
///
/// [input] подставляется в `--infilter=<input>`, [output] — в
/// `--convert-to <ext>:<output>`. `null` означает автоопределение
/// (фильтр не передаётся).
class OfficeFilterPair {
  const OfficeFilterPair({this.input, this.output});

  final String? input;
  final String? output;

  @override
  bool operator ==(Object other) =>
      other is OfficeFilterPair &&
      other.input == input &&
      other.output == output;

  @override
  int get hashCode => Object.hash(input, output);

  @override
  String toString() => 'OfficeFilterPair(input: $input, output: $output)';
}

/// Контракт sidecar-движка конвертации документов (LibreOffice, Pandoc, DjVuLibre).
///
/// Дополняет [ProcessingEngineAdapter] типизированной операцией [convert] и
/// описанием поддерживаемых форматов. Исходный файл всегда читается только
/// на чтение; результат записывается в [target].
abstract interface class DocumentConvertEngine
    implements ProcessingEngineAdapter {
  /// Движок доступен на текущей платформе и его бинарник найден.
  bool get isInstalled;

  /// Поддерживаемые расширения входных файлов (без точки, нижний регистр).
  List<String> get supportedInputExtensions;

  /// Поддерживаемые целевые форматы (без точки, нижний регистр).
  List<String> get supportedTargetFormats;

  /// Поддерживает ли движок указанный целевой формат (алиасы/регистр/точка).
  bool supportsTarget(String targetFormat);

  /// Конвертирует [source] в [target].
  ///
  /// [targetFormat] — расширение/имя целевого формата (например, `pdf`, `docx`).
  /// [sourceFormat] — переопределение формата исходника (по умолчанию из
  /// расширения файла). [fraction] в [onProgress] — доля выполнения 0..1.
  Future<File> convert(
    File source,
    File target, {
    required String targetFormat,
    String? sourceFormat,
    String? inputFilter,
    String? outputFilter,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  });
}

/// Нормализует расширение/имя формата: нижний регистр, без ведущей точки.
String normalizeOfficeFormat(String value) {
  var result = value.trim().toLowerCase();
  while (result.startsWith('.')) {
    result = result.substring(1);
  }
  return result;
}

/// Расширение файла без точки в нижнем регистре (или пустая строка).
String extensionOfPath(String path) => normalizeOfficeFormat(p.extension(path));

/// Последние непустые строки вывода процесса для сообщения об ошибке.
String outputTail(String text, {int maxLines = 4}) {
  final lines = text
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
  if (lines.isEmpty) return '';
  final start = lines.length > maxLines ? lines.length - maxLines : 0;
  return lines.sublist(start).join(' | ');
}

/// Сравнивает пути с учётом регистра файловой системы (Windows).
bool officePathsEqual(String first, String second, {bool? isWindows}) {
  final windows = isWindows ?? Platform.isWindows;
  final a = p.normalize(p.absolute(first));
  final b = p.normalize(p.absolute(second));
  return windows ? a.toLowerCase() == b.toLowerCase() : a == b;
}

/// Ищет исполняемый файл [baseName] в `PATH` из [environment].
///
/// Проверяются и `baseName`, и `baseName.exe` (на Windows в первую очередь
/// `.exe`, на POSIX — имя без расширения). Пустые элементы PATH пропускаются.
String? findExecutableOnPath(
  String baseName,
  Map<String, String> environment, {
  required bool isWindows,
}) {
  final names = <String>[];
  final lower = baseName.toLowerCase();
  if (lower.endsWith('.exe')) {
    names.add(baseName);
  } else if (isWindows) {
    names.add('$baseName.exe');
    names.add(baseName);
  } else {
    names.add(baseName);
    names.add('$baseName.exe');
  }
  final pathValues = <String>[];
  for (final entry in environment.entries) {
    if (entry.key.toLowerCase() == 'path' && entry.value.trim().isNotEmpty) {
      pathValues.add(entry.value);
    }
  }
  if (pathValues.isEmpty) return null;
  final separator = isWindows ? ';' : ':';
  for (final rawPath in pathValues) {
    for (final rawDir in rawPath.split(separator)) {
      var dir = rawDir.trim();
      if (dir.length >= 2 && dir.startsWith('"') && dir.endsWith('"')) {
        dir = dir.substring(1, dir.length - 1).trim();
      }
      if (dir.isEmpty) continue;
      for (final name in names) {
        final candidate = p.join(dir, name);
        if (File(candidate).existsSync()) return candidate;
      }
    }
  }
  return null;
}

/// Ищет бинарник движка в каталоге `engines/`, переменной окружения и `PATH`.
String? resolveSidecarExecutable({
  required SidecarPaths paths,
  required List<String> relativePaths,
  required String baseName,
  required Map<String, String> environment,
  required bool isWindows,
  String? executableEnvironmentVariable,
  bool searchPath = true,
}) {
  for (final relative in relativePaths) {
    final candidate = p.join(paths.enginesDir.path, relative);
    if (File(candidate).existsSync()) return candidate;
  }
  if (executableEnvironmentVariable != null) {
    final configured = environment[executableEnvironmentVariable]?.trim();
    if (configured != null &&
        configured.isNotEmpty &&
        File(configured).existsSync()) {
      return configured;
    }
  }
  if (!searchPath) return null;
  return findExecutableOnPath(baseName, environment, isWindows: isWindows);
}

/// Атомарно переносит подготовленный [staged] файл в [target].
///
/// Пишет через временный файл рядом с целью и переименовывает; временный файл
/// зачищается в `finally`. Родительские каталоги цели создаются.
Future<File> commitOfficeOutput(File staged, File target) async {
  try {
    await target.parent.create(recursive: true);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось создать каталог для результата «${target.parent.path}»: ${error.message}',
      cause: error,
    );
  }
  final temp = File(
    p.join(
      target.parent.path,
      '.${p.basename(target.path)}.omniforge_tmp_${pid}_${DateTime.now().microsecondsSinceEpoch}',
    ),
  );
  try {
    await staged.copy(temp.path);
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(target.path);
    return target;
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось записать результат в «${target.path}»: ${error.message}',
      cause: error,
    );
  } finally {
    if (await temp.exists()) {
      try {
        await temp.delete();
      } on FileSystemException catch (error) {
        AppLogger.warn('office', 'Не удалось удалить временный файл: $error');
      }
    }
  }
}

/// Удаляет временный каталог (best-effort, без исключения при ошибке очистки).
Future<void> removeOfficeTempDir(Directory directory) async {
  if (!await directory.exists()) return;
  try {
    await directory.delete(recursive: true);
  } on FileSystemException catch (error) {
    AppLogger.warn('office', 'Не удалось удалить временный каталог: $error');
  }
}

/// Общий обработчик `execute` для операции `convert` движков документов.
Future<EngineResult> executeConvertRequest({
  required DocumentConvertEngine engine,
  required EngineRequest request,
  required CancellationToken cancel,
  void Function(EngineProgress progress)? onProgress,
}) async {
  if (request.operation != 'convert') {
    throw EngineException(
      'Операция «${request.operation}» не поддерживается движком «${engine.id}» '
      '(доступна: convert).',
    );
  }
  if (request.inputs.isEmpty || request.inputs.first.trim().isEmpty) {
    throw EngineException(
      'Для операции convert движка «${engine.id}» не указан исходный файл.',
    );
  }
  final options = request.options;
  String? stringOption(String key) {
    final value = options[key];
    if (value == null) return null;
    if (value is String) return value;
    throw EngineException(
      'Параметр «$key» движка «${engine.id}» должен быть строкой.',
    );
  }

  final source = File(request.inputs.first);
  var targetFormat = normalizeOfficeFormat(stringOption('targetFormat') ?? '');
  var targetPath = stringOption('targetPath');
  final outputDir = request.outputDir ?? stringOption('outputDir');
  if (targetPath == null || targetPath.trim().isEmpty) {
    if (outputDir == null || outputDir.trim().isEmpty) {
      throw EngineException(
        'Для операции convert движка «${engine.id}» нужен targetPath или outputDir.',
      );
    }
    if (targetFormat.isEmpty) {
      throw EngineException(
        'Для операции convert движка «${engine.id}» не указан targetFormat.',
      );
    }
    targetPath = p.join(
      outputDir,
      '${p.basenameWithoutExtension(source.path)}.$targetFormat',
    );
  }
  if (targetFormat.isEmpty) {
    targetFormat = extensionOfPath(targetPath);
  }
  if (targetFormat.isEmpty) {
    throw EngineException(
      'Не удалось определить целевой формат для «$targetPath».',
    );
  }
  final target = File(targetPath);
  final result = await engine.convert(
    source,
    target,
    targetFormat: targetFormat,
    sourceFormat: stringOption('sourceFormat'),
    inputFilter: stringOption('inputFilter'),
    outputFilter: stringOption('outputFilter'),
    cancel: cancel,
    onProgress: onProgress == null
        ? null
        : (fraction, stage) => onProgress(
            EngineProgress(
              percent: (fraction * 100).clamp(0, 100).toDouble(),
              stage: stage,
            ),
          ),
  );
  final bytes = await result.exists() ? await result.length() : 0;
  return EngineResult(
    exitCode: 0,
    outputs: <String>[result.path],
    metrics: <String, Object?>{'bytes': bytes},
    metadata: <String, Object?>{
      'engine': engine.id,
      'operation': 'convert',
      'target_format': normalizeOfficeFormat(targetFormat),
    },
  );
}
