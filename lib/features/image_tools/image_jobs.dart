import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/image/cube_lut.dart';
import '../../core/image/filter_library.dart';
import '../../core/image/image_adjustments.dart';
import '../../core/image/image_collage.dart';
import '../../core/image/image_compare.dart';
import '../../core/image/image_curves.dart';
import '../../core/image/image_encoding.dart';
import '../../core/image/image_grid_splitter.dart';
import '../../core/image/image_id_photo.dart';
import '../../core/image/image_pixel_utils.dart';
import '../../core/image/image_privacy.dart';
import '../../core/image/image_watermark.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../engines/image/imagemagick_engine.dart';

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
  queue.registerHandler('image.split', (context) => _split(context));
  queue.registerHandler('image.adjust', (context) => _adjust(context));
  queue.registerHandler(
    'image.watermark',
    (context) => _watermark(context, engine),
  );
  queue.registerHandler('image.collage', (context) => _collage(context));
  queue.registerHandler('image.compare', (context) => _compare(context));
  queue.registerHandler('image.curves', (context) => _curves(context));
  queue.registerHandler('image.lut', (context) => _lut(context));
  queue.registerHandler('image.filter', (context) => _filter(context));
  queue.registerHandler(
    'image.privacyRedact',
    (context) => _privacyRedact(context),
  );
  queue.registerHandler('image.idPhoto', (context) => _idPhoto(context));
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
  final rawFormat = context.stringOption('format') ?? 'png';
  final format = normalizeImageFormat(rawFormat);
  if (!engine.canEncode(format)) {
    throw EngineException(
      'Формат «$rawFormat» не поддерживается движком изображений. '
      'Доступны: ${engine.outputFormats.join(', ')}.',
    );
  }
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
  final metadataExt = normalizeImageFormat(
    _sourceExtension(source, fallback: '.jpg'),
  );
  if (metadataExt != 'jpg') {
    throw EngineException(
      'Редактирование EXIF поддерживается только для JPEG-файлов '
      '(получен «${p.basename(source.path)}»).',
    );
  }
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
  final rawMode = (context.stringOption('mode') ?? 'fit').trim();
  final mode = normalizeImageResizeMode(rawMode);
  if (!kImageResizeModes.contains(mode)) {
    throw EngineException('Неизвестный режим вписывания: $rawMode');
  }
  final hasWidth = width != null && width > 0;
  final hasHeight = height != null && height > 0;
  final isSideMode = isSideResizeMode(mode);
  if (isSideMode) {
    if (percent != null) {
      throw EngineException(
        'Для режима «$mode» процент масштабирования не используется: '
        'укажите ширину или высоту.',
      );
    }
    if (!hasWidth && !hasHeight) {
      throw EngineException('Для режима «$mode» укажите ширину или высоту.');
    }
  } else if (percent != null) {
    if (percent < 1 || percent > 1000) {
      throw const EngineException(
        'Процент масштабирования должен быть от 1 до 1000.',
      );
    }
  } else if (!hasWidth && !hasHeight) {
    throw const EngineException(
      'Не указаны ширина и/или высота изменения размера.',
    );
  } else if (mode != 'fit' && (!hasWidth || !hasHeight)) {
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

int _requireIntOption(
  JobRunContext context,
  String key, {
  required String missingMessage,
  required String invalidMessage,
}) {
  final raw = context.input[key];
  if (raw == null || (raw is String && raw.trim().isEmpty)) {
    throw EngineException(missingMessage);
  }
  if (raw is int) return raw;
  if (raw is num) {
    if (!raw.isFinite || raw != raw.roundToDouble()) {
      throw EngineException(invalidMessage);
    }
    return raw.toInt();
  }
  final parsed = int.tryParse('$raw'.trim());
  if (parsed == null) {
    throw EngineException(invalidMessage);
  }
  return parsed;
}

int? _optionalQuality(JobRunContext context) {
  final raw = context.input['quality'];
  if (raw == null) return null;
  if (raw is String && raw.trim().isEmpty) return null;
  int? value;
  if (raw is int) {
    value = raw;
  } else if (raw is num) {
    if (!raw.isFinite || raw != raw.roundToDouble()) {
      throw const EngineException(
        'Качество должно быть целым числом в диапазоне 1–100.',
      );
    }
    value = raw.toInt();
  } else {
    value = int.tryParse('$raw'.trim());
  }
  if (value == null) {
    throw const EngineException(
      'Качество должно быть целым числом в диапазоне 1–100.',
    );
  }
  _validateQuality(value);
  return value;
}

double? _optionalNumberOption(JobRunContext context, String key, String label) {
  final raw = context.input[key];
  if (raw == null) return null;
  if (raw is num) {
    if (!raw.isFinite) {
      throw EngineException(
        'Параметр «$label» должен быть числом в допустимом диапазоне.',
      );
    }
    return raw.toDouble();
  }
  final text = '$raw'.trim();
  if (text.isEmpty) return null;
  final parsed = double.tryParse(text.replaceAll(',', '.'));
  if (parsed == null || !parsed.isFinite) {
    throw EngineException(
      'Параметр «$label» должен быть числом в допустимом диапазоне.',
    );
  }
  return parsed;
}

List<double>? _optionalPercentages(JobRunContext context, String key) {
  final raw = context.input[key];
  if (raw == null) return null;
  if (raw is List) {
    if (raw.isEmpty) return null;
    final values = <double>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is num) {
        values.add(item.toDouble());
      } else if (item is String) {
        final parsed = double.tryParse(item.trim().replaceAll(',', '.'));
        if (parsed == null) {
          throw EngineException(
            'Элемент ${i + 1} поля «$key» должен быть числом.',
          );
        }
        values.add(parsed);
      } else {
        throw EngineException(
          'Элемент ${i + 1} поля «$key» должен быть числом.',
        );
      }
    }
    return values;
  }
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final values = <double>[];
    for (final part in text.split(RegExp(r'[/;,\s]+'))) {
      final token = part.trim();
      if (token.isEmpty) continue;
      final parsed = double.tryParse(token);
      if (parsed == null) {
        throw EngineException(
          'Поле «$key» содержит некорректное число «$token».',
        );
      }
      values.add(parsed);
    }
    return values.isEmpty ? null : values;
  }
  throw EngineException('Поле «$key» должно быть списком чисел.');
}

