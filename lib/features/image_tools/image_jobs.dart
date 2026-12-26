import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../engines/image/image_engine.dart';

/// Регистрирует обработчики заданий обработки изображений в очереди.
void registerImageJobHandlers(JobQueueService queue, ImageEngine engine) {
  queue.registerHandler(
    'image.convert',
    (context) => _convert(context, engine),
  );
  queue.registerHandler('image.toSize', (context) => _toSize(context, engine));
  queue.registerHandler(
    'image.stripMetadata',
    (context) => _strip(context, engine),
  );
  queue.registerHandler(
    'image.updateMetadata',
    (context) => _updateMetadata(context, engine),
  );
  queue.registerHandler('image.resize', (context) => _resize(context, engine));
  queue.registerHandler('image.crop', (context) => _crop(context, engine));
  queue.registerHandler('image.rotate', (context) => _rotate(context, engine));
  queue.registerHandler(
    'image.identify',
    (context) => _identify(context, engine),
  );
  queue.registerHandler('image.deskew', (context) => _deskew(context, engine));
  queue.registerHandler(
    'image.binarize',
    (context) => _binarize(context, engine),
  );
  queue.registerHandler(
    'image.preprocess',
    (context) => _preprocess(context, engine),
  );
  queue.registerHandler('image.stitch', (context) => _stitch(context, engine));
  queue.registerHandler(
    'image.contactSheet',
    (context) => _contactSheet(context, engine),
  );
}

Future<File> _requireSource(JobRunContext context) async {
  final sourcePath = context.sourcePath;
  if (sourcePath == null) {
    throw const EngineException('Не указан исходный файл изображения.');
  }
  final file = File(sourcePath);
  if (!await file.exists()) {
    throw EngineException('Исходный файл не найден: $sourcePath');
  }
  return file;
}

Future<List<File>> _requireInputs(
  JobRunContext context, {
  int minCount = 2,
}) async {
  final raw = context.input['inputs'];
  if (raw is! List) {
    throw const EngineException('Не передан список изображений (inputs).');
  }
  final paths = raw
      .map((item) => '$item'.trim())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
  if (paths.length < minCount) {
    throw EngineException(
      'Для операции нужно не менее $minCount изображений (выбрано ${paths.length}).',
    );
  }
  final files = <File>[];
  for (final path in paths) {
    final file = File(path);
    if (!await file.exists()) {
      throw EngineException('Исходный файл не найден: $path');
    }
    files.add(file);
  }
  return files;
}

String _sourceExtension(File source, {String fallback = '.png'}) {
  final ext = p.extension(source.path).toLowerCase();
  return ext.isEmpty ? fallback : ext;
}

/// Переносит файл из временного каталога задания в целевой путь с проверкой SHA-256.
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

void _validateQuality(int? quality) {
  if (quality != null && (quality < 1 || quality > 100)) {
    throw const EngineException('Качество должно быть в диапазоне 1–100.');
  }
}

Future<JobOutcome> _convert(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final format = normalizeImageFormat(context.stringOption('format') ?? 'png');
  final width = context.intOption('width');
  final height = context.intOption('height');
  final quality = context.intOption('quality');
  _validateQuality(quality);
  if ((width != null && width <= 0) || (height != null && height <= 0)) {
    throw const EngineException('Ширина и высота должны быть больше нуля.');
  }
  final strip = context.boolOption('strip');
  final grayscale = context.boolOption('grayscale');
  context.log(
    'info',
    'Конвертация ${p.basename(source.path)} → $format'
        '${width != null || height != null ? ' (${width ?? 'авто'}×${height ?? 'авто'})' : ''}',
  );
  context.progress(0.1, stage: 'Подготовка');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.$format',
    suffix: '_processed',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'staged.$format',
    ),
  );
  context.progress(0.3, stage: 'Обработка ImageMagick');
  await engine.convert(
    source,
    staged,
    maxWidth: width,
    maxHeight: height,
    quality: quality,
    stripMetadata: strip,
    grayscale: grayscale,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': format,
      'width': width,
      'height': height,
      'quality': quality,
      'strip_metadata': strip,
      'grayscale': grayscale,
    },
  );
}

