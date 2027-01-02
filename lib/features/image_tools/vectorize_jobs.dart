import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/image/svg_vectorizer.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';

const Set<String> _supportedExtensions = <String>{
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.bmp',
};

/// Регистрирует обработчик задания `image.vectorize` (векторизация растра в
/// SVG контурами OpenCV через `assets/python/vectorize_svg.py`).
///
/// Параметры задания: `source` (PNG/JPEG/WebP/BMP), `outputDir`, `colors`
/// (2–32, по умолчанию 8), `tolerance` (0–10 px, по умолчанию 1.0),
/// `transparentBackground` (bool, по умолчанию false). Результат —
/// `<base>.svg` с уникальным именем, атомарный коммит через SHA-256.
void registerVectorizeJobHandlers(
  JobQueueService queue, {
  SvgVectorizer? vectorizer,
}) {
  final engine = vectorizer ?? SvgVectorizer();
  queue.registerHandler(
    'image.vectorize',
    (context) => _vectorize(context, engine),
  );
}

Future<JobOutcome> _vectorize(
  JobRunContext context,
  SvgVectorizer vectorizer,
) async {
  final sourcePath = context.sourcePath;
  if (sourcePath == null) {
    throw const EngineException('Не указан исходный файл изображения.');
  }
  final source = File(sourcePath);
  if (!await source.exists()) {
    throw EngineException('Исходный файл не найден: $sourcePath');
  }
  final extension = p.extension(source.path).toLowerCase();
  if (!_supportedExtensions.contains(extension)) {
    throw EngineException(
      'Формат «${extension.isEmpty ? p.basename(source.path) : extension}» '
      'не поддерживается для векторизации. Доступны PNG, JPEG, WebP и BMP.',
    );
  }
  final colors = context.intOption('colors') ?? 8;
  if (colors < SvgVectorizer.minColors || colors > SvgVectorizer.maxColors) {
    throw const EngineException('Число цветов должно быть от 2 до 32.');
  }
  final tolerance = _doubleOption(context, 'tolerance', 1.0);
  if (tolerance < SvgVectorizer.minTolerance ||
      tolerance > SvgVectorizer.maxTolerance) {
    throw const EngineException(
      'Допуск упрощения контуров должен быть от 0 до 10 px.',
    );
  }
  final transparentBackground = context.boolOption('transparentBackground');
  final bytesIn = await source.length();
  if (bytesIn == 0) {
    throw const EngineException('Исходный файл изображения пуст.');
  }
  if (bytesIn > SvgVectorizer.maxFileBytes) {
    throw EngineException(
      'Размер изображения ${_formatBytes(bytesIn)} превышает лимит 20 МБ.',
    );
  }
  context.log(
    'info',
    'Векторизация ${p.basename(source.path)} → SVG '
        '(цветов $colors, допуск ${tolerance.toStringAsFixed(1)} px'
        '${transparentBackground ? ', прозрачный фон' : ''})',
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.svg',
    suffix: '',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'vectorized.svg',
    ),
  );
  final bytes = await source.readAsBytes();
  context.progress(0.1, stage: 'Подготовка контуров');
  final SvgVectorizeResult result;
  try {
    result = await vectorizer.vectorize(
      bytes,
      colors: colors,
      tolerance: tolerance,
      transparentBackground: transparentBackground,
      workDir: context.workspace.workDir,
      cancel: context.cancel,
    );
  } on SvgVectorizerUnavailable catch (error) {
    throw EngineException(
      'Векторизация SVG недоступна: ${error.message}',
      cause: error,
    );
  }
  context.cancel.throwIfCancelled();
  context.progress(0.75, stage: 'Сохранение SVG');
  await staged.parent.create(recursive: true);
  await staged.writeAsBytes(result.svg, flush: true);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'SVG готов: ${p.basename(committed)} (контуров ${result.paths}, '
        'цветов ${result.usedColors} из $colors, '
        '${result.width}×${result.height})',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'colors': colors,
      'used_colors': result.usedColors,
      'tolerance': tolerance,
      'width': result.width,
      'height': result.height,
      'paths': result.paths,
      'transparent_background': transparentBackground,
      'bytes_in': bytesIn,
      'bytes_out': bytesOut,
      'engine': SvgVectorizer.engineId,
    },
  );
}

Future<String> _commitResult(
  JobRunContext context, {
  required File staged,
  required String targetPath,
}) async {
  final sha = await context.tempFileManager.sha256OfFile(staged);
  final committed = await context.tempFileManager.commitFile(
    stagedFile: staged,
    targetPath: targetPath,
    expectedSha256: sha,
    overwrite: false,
  );
  context.log(
    'info',
    'Результат сохранён: $committed (SHA-256 ${sha.substring(0, 12)}…)',
  );
  return committed;
}

double _doubleOption(JobRunContext context, String key, double fallback) {
  final raw = context.input[key];
  if (raw == null) return fallback;
  if (raw is num) {
    if (!raw.isFinite) {
      throw const EngineException('Некорректное число: tolerance.');
    }
    return raw.toDouble();
  }
  final text = '$raw'.trim().replaceAll(',', '.');
  if (text.isEmpty) return fallback;
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite) {
    throw const EngineException('Некорректное числовое значение «tolerance».');
  }
  return parsed;
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}