Future<JobOutcome> _split(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final rows = _requireIntOption(
    context,
    'rows',
    missingMessage: 'Не указано число строк (rows).',
    invalidMessage: 'Число строк (rows) должно быть целым числом.',
  );
  final columns = _requireIntOption(
    context,
    'columns',
    missingMessage: 'Не указано число колонок (columns).',
    invalidMessage: 'Число колонок (columns) должно быть целым числом.',
  );
  ImageGridSplitter.validateGrid(rows, columns);
  final rowPercentages = _optionalPercentages(context, 'rowPercentages');
  final columnPercentages = _optionalPercentages(context, 'columnPercentages');
  ImageGridSplitter.validatePercentages(
    rowPercentages,
    expectedCount: rows,
    key: 'rowPercentages',
    partLabel: 'строк',
  );
  ImageGridSplitter.validatePercentages(
    columnPercentages,
    expectedCount: columns,
    key: 'columnPercentages',
    partLabel: 'колонок',
  );
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final sourceExt = _sourceExtension(source, fallback: '');
  resolveImageOutputFormat(sourceExtension: sourceExt, requested: formatRaw);
  context.log(
    'info',
    'Разрезание ${p.basename(source.path)}: сетка $rows×$columns'
        '${formatRaw == 'keep' ? '' : ' → $formatRaw'}',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final inputBytes = await source.readAsBytes();
  context.cancel.throwIfCancelled();
  context.progress(0.15, stage: 'Разрезание на фрагменты');
  final result = await OffloadTasks.imageSplit(
    context.offload,
    imageBytes: inputBytes,
    sourceExtension: sourceExt,
    rows: rows,
    columns: columns,
    rowPercentages: rowPercentages,
    columnPercentages: columnPercentages,
    format: formatRaw,
    quality: quality,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  final outputDir = context.stringOption('outputDir');
  final outputs = <String>[];
  final tileSizes = <String>[];
  var bytesOut = 0;
  var index = 0;
  for (final tile in result.tiles) {
    context.cancel.throwIfCancelled();
    index++;
    final targetPath = planOutputPath(
      sourcePath: source.path,
      outputDir: outputDir,
      extension: '.${result.extension}',
      suffix: '_split_r${tile.row}_c${tile.column}',
    );
    final staged = File(
      context.workspace.resolveInside(
        context.workspace.outputDir,
        'split_r${tile.row}_c${tile.column}.${result.extension}',
      ),
    );
    await staged.writeAsBytes(tile.bytes, flush: true);
    final committed = await _commitResult(
      context,
      staged: staged,
      targetPath: targetPath,
    );
    outputs.add(committed);
    bytesOut += await File(committed).length();
    tileSizes.add('${tile.width}x${tile.height}');
    context.progress(
      0.25 + 0.7 * (index / result.tiles.length),
      stage: 'Сохранение фрагмента $index/${result.tiles.length}',
    );
  }
  context.cancel.throwIfCancelled();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'tiles': result.tiles.length,
      'rows': rows,
      'columns': columns,
      'format': result.format,
      'extension': result.extension,
      'quality': quality,
      'source_width': result.sourceWidth,
      'source_height': result.sourceHeight,
      'widths': result.columnWidths,
      'heights': result.rowHeights,
      'tile_sizes': tileSizes,
    },
  );
}