Future<JobOutcome> _toSize(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final maxBytes = context.intOption('maxBytes');
  if (maxBytes == null || maxBytes <= 0) {
    throw const EngineException('Не указан целевой размер файла (maxBytes).');
  }
  final format = normalizeImageFormat(context.stringOption('format') ?? 'jpg');
  context.log(
    'info',
    'Сжатие ${p.basename(source.path)} (${_fmtBytes(bytesIn)}) до ${_fmtBytes(maxBytes)} ($format)',
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.$format',
    suffix: '_compressed',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'compressed.$format',
    ),
  );
  final result = await engine.compressToSize(
    source,
    staged,
    maxBytes: maxBytes,
    format: format,
    minQuality: context.intOption('minQuality') ?? 25,
    maxQuality: context.intOption('maxQuality') ?? 92,
    cancel: context.cancel,
    onProgress: (fraction, stage) =>
        context.progress(0.05 + fraction * 0.85, stage: stage),
  );
  context.cancel.throwIfCancelled();
  if (result.outputBytes > maxBytes) {
    throw EngineException(
      'Результат ${result.outputBytes} Б превысил лимит $maxBytes Б.',
    );
  }
  context.progress(0.92, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'Итог: ${_fmtBytes(bytesOut)} (качество ${result.quality}, '
        '${result.width}×${result.height}, экономия ${result.savedPercent.toStringAsFixed(1)}%)',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'format': format,
      'quality': result.quality,
      'width': result.width,
      'height': result.height,
      'saved_percent': result.savedPercent,
      'attempts': result.attempts,
    },
  );
}

Future<JobOutcome> _strip(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final sourceExt = _sourceExtension(source);
  final normalizedExt = normalizeImageFormat(
    sourceExt.startsWith('.') ? sourceExt.substring(1) : sourceExt,
  );
  final ext = engine.canEncode(normalizedExt)
      ? sourceExt
      : (engine.canEncode('png') ? '.png' : '.jpg');
  final info = await engine.identify(source, cancel: context.cancel);
  context.log(
    'info',
    'Удаление метаданных: найдено тегов ${info.metadata.length}'
        '${info.hasGps ? ' (включая GPS-координаты!)' : ''}',
  );
  context.progress(0.3, stage: 'Очистка EXIF/IPTC/XMP');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: ext,
    suffix: '_clean',
  );
  final staged = File(
    context.workspace.resolveInside(context.workspace.outputDir, 'clean$ext'),
  );
  await engine.stripMetadata(source, staged, cancel: context.cancel);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'removed_tags': info.metadata.length,
      'gps_present': info.hasGps,
    },
  );
}

Future<JobOutcome> _updateMetadata(
  JobRunContext context,
  ImageEngine engine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  String? rawText(String key) {
    if (!context.input.containsKey(key)) return null;
    final value = context.input[key];
    return value == null ? null : '$value';
  }

  double? optionalCoordinate(String key, String label) {
    if (!context.input.containsKey(key)) return null;
    final raw = context.input[key];
    if (raw == null) return null;
    final text = '$raw'.trim().replaceAll(',', '.');
    if (text.isEmpty) return null;
    final value = double.tryParse(text);
    if (value == null) {
      throw EngineException('Некорректное значение координаты «$label».');
    }
    return value;
  }

  final description = rawText('description');
  final artist = rawText('artist');
  final copyright = rawText('copyright');
  final software = rawText('software');
  final dateTime = rawText('dateTime');
  final latitude = optionalCoordinate('latitude', 'latitude');
  final longitude = optionalCoordinate('longitude', 'longitude');
  final removeGps = context.boolOption('removeGps');
  if (description == null &&
      artist == null &&
      copyright == null &&
      software == null &&
      dateTime == null &&
      latitude == null &&
      longitude == null &&
      !removeGps) {
    throw const EngineException('Не заданы изменения метаданных.');
  }
  if ((latitude == null) != (longitude == null)) {
    throw const EngineException('Широта и долгота должны быть заданы парой.');
  }
  final request = ExifEditRequest(
    imageDescription: description,
    artist: artist,
    copyright: copyright,
    software: software,
    dateTime: dateTime,
    latitude: latitude,
    longitude: longitude,
    removeGps: removeGps,
  );
  final changed = <String>[
    if (description != null) 'description',
    if (artist != null) 'artist',
    if (copyright != null) 'copyright',
    if (software != null) 'software',
    if (dateTime != null) 'dateTime',
    if (latitude != null) 'gps',
    if (removeGps) 'gps-removed',
  ];
  context.log(
    'info',
    'Редактирование EXIF ${p.basename(source.path)}: ${changed.join(', ')}',
  );
  context.progress(0.1, stage: 'Подготовка EXIF');
  final sourceExt = _sourceExtension(source, fallback: '.jpg');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: sourceExt,
    suffix: '_meta',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'meta$sourceExt',
    ),
  );
  context.progress(0.3, stage: 'Запись EXIF');
  await engine.updateMetadata(
    source,
    staged,
    request: request,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{'changed': changed, 'gps_removed': removeGps},
  );
}