Future<JobOutcome> _adjust(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final preset =
      context.stringOption('preset') ?? ImageAdjustments.neutralPreset;
  final brightness = _optionalNumberOption(context, 'brightness', 'Яркость');
  final contrast = _optionalNumberOption(context, 'contrast', 'Контрастность');
  final saturation = _optionalNumberOption(
    context,
    'saturation',
    'Насыщенность',
  );
  final gamma = _optionalNumberOption(context, 'gamma', 'Гамма');
  final exposure = _optionalNumberOption(context, 'exposure', 'Экспозиция');
  final hue = _optionalNumberOption(context, 'hue', 'Оттенок');
  final normalizedPreset = ImageAdjustments.validate(
    preset: preset,
    brightness: brightness,
    contrast: contrast,
    saturation: saturation,
    gamma: gamma,
    exposure: exposure,
    hue: hue,
  );
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final sourceExt = _sourceExtension(source, fallback: '');
  resolveImageOutputFormat(sourceExtension: sourceExt, requested: formatRaw);
  final manualSummary = <String>[
    if (brightness != null && brightness != 0) 'яркость $brightness',
    if (contrast != null && contrast != 0) 'контраст $contrast',
    if (saturation != null && saturation != 1) 'насыщенность $saturation',
    if (gamma != null && gamma != 1) 'гамма $gamma',
    if (exposure != null && exposure != 0) 'экспозиция $exposure',
    if (hue != null && hue != 0) 'оттенок $hue°',
  ];
  context.log(
    'info',
    'Коррекция ${p.basename(source.path)}: '
        '${<String>[if (normalizedPreset != ImageAdjustments.neutralPreset) normalizedPreset, ...manualSummary].join(', ')}',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final inputBytes = await source.readAsBytes();
  context.cancel.throwIfCancelled();
  context.progress(0.2, stage: 'Обработка изображения');
  final result = await OffloadTasks.imageAdjust(
    context.offload,
    imageBytes: inputBytes,
    sourceExtension: sourceExt,
    preset: normalizedPreset,
    brightness: brightness,
    contrast: contrast,
    saturation: saturation,
    gamma: gamma,
    exposure: exposure,
    hue: hue,
    format: formatRaw,
    quality: quality,
    cancel: context.cancel,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.${result.extension}',
    suffix: '_adjusted',
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'adjusted.${result.extension}',
    ),
  );
  await staged.writeAsBytes(result.bytes, flush: true);
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  context.cancel.throwIfCancelled();
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'preset': normalizedPreset,
      'format': result.format,
      'extension': result.extension,
      'quality': quality,
      'width': result.width,
      'height': result.height,
      'brightness': brightness,
      'contrast': contrast,
      'saturation': saturation,
      'gamma': gamma,
      'exposure': exposure,
      'hue': hue,
    },
  );
}

int? _optionalIntOption(JobRunContext context, String key, String label) {
  final raw = context.input[key];
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) {
    if (!raw.isFinite || raw != raw.roundToDouble()) {
      throw EngineException('Параметр «$label» должен быть целым числом.');
    }
    return raw.toInt();
  }
  final text = '$raw'.trim();
  if (text.isEmpty) return null;
  final parsed = int.tryParse(text);
  if (parsed == null) {
    throw EngineException('Параметр «$label» должен быть целым числом.');
  }
  return parsed;
}

/// Кодирует [image] в формат [resolved], пишет во временный каталог задания и
/// атомарно коммитит результат с суффиксом [suffix].
Future<String> _encodeAndCommit(
  JobRunContext context, {
  required File source,
  required img.Image image,
  required ResolvedImageFormat resolved,
  required String suffix,
  required int? quality,
}) async {
  final bytes = encodeImageOutput(
    image,
    format: resolved.format,
    quality: quality,
  );
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.${resolved.extension}',
    suffix: suffix,
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      '${suffix}_staged.${resolved.extension}',
    ),
  );
  await staged.writeAsBytes(bytes, flush: true);
  context.cancel.throwIfCancelled();
  return _commitResult(context, staged: staged, targetPath: targetPath);
}

Future<JobOutcome> _watermark(JobRunContext context, ImageEngine engine) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final text = context.stringOption('text');
  final watermarkImagePath = context.stringOption('watermarkImage');
  if (text == null && watermarkImagePath == null) {
    throw const EngineException(
      'Укажите текст (text) или файл изображения (watermarkImage) '
      'для водяного знака.',
    );
  }
  File? watermarkFile;
  if (watermarkImagePath != null) {
    watermarkFile = File(watermarkImagePath);
    if (!await watermarkFile.exists()) {
      throw EngineException(
        'Файл изображения водяного знака не найден: $watermarkImagePath',
      );
    }
  }
  final options = ImageWatermark.validateOptions(
    position: context.stringOption('position'),
    opacity: _optionalNumberOption(context, 'opacity', 'Прозрачность'),
    scale: _optionalNumberOption(context, 'scale', 'Масштаб'),
    rotation: _optionalNumberOption(context, 'rotation', 'Поворот'),
    margin: _optionalIntOption(context, 'margin', 'Отступ'),
  );
  final fontSize = ImageWatermark.validateFontSize(
    _optionalIntOption(context, 'fontSize', 'Размер шрифта'),
  );
  final color = parseHexColor(
    context.input['color'],
    label: 'Цвет',
    fallback: rgbWhite,
  );
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final resolved = resolveImageOutputFormat(
    sourceExtension: _sourceExtension(source, fallback: ''),
    requested: formatRaw,
  );
  final layers = <String>[
    if (text != null) 'текст',
    if (watermarkFile != null) 'изображение',
  ];
  context.log(
    'info',
    'Водяной знак ${p.basename(source.path)}: ${layers.join(' + ')}, '
        'позиция ${watermarkPositionName(options.position)}, '
        'прозрачность ${options.opacity.round()}%',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final base = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  var result = base;
  if (text != null) {
    context.progress(0.2, stage: 'Подготовка текста');
    final label = await _renderWatermarkTextLayer(
      context,
      engine,
      text: text,
      fontSize: fontSize,
      color: color,
    );
    context.cancel.throwIfCancelled();
    context.progress(0.45, stage: 'Наложение текста');
    final layer = ImageWatermark.prepareTextLayer(base, label, options);
    result = ImageWatermark.apply(result, layer, options);
    context.cancel.throwIfCancelled();
  }
  if (watermarkFile != null) {
    context.progress(0.6, stage: 'Подготовка изображения знака');
    final watermarkImage = decodeImageBytes(await watermarkFile.readAsBytes());
    context.cancel.throwIfCancelled();
    context.progress(0.75, stage: 'Наложение знака');
    final layer = ImageWatermark.prepareImageLayer(
      base,
      watermarkImage,
      options,
    );
    result = ImageWatermark.apply(result, layer, options);
    context.cancel.throwIfCancelled();
  }
  context.progress(0.9, stage: 'Сохранение результата');
  final committed = await _encodeAndCommit(
    context,
    source: source,
    image: result,
    resolved: resolved,
    suffix: '_watermark',
    quality: quality,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'position': watermarkPositionName(options.position),
      'opacity': options.opacity,
      'scale': options.scale,
      'rotation': options.rotation,
      'font_size': text != null ? fontSize : null,
      'margin': options.margin,
      'color': color.hex,
      'has_text': text != null,
      'has_image': watermarkFile != null,
      'width': result.width,
      'height': result.height,
      'format': resolved.format,
      'extension': resolved.extension,
      'quality': quality,
    },
  );
}

Future<img.Image> _renderWatermarkTextLayer(
  JobRunContext context,
  ImageEngine engine, {
  required String text,
  required int fontSize,
  required RgbColor color,
}) async {
  if (engine is ImageMagickEngine && engine.isInstalled) {
    final fontPath = resolveWatermarkFontPath();
    if (fontPath != null) {
      final labelFile = File(
        context.workspace.resolveInside(
          context.workspace.outputDir,
          'watermark_label.png',
        ),
      );
      await engine.renderTextLabel(
        labelFile,
        text: text,
        fontPath: fontPath,
        fontSize: fontSize,
        colorHex: color.hex,
        cancel: context.cancel,
      );
      context.cancel.throwIfCancelled();
      return decodeImageBytes(await labelFile.readAsBytes());
    }
    if (ImageWatermark.isAsciiText(text)) {
      return ImageWatermark.renderAsciiTextLayer(
        text,
        fontSize: fontSize,
        color: color,
      );
    }
    throw const EngineException(
      'Не найден TTF-шрифт с поддержкой кириллицы для ImageMagick '
      '(assets/fonts/Roboto-Regular.ttf). Задайте переменную окружения '
      'OMNIFORGE_WATERMARK_FONT или используйте изображение водяного знака.',
    );
  }
  if (!ImageWatermark.isAsciiText(text)) {
    throw const EngineException(
      'Текстовый водяной знак с кириллицей требует ImageMagick '
      '(engines/magick.exe) и TTF-шрифт. Установите движок '
      '(scripts/fetch_engines.ps1) или задайте watermarkImage.',
    );
  }
  return ImageWatermark.renderAsciiTextLayer(
    text,
    fontSize: fontSize,
    color: color,
  );
}