Future<JobOutcome> _resize(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final width = context.intOption('width');
  final height = context.intOption('height');
  final percent = context.intOption('percent');
  final mode = (context.stringOption('mode') ?? 'fit').toLowerCase();
  if (!const <String>{'fit', 'fill', 'pad'}.contains(mode)) {
    throw EngineException('Неизвестный режим вписывания: $mode');
  }
  if (percent != null) {
    if (percent < 1 || percent > 1000) {
      throw const EngineException(
        'Процент масштабирования должен быть от 1 до 1000.',
      );
    }
  } else if ((width == null || width <= 0) && (height == null || height <= 0)) {
    throw const EngineException(
      'Не указаны ширина и/или высота изменения размера.',
    );
  } else if (mode != 'fit' &&
      (width == null || width <= 0 || height == null || height <= 0)) {
    throw const EngineException(
      'Для режимов fill и pad нужно указать и ширину, и высоту.',
    );
  }
  final quality = context.intOption('quality');
  _validateQuality(quality);
  final allowEnlarge = context.boolOption('allowEnlarge');
  final format = context.stringOption('format');
  final ext = format != null
      ? '.${normalizeImageFormat(format)}'
      : _sourceExtension(source);
  context.log(
    'info',
    percent != null
        ? 'Масштабирование ${p.basename(source.path)}: $percent%'
        : 'Изменение размера ${p.basename(source.path)} → ${width ?? 'авто'}×${height ?? 'авто'} ($mode)',
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: ext,
    suffix: '_resized',
  );
  final staged = File(
    context.workspace.resolveInside(context.workspace.outputDir, 'resized$ext'),
  );
  await engine.resize(
    source,
    staged,
    width: width,
    height: height,
    allowEnlarge: allowEnlarge,
    quality: quality,
    mode: mode,
    percent: percent,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'width': width,
      'height': height,
      'mode': mode,
      'percent': percent,
      'allow_enlarge': allowEnlarge,
    },
  );
}

Future<JobOutcome> _crop(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final width = context.intOption('width');
  final height = context.intOption('height');
  if (width == null || height == null || width <= 0 || height <= 0) {
    throw const EngineException(
      'Ширина и высота обрезки должны быть больше нуля.',
    );
  }
  final x = context.intOption('x') ?? 0;
  final y = context.intOption('y') ?? 0;
  if (x < 0 || y < 0) {
    throw const EngineException(
      'Координаты обрезки не могут быть отрицательными.',
    );
  }
  final ext = _sourceExtension(source);
  context.log(
    'info',
    'Обрезка ${p.basename(source.path)}: ${width}x$height+$x+$y',
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: ext,
    suffix: '_cropped',
  );
  final staged = File(
    context.workspace.resolveInside(context.workspace.outputDir, 'cropped$ext'),
  );
  await engine.crop(
    source,
    staged,
    width: width,
    height: height,
    x: x,
    y: y,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{
      'width': width,
      'height': height,
      'x': x,
      'y': y,
    },
  );
}

Future<JobOutcome> _rotate(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final degrees = context.intOption('degrees');
  if (degrees == null) {
    throw const EngineException('Не указан угол поворота (degrees).');
  }
  final normalized = ((degrees % 360) + 360) % 360;
  final ext = _sourceExtension(source);
  context.log('info', 'Поворот ${p.basename(source.path)} на $normalized°');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: ext,
    suffix: '_rotated_$normalized',
  );
  final staged = File(
    context.workspace.resolveInside(context.workspace.outputDir, 'rotated$ext'),
  );
  await engine.rotate(
    source,
    staged,
    degrees: normalized,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: await File(committed).length(),
    metrics: <String, Object?>{'degrees': normalized},
  );
}

Future<JobOutcome> _identify(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final info = await engine.identify(source, cancel: context.cancel);
  context.log(
    'info',
    '${info.format} ${info.width}×${info.height}, ${info.colorspace}, тегов: ${info.metadata.length}',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[source.path],
    bytesIn: await source.length(),
    metrics: <String, Object?>{
      'format': info.format,
      'width': info.width,
      'height': info.height,
      'depth': info.depth,
      'colorspace': info.colorspace,
      'has_gps': info.hasGps,
      'metadata': info.metadata,
    },
  );
}