Future<JobOutcome> _collage(JobRunContext context) async {
  final inputs = await _requireInputs(context, minCount: 1);
  var bytesIn = 0;
  for (final input in inputs) {
    bytesIn += await input.length();
  }
  final columns =
      _optionalIntOption(context, 'columns', 'Число колонок') ??
      ImageCollage.defaultColumns;
  checkIntRange(
    columns,
    ImageCollage.minColumns,
    ImageCollage.maxColumns,
    'Число колонок',
  );
  final spacing =
      _optionalIntOption(context, 'spacing', 'Отступ') ??
      ImageCollage.defaultSpacing;
  checkIntRange(
    spacing,
    ImageCollage.minSpacing,
    ImageCollage.maxSpacing,
    'Отступ',
  );
  final cellSize =
      _optionalIntOption(context, 'cellSize', 'Размер ячейки') ??
      ImageCollage.defaultCellSize;
  checkIntRange(
    cellSize,
    ImageCollage.minCellSize,
    ImageCollage.maxCellSize,
    'Размер ячейки',
  );
  final background = parseHexColor(
    context.input['background'],
    label: 'Фон',
    fallback: rgbWhite,
  );
  final fit = ImageCollage.normalizeFit(context.input['fit']);
  final formatRaw = context.stringOption('format') ?? 'jpg';
  final format = normalizeImageExtension(formatRaw);
  if (!kSelectableImageOutputFormats.contains(format)) {
    throw EngineException(
      'Формат «$formatRaw» не поддерживается. Доступны: jpg, png, webp.',
    );
  }
  final quality = _optionalQuality(context) ?? defaultImageEncodeQuality;
  context.log(
    'info',
    'Коллаж: ${inputs.length} изображений, колонок $columns, '
        'ячейка $cellSize px, отступ $spacing px ($fit), '
        'фон ${background.hex}',
  );
  context.progress(0.05, stage: 'Чтение изображений');
  final images = <img.Image>[];
  for (var i = 0; i < inputs.length; i++) {
    context.cancel.throwIfCancelled();
    images.add(decodeImageBytes(await inputs[i].readAsBytes()));
    context.progress(
      0.05 + 0.55 * ((i + 1) / inputs.length),
      stage: 'Чтение изображения ${i + 1}/${inputs.length}',
    );
  }
  context.cancel.throwIfCancelled();
  context.progress(0.7, stage: 'Сборка коллажа');
  final result = ImageCollage.compose(
    images,
    columns: columns,
    spacing: spacing,
    background: background,
    cellSize: cellSize,
    fit: fit,
  );
  final rows = ImageCollage.rowsFor(inputs.length, columns);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final targetPath = planOutputPath(
    sourcePath: inputs.first.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.$format',
    suffix: '_collage',
  );
  final encoded = encodeImageOutput(result, format: format, quality: quality);
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'collage_staged.$format',
    ),
  );
  await staged.writeAsBytes(encoded, flush: true);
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
      'inputs': inputs.length,
      'columns': columns,
      'rows': rows,
      'tile_w': cellSize,
      'tile_h': cellSize,
      'width': result.width,
      'height': result.height,
      'spacing': spacing,
      'cell_size': cellSize,
      'fit': fit,
      'background': background.hex,
      'format': format,
      'quality': quality,
    },
  );
}

Future<JobOutcome> _compare(JobRunContext context) async {
  final rawInputs = context.input['inputs'];
  final files = <File>[];
  if (rawInputs is List) {
    for (final item in rawInputs) {
      final path = '$item'.trim();
      if (path.isNotEmpty) files.add(File(path));
    }
    if (files.length != 2) {
      throw EngineException(
        'Для сравнения нужно ровно 2 изображения '
        '(передано ${files.length}).',
      );
    }
  } else {
    final sourcePath = context.sourcePath;
    if (sourcePath == null) {
      throw const EngineException('Не указан первый файл сравнения (source).');
    }
    files.add(File(sourcePath));
    final comparePath = context.stringOption('compareWith');
    if (comparePath == null) {
      throw const EngineException(
        'Укажите второй файл (compareWith) или список inputs из двух '
        'изображений.',
      );
    }
    files.add(File(comparePath));
  }
  for (final file in files) {
    if (!await file.exists()) {
      throw EngineException('Исходный файл не найден: ${file.path}');
    }
  }
  final mode = parseImageCompareMode(context.stringOption('mode'));
  final tolerance =
      _optionalIntOption(context, 'tolerance', 'Порог различий') ?? 0;
  checkIntRange(tolerance, 0, 255, 'Порог различий');
  var bytesIn = 0;
  for (final file in files) {
    bytesIn += await file.length();
  }
  context.log(
    'info',
    'Сравнение ${p.basename(files[0].path)} и ${p.basename(files[1].path)} '
        '(${imageCompareModeName(mode)})',
  );
  context.progress(0.05, stage: 'Чтение изображений');
  final first = decodeImageBytes(await files[0].readAsBytes());
  final second = decodeImageBytes(await files[1].readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.4, stage: 'Сравнение');
  final result = ImageCompare.compare(
    first,
    second,
    mode: mode,
    tolerance: tolerance,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.8, stage: 'Сохранение результата');
  final suffix = mode == ImageCompareMode.difference ? '_diff' : '_compare';
  final targetPath = planOutputPath(
    sourcePath: files[0].path,
    outputDir: context.stringOption('outputDir'),
    extension: '.png',
    suffix: suffix,
  );
  final encoded = encodeImageOutput(result.output, format: 'png');
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'compare_staged.png',
    ),
  );
  await staged.writeAsBytes(encoded, flush: true);
  context.cancel.throwIfCancelled();
  final committed = await _commitResult(
    context,
    staged: staged,
    targetPath: targetPath,
  );
  final bytesOut = await File(committed).length();
  context.log(
    'info',
    'Различий: ${result.differentPixels} px '
        '(${result.differentPercent.toStringAsFixed(2)}%), '
        'средняя разница ${result.meanAbsDiff.toStringAsFixed(2)}',
  );
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'mode': imageCompareModeName(mode),
      'width': result.width,
      'height': result.height,
      'different_pixels': result.differentPixels,
      'different_percent': result.differentPercent,
      'mean_abs_diff': result.meanAbsDiff,
      'max_abs_diff': result.maxAbsDiff,
      'tolerance': tolerance,
      'source_width_a': result.sourceWidthA,
      'source_height_a': result.sourceHeightA,
      'source_width_b': result.sourceWidthB,
      'source_height_b': result.sourceHeightB,
      'output_width': result.output.width,
      'output_height': result.output.height,
    },
  );
}

Future<JobOutcome> _curves(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final channel = ImageCurves.normalizeChannel(context.input['channel']);
  final points = ImageCurves.parsePoints(context.input['points']);
  final black =
      _optionalNumberOption(context, 'black', 'Чёрная точка') ??
      ImageCurves.defaultBlack;
  final white =
      _optionalNumberOption(context, 'white', 'Белая точка') ??
      ImageCurves.defaultWhite;
  final gamma =
      _optionalNumberOption(context, 'gamma', 'Гамма') ??
      ImageCurves.defaultGamma;
  ImageCurves.validateLevels(black: black, white: white, gamma: gamma);
  final identity =
      points == null &&
      black == ImageCurves.defaultBlack &&
      white == ImageCurves.defaultWhite &&
      gamma == ImageCurves.defaultGamma;
  if (identity) {
    throw const EngineException(
      'Не заданы параметры кривых: укажите points, black/white или gamma.',
    );
  }
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final resolved = resolveImageOutputFormat(
    sourceExtension: _sourceExtension(source, fallback: ''),
    requested: formatRaw,
  );
  context.log(
    'info',
    'Кривые ${p.basename(source.path)}: канал $channel, '
        'точек ${points?.length ?? 0}, гамма ${formatRangeNumber(gamma)}',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final decoded = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.35, stage: 'Применение кривых');
  final result = ImageCurves.apply(
    decoded,
    channel: channel,
    points: points,
    black: black,
    white: white,
    gamma: gamma,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final committed = await _encodeAndCommit(
    context,
    source: source,
    image: result,
    resolved: resolved,
    suffix: '_curves',
    quality: quality,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'channel': channel,
      'points': ImageCurves.formatPoints(points),
      'points_count': points?.length ?? 0,
      'black': black,
      'white': white,
      'gamma': gamma,
      'width': result.width,
      'height': result.height,
      'format': resolved.format,
      'extension': resolved.extension,
      'quality': quality,
    },
  );
}