Future<JobOutcome> _deskew(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: '_deskewed',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'deskewed.png',
    ),
  );
  context.log('info', 'Выравнивание наклона ${p.basename(source.path)}');
  await engine.deskew(
    source,
    staged,
    thresholdPercent: (context.intOption('threshold') ?? 40).toDouble(),
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: await File(committed).length(),
  );
}

Future<JobOutcome> _binarize(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: '_bw',
  );
  final staged = File(
    context.workspace.resolveInside(context.workspace.outputDir, 'bw.png'),
  );
  context.log('info', 'Бинаризация ${p.basename(source.path)}');
  await engine.binarize(source, staged, cancel: context.cancel);
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: await File(committed).length(),
  );
}

Future<JobOutcome> _preprocess(
  JobRunContext context,
  ImageEngine engine,
) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final doDeskew = context.boolOption('deskew', fallback: true);
  final doBinarize = context.boolOption('binarize', fallback: true);
  if (!doDeskew && !doBinarize) {
    throw const EngineException(
      'Для предобработки выберите выравнивание и/или бинаризацию.',
    );
  }
  final steps = <String>[
    if (doDeskew) 'выравнивание наклона',
    if (doBinarize) 'бинаризация',
  ];
  context.log(
    'info',
    'Предобработка ${p.basename(source.path)}: ${steps.join(', ')}',
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: '_scan',
  );
  var current = source;
  var step = 0;
  if (doDeskew) {
    step++;
    context.progress(0.15, stage: 'Выравнивание наклона');
    final intermediate = File(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        'preprocess_step1.png',
      ),
    );
    await engine.deskew(
      current,
      intermediate,
      thresholdPercent: (context.intOption('threshold') ?? 40).toDouble(),
      cancel: context.cancel,
    );
    context.cancel.throwIfCancelled();
    current = intermediate;
  }
  File staged;
  if (doBinarize) {
    step++;
    context.progress(doDeskew ? 0.55 : 0.3, stage: 'Бинаризация');
    staged = File(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        'preprocess_step${step}_bw.png',
      ),
    );
    await engine.binarize(current, staged, cancel: context.cancel);
    context.cancel.throwIfCancelled();
  } else {
    staged = current;
  }
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'Предобработка завершена: ${_fmtBytes(bytesIn)} → ${_fmtBytes(bytesOut)}',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{'deskew': doDeskew, 'binarize': doBinarize},
  );
}

Future<JobOutcome> _stitch(JobRunContext context, ImageEngine engine) async {
  final inputs = await _requireInputs(context);
  final horizontal = context.boolOption('horizontal');
  var bytesIn = 0;
  for (final input in inputs) {
    bytesIn += await input.length();
  }
  context.log(
    'info',
    'Склейка ${inputs.length} изображений (${horizontal ? 'горизонтально' : 'вертикально'})',
  );
  context.progress(0.2, stage: 'Подготовка');
  final targetPath = planOutputPath(
    sourcePath: inputs.first.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: horizontal ? '_stitched_h' : '_stitched_v',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'stitched.png',
    ),
  );
  await engine.stitch(
    inputs,
    staged,
    horizontal: horizontal,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'count': inputs.length,
      'horizontal': horizontal,
    },
  );
}

Future<JobOutcome> _contactSheet(
  JobRunContext context,
  ImageEngine engine,
) async {
  final inputs = await _requireInputs(context);
  var bytesIn = 0;
  for (final input in inputs) {
    bytesIn += await input.length();
  }
  final columns = (context.intOption('columns') ?? 4).clamp(1, 20);
  final tileSize = (context.intOption('tileSize') ?? 240).clamp(48, 1024);
  context.log(
    'info',
    'Контактный лист: ${inputs.length} изображений, $columns колонок, плитка ${tileSize}px',
  );
  context.progress(0.2, stage: 'Подготовка');
  final targetPath = planOutputPath(
    sourcePath: inputs.first.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: '_sheet',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'contact_sheet.png',
    ),
  );
  await engine.contactSheet(
    inputs,
    staged,
    columns: columns,
    tileSize: tileSize,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.9, stage: 'Проверка целостности');
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'count': inputs.length,
      'columns': columns,
      'tile_size': tileSize,
    },
  );
}

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}

/// Утилита для чтения результата завершённого задания (outputs из output_json).
List<String> outputsFromJobOutput(String? outputJson) {
  if (outputJson == null || outputJson.trim().isEmpty) return const <String>[];
  try {
    final decoded = jsonDecode(outputJson);
    if (decoded is Map && decoded['outputs'] is List) {
      return (decoded['outputs'] as List)
          .map((item) => item.toString())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
  } on FormatException {
    return const <String>[];
  }
  return const <String>[];
}