Future<JobOutcome> _lut(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final lutPath = context.stringOption('lutPath');
  if (lutPath == null) {
    throw const EngineException('Не указан путь к файлу LUT (lutPath).');
  }
  if (await FileSystemEntity.isDirectory(lutPath)) {
    throw EngineException('Путь LUT указывает на каталог, а не файл: $lutPath');
  }
  final lutFile = File(lutPath);
  if (!await lutFile.exists()) {
    throw EngineException('Файл LUT не найден: $lutPath');
  }
  final lutBytes = await lutFile.length();
  if (lutBytes > CubeLut.maxFileBytes) {
    throw EngineException(
      'Файл LUT слишком большой: $lutBytes Б (лимит 16 МБ).',
    );
  }
  final intensity =
      _optionalNumberOption(context, 'intensity', 'Интенсивность') ?? 100;
  checkDoubleRange(intensity, 0, 100, 'Интенсивность');
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final resolved = resolveImageOutputFormat(
    sourceExtension: _sourceExtension(source, fallback: ''),
    requested: formatRaw,
  );
  context.log(
    'info',
    'LUT ${p.basename(lutPath)} → ${p.basename(source.path)} '
        '(интенсивность ${formatRangeNumber(intensity)}%)',
  );
  context.progress(0.1, stage: 'Чтение LUT');
  final lut = CubeLut.parseBytes(await lutFile.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.3, stage: 'Чтение изображения');
  final decoded = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.5, stage: 'Применение LUT ${lut.size}³');
  final result = lut.apply(decoded, intensity: intensity / 100);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final committed = await _encodeAndCommit(
    context,
    source: source,
    image: result,
    resolved: resolved,
    suffix: '_lut',
    quality: quality,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'lut_size': lut.size,
      'intensity': intensity,
      'title': lut.title,
      'width': result.width,
      'height': result.height,
      'format': resolved.format,
      'extension': resolved.extension,
      'quality': quality,
    },
  );
}

Future<JobOutcome> _filter(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final presetRaw = context.stringOption('preset');
  if (presetRaw == null) {
    throw const EngineException('Не указан фильтр (preset).');
  }
  final preset = ImageFilterLibrary.normalizePreset(presetRaw);
  final strength =
      _optionalIntOption(context, 'strength', 'Сила эффекта') ?? 100;
  checkIntRange(strength, 0, 100, 'Сила эффекта');
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final resolved = resolveImageOutputFormat(
    sourceExtension: _sourceExtension(source, fallback: ''),
    requested: formatRaw,
  );
  context.log(
    'info',
    'Фильтр ${p.basename(source.path)}: $preset '
        '(${ImageFilterLibrary.presetTitles[preset] ?? preset}), '
        'сила $strength%',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final decoded = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.35, stage: 'Применение фильтра');
  final result = ImageFilterLibrary.apply(
    decoded,
    preset: preset,
    strength: strength,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final committed = await _encodeAndCommit(
    context,
    source: source,
    image: result,
    resolved: resolved,
    suffix: '_$preset',
    quality: quality,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'preset': preset,
      'preset_title': ImageFilterLibrary.presetTitles[preset],
      'strength': strength,
      'width': result.width,
      'height': result.height,
      'format': resolved.format,
      'extension': resolved.extension,
      'quality': quality,
    },
  );
}

Future<JobOutcome> _privacyRedact(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final regions = parsePrivacyRegions(context.input['regions']);
  if (regions.isEmpty) {
    throw const EngineException('Не заданы области приватности (regions).');
  }
  final formatRaw = context.stringOption('format') ?? 'keep';
  final quality = _optionalQuality(context);
  final resolved = resolveImageOutputFormat(
    sourceExtension: _sourceExtension(source, fallback: ''),
    requested: formatRaw,
  );
  final modes = regions
      .map((region) => privacyModeName(region.mode))
      .toList(growable: false);
  final modeCounts = <String, int>{};
  for (final mode in modes) {
    modeCounts[mode] = (modeCounts[mode] ?? 0) + 1;
  }
  context.log(
    'info',
    'Редакция приватности ${p.basename(source.path)}: '
        'областей ${regions.length} '
        '(${modeCounts.entries.map((entry) => '${entry.key}: ${entry.value}').join(', ')})',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final decoded = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.35, stage: 'Редакция областей');
  final result = ImagePrivacyRedactor.apply(decoded, regions);
  context.cancel.throwIfCancelled();
  context.progress(0.85, stage: 'Сохранение результата');
  final committed = await _encodeAndCommit(
    context,
    source: source,
    image: result,
    resolved: resolved,
    suffix: '_redacted',
    quality: quality,
  );
  final bytesOut = await File(committed).length();
  context.progress(1.0, stage: 'Готово');
  return JobOutcome(
    outputs: <String>[committed],
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'regions': regions.length,
      'modes': modes,
      'mode_counts': modeCounts,
      'width': result.width,
      'height': result.height,
      'format': resolved.format,
      'extension': resolved.extension,
      'quality': quality,
    },
  );
}

Future<JobOutcome> _idPhoto(JobRunContext context) async {
  final source = await _requireSource(context);
  final bytesIn = await source.length();
  final preset = IdPhotoPreset.parse(context.input['preset']);
  final dpi =
      _optionalIntOption(context, 'dpi', 'DPI') ?? IdPhotoMaker.defaultDpi;
  checkIntRange(dpi, IdPhotoMaker.minDpi, IdPhotoMaker.maxDpi, 'DPI');
  final offsetX = _optionalNumberOption(context, 'offsetX', 'Сдвиг по X') ?? 0;
  final offsetY = _optionalNumberOption(context, 'offsetY', 'Сдвиг по Y') ?? 0;
  checkDoubleRange(
    offsetX,
    IdPhotoMaker.minOffset,
    IdPhotoMaker.maxOffset,
    'Сдвиг по X',
  );
  checkDoubleRange(
    offsetY,
    IdPhotoMaker.minOffset,
    IdPhotoMaker.maxOffset,
    'Сдвиг по Y',
  );
  final backgroundRaw = context.input['background'];
  final backgroundText = backgroundRaw == null ? '' : '$backgroundRaw'.trim();
  if (backgroundText.isNotEmpty) {
    throw const EngineException(
      'Замена фона (background) не поддерживается: маттинг отсутствует. '
      'Уберите параметр background.',
    );
  }
  final formatRaw = context.stringOption('format') ?? 'jpg';
  final format = normalizeImageExtension(formatRaw);
  if (!kSelectableImageOutputFormats.contains(format)) {
    throw EngineException(
      'Формат «$formatRaw» не поддерживается. Доступны: jpg, png, webp.',
    );
  }
  final quality =
      _optionalIntOption(context, 'quality', 'Качество') ??
      IdPhotoMaker.defaultQuality;
  checkIntRange(
    quality,
    IdPhotoMaker.minQuality,
    IdPhotoMaker.maxQuality,
    'Качество',
  );
  context.log(
    'info',
    'Фото на документ ${p.basename(source.path)}: пресет ${preset.id} '
        '(${preset.title}), $dpi DPI',
  );
  context.progress(0.05, stage: 'Чтение изображения');
  final decoded = decodeImageBytes(await source.readAsBytes());
  context.cancel.throwIfCancelled();
  context.progress(0.4, stage: 'Кадрирование и масштабирование');
  final result = IdPhotoMaker.compose(
    decoded,
    preset: preset,
    dpi: dpi,
    offsetX: offsetX,
    offsetY: offsetY,
  );
  context.cancel.throwIfCancelled();
  context.progress(0.8, stage: 'Сохранение результата');
  final targetPath = planOutputPath(
    sourcePath: source.path,
    outputDir: context.stringOption('outputDir'),
    extension: '.$format',
    suffix: '_idphoto',
  );
  final encoded = encodeImageOutput(
    result.image,
    format: format,
    quality: quality,
  );
  final staged = File(
    context.workspace.resolveInside(
      context.workspace.outputDir,
      'idphoto_staged.$format',
    ),
  );
  await staged.writeAsBytes(encoded, flush: true);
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
      'preset': preset.id,
      'preset_title': preset.title,
      'width': result.width,
      'height': result.height,
      'dpi': dpi,
      'offset_x': result.offsetX,
      'offset_y': result.offsetY,
      'crop_x': result.cropX,
      'crop_y': result.cropY,
      'crop_width': result.cropWidth,
      'crop_height': result.cropHeight,
      'source_width': result.sourceWidth,
      'source_height': result.sourceHeight,
      'format': format,
      'quality': quality,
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
