import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'image_engine.dart';

export 'image_engine.dart';

/// Адаптер ImageMagick 7 (`magick.exe`) — обработка растровой и векторной графики,
/// метаданные EXIF/IPTC/XMP, сжатие до целевого веса, склейка, контактные листы,
/// выравнивание наклона и бинаризация сканов.
class ImageMagickEngine implements ImageEngine {
  ImageMagickEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.defaultTimeout = const Duration(minutes: 3),
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration defaultTimeout;

  @override
  String get id => 'imagemagick';

  @override
  String get displayName => 'ImageMagick';

  @override
  EngineKind get kind => EngineKind.image;

  String get executable => paths.executablePath('magick.exe');

  @override
  bool get isInstalled => File(executable).existsSync();

  @override
  List<String> get supportedInputExtensions => kCommonImageExtensions;

  @override
  List<String> get outputFormats => const <String>[
    'jpg',
    'png',
    'webp',
    'avif',
    'tiff',
    'bmp',
    'gif',
    'jxl',
  ];

  @override
  List<String> get compressFormats => const <String>[
    'jpg',
    'webp',
    'png',
    'avif',
  ];

  @override
  bool canEncode(String normalizedFormat) {
    const encodable = <String>{
      'jpg',
      'png',
      'webp',
      'avif',
      'tiff',
      'bmp',
      'gif',
      'jxl',
      'ico',
      'tga',
      'ppm',
      'pgm',
      'pbm',
      'pcx',
      'dds',
      'qoi',
      'psd',
      'exr',
      'hdr',
      'jp2',
    };
    return encodable.contains(normalizeImageFormat(normalizedFormat));
  }

  @override
  Future<EngineHealth> probe() async {
    final file = File(executable);
    if (!file.existsSync()) {
      return EngineHealth.unavailable(
        id,
        message: 'Бинарник magick.exe не найден в ${paths.enginesDir.path}',
        path: file.path,
      );
    }
    try {
      final result = await _run(<String>[
        '--version',
      ], timeout: const Duration(seconds: 20));
      final output = '${result.stdout}\n${result.stderr}';
      final match = RegExp(r'ImageMagick\s+([\w.\-]+)').firstMatch(output);
      final version = match?.group(1);
      return EngineHealth(
        engineId: id,
        available: true,
        version: version ?? 'unknown',
        path: file.path,
        message: 'готов',
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        id,
        message: error.message,
        path: file.path,
      );
    }
  }

  Future<ProcessResult> _run(
    List<String> arguments, {
    CancellationToken? cancel,
    Duration? timeout,
  }) async {
    if (!isInstalled) {
      throw EngineNotFoundException(id, path: executable);
    }
    cancel?.throwIfCancelled();
    final result = await runner.run(
      ProcessRequest(
        executable: executable,
        arguments: arguments,
        timeout: timeout ?? defaultTimeout,
        maxOutputBytes: 2 * 1024 * 1024,
      ),
      cancel: cancel,
    );
    if (!result.success) {
      final tail = _tail(
        result.stderr.isNotEmpty ? result.stderr : result.stdout,
      );
      throw EngineException(
        'ImageMagick завершился с кодом ${result.exitCode}'
        '${tail.isEmpty ? '' : ': $tail'}',
        exitCode: result.exitCode,
      );
    }
    return result;
  }

  String _tail(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) return '';
    final start = lines.length > 4 ? lines.length - 4 : 0;
    return lines.sublist(start).join(' | ');
  }

  Future<void> _ensureParent(File target) =>
      target.parent.create(recursive: true);

  /// Читает формат/размер/разрешение и метаданные EXIF/IPTC/комментарии.
  @override
  Future<ImageInfo> identify(File file, {CancellationToken? cancel}) async {
    if (!await file.exists()) {
      throw EngineException('Файл изображения не найден: ${file.path}');
    }
    final result = await _run(
      <String>[
        'identify',
        '-format',
        '%m|%w|%h|%z|%[colorspace]|%x|%y|%U',
        file.path,
      ],
      cancel: cancel,
      timeout: const Duration(seconds: 60),
    );
    final line = result.stdout
        .split(RegExp(r'\r?\n'))
        .map((item) => item.trim())
        .firstWhere((item) => item.isNotEmpty, orElse: () => '');
    final parts = line.split('|');
    if (parts.length < 5) {
      throw EngineException(
        'Не удалось разобрать вывод identify для ${p.basename(file.path)}',
      );
    }
    final width = int.tryParse(parts[1]) ?? 0;
    final height = int.tryParse(parts[2]) ?? 0;
    final metadata = <String, String>{};
    for (final tag in <String>['%[EXIF:*]', '%[IPTC:*]']) {
      try {
        final res = await _run(
          <String>['identify', '-format', tag, file.path],
          cancel: cancel,
          timeout: const Duration(seconds: 30),
        );
        for (final row in res.stdout.split(RegExp(r'\r?\n'))) {
          final trimmed = row.trim();
          final eq = trimmed.indexOf('=');
          if (eq <= 0) continue;
          final key = trimmed.substring(0, eq).trim();
          final value = trimmed.substring(eq + 1).trim();
          if (key.toLowerCase().startsWith('exif:') ||
              key.toLowerCase().startsWith('iptc:')) {
            if (value.isNotEmpty) metadata[key] = value;
          }
        }
      } on AppException {
        // Нет блока EXIF/IPTC — это нормально для большинства изображений.
      }
    }
    try {
      final res = await _run(
        <String>['identify', '-format', '%c', file.path],
        cancel: cancel,
        timeout: const Duration(seconds: 20),
      );
      final comment = res.stdout.trim();
      if (comment.isNotEmpty) metadata['comment'] = comment;
    } on AppException {
      // Комментарий отсутствует.
    }
    try {
      final res = await _run(
        <String>['identify', '-format', '%[profiles]', file.path],
        cancel: cancel,
        timeout: const Duration(seconds: 20),
      );
      final profiles = res.stdout.trim();
      if (profiles.isNotEmpty) metadata['profiles'] = profiles;
    } on AppException {
      // Список профилей недоступен.
    }
    final textTags = JpegExifEditor.readTextTags(file);
    for (final entry in textTags.entries) {
      if (entry.value.isEmpty) {
        metadata.remove(entry.key);
      } else {
        metadata[entry.key] = entry.value;
      }
    }
    return ImageInfo(
      format: parts[0].toUpperCase(),
      width: width,
      height: height,
      depth: int.tryParse(parts[3]),
      colorspace: parts[4],
      resolutionX: double.tryParse(parts.length > 5 ? parts[5] : ''),
      resolutionY: double.tryParse(parts.length > 6 ? parts[6] : ''),
      resolutionUnit: parts.length > 7 ? parts[7] : null,
      metadata: metadata,
    );
  }

  /// Конвертация/масштабирование/удаление метаданных одним вызовом.
  @override
  Future<File> convert(
    File source,
    File target, {
    int? maxWidth,
    int? maxHeight,
    int? quality,
    bool stripMetadata = false,
    bool autoOrient = true,
    bool grayscale = false,
    CancellationToken? cancel,
  }) async {
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    await _ensureParent(target);
    final args = <String>[source.path];
    if (autoOrient) args.add('-auto-orient');
    if (maxWidth != null || maxHeight != null) {
      final w = maxWidth != null && maxWidth > 0 ? '$maxWidth' : '';
      final h = maxHeight != null && maxHeight > 0 ? '$maxHeight' : '';
      args.addAll(<String>['-filter', 'Lanczos', '-resize', '${w}x$h>']);
    }
    if (grayscale) args.addAll(<String>['-colorspace', 'Gray']);
    if (quality != null) {
      args.addAll(<String>['-quality', '${quality.clamp(1, 100)}']);
    }
    if (stripMetadata) args.add('-strip');
    args.add(target.path);
    await _run(args, cancel: cancel);
    if (!await target.exists()) {
      throw EngineException('ImageMagick не создал файл ${target.path}');
    }
    return target;
  }

  /// Ресайз: `fit` (вписать), `fill` (заполнить с обрезкой), `pad` (вписать
  /// с полями), `longSide`/`shortSide` (точная длинная/короткая сторона
  /// с сохранением пропорций) или процентное масштабирование; Lanczos-3.
  @override
  Future<File> resize(
    File source,
    File target, {
    int? width,
    int? height,
    bool allowEnlarge = false,
    int? quality,
    String mode = 'fit',
    int? percent,
    CancellationToken? cancel,
  }) async {
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    final hasWidth = width != null && width > 0;
    final hasHeight = height != null && height > 0;
    final normalizedMode = mode.trim().toLowerCase();
    final isLongSide = normalizedMode == 'longside';
    final isShortSide = normalizedMode == 'shortside';
    final isSideMode = isLongSide || isShortSide;
    if (!const <String>{
      'fit',
      'fill',
      'pad',
      'longside',
      'shortside',
    }.contains(normalizedMode)) {
      throw EngineException('Неизвестный режим вписывания: $mode');
    }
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
        'Не заданы размеры для изменения размера изображения.',
      );
    } else if (normalizedMode != 'fit' && (!hasWidth || !hasHeight)) {
      throw const EngineException(
        'Для режимов fill и pad нужно указать и ширину, и высоту.',
      );
    }
    await _ensureParent(target);
    final args = <String>[source.path, '-auto-orient'];
    if (isSideMode) {
      final requested = width != null && width > 0 ? width : (height ?? 0);
      final sourceSize = await _readOrientedSize(source, cancel: cancel);
      final computed = computeSideResizeTarget(
        sourceWidth: sourceSize.width,
        sourceHeight: sourceSize.height,
        target: requested,
        longSide: isLongSide,
        allowEnlarge: allowEnlarge,
      );
      if (computed.width != sourceSize.width ||
          computed.height != sourceSize.height) {
        args.addAll(<String>[
          '-filter',
          'Lanczos',
          '-resize',
          '${computed.width}x${computed.height}!',
        ]);
      }
    } else if (percent != null) {
      args.addAll(<String>['-filter', 'Lanczos', '-resize', '$percent%']);
    } else {
      final w = hasWidth ? '$width' : '';
      final h = hasHeight ? '$height' : '';
      final geometry = '${w}x$h';
      switch (normalizedMode) {
        case 'fit':
          args.addAll(<String>[
            '-filter',
            'Lanczos',
            '-resize',
            allowEnlarge ? geometry : '$geometry>',
          ]);
        case 'fill':
          args.addAll(<String>[
            '-filter',
            'Lanczos',
            '-resize',
            '${w}x$h^',
            '-background',
            'white',
            '-gravity',
            'center',
            '-extent',
            '${w}x$h',
            '+repage',
          ]);
        case 'pad':
          args.addAll(<String>[
            '-filter',
            'Lanczos',
            '-resize',
            allowEnlarge ? geometry : '$geometry>',
            '-background',
            'white',
            '-gravity',
            'center',
            '-extent',
            '${w}x$h',
            '+repage',
          ]);
      }
    }
    if (quality != null) {
      args.addAll(<String>['-quality', '${quality.clamp(1, 100)}']);
    }
    args.add(target.path);
    await _run(args, cancel: cancel);
    if (!await target.exists()) {
      throw EngineException('ImageMagick не создал файл ${target.path}');
    }
    return target;
  }

  Future<({int width, int height})> _readOrientedSize(
    File source, {
    CancellationToken? cancel,
  }) async {
    final result = await _run(
      <String>[source.path, '-auto-orient', '-format', '%w|%h', 'info:'],
      cancel: cancel,
      timeout: const Duration(seconds: 60),
    );
    final line = result.stdout
        .split(RegExp(r'\r?\n'))
        .map((item) => item.trim())
        .firstWhere((item) => item.isNotEmpty, orElse: () => '');
    final parts = line.split('|');
    final width = parts.length == 2 ? int.tryParse(parts[0].trim()) : null;
    final height = parts.length == 2 ? int.tryParse(parts[1].trim()) : null;
    if (width == null || height == null || width <= 0 || height <= 0) {
      throw EngineException(
        'Не удалось определить размеры изображения ${p.basename(source.path)}.',
      );
    }
    return (width: width, height: height);
  }

  @override
  Future<File> crop(
    File source,
    File target, {
    required int width,
    required int height,
    int x = 0,
    int y = 0,
    CancellationToken? cancel,
  }) async {
    if (width <= 0 || height <= 0) {
      throw const EngineException(
        'Ширина и высота обрезки должны быть положительными.',
      );
    }
    await _ensureParent(target);
    await _run(<String>[
      source.path,
      '-auto-orient',
      '-crop',
      '${width}x$height+$x+$y',
      '+repage',
      target.path,
    ], cancel: cancel);
    return target;
  }

  @override
  Future<File> rotate(
    File source,
    File target, {
    required int degrees,
    CancellationToken? cancel,
  }) async {
    await _ensureParent(target);
    await _run(<String>[
      source.path,
      '-auto-orient',
      '-background',
      'white',
      '-rotate',
      '$degrees',
      '-alpha',
      'remove',
      '-alpha',
      'off',
      '+repage',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Полное удаление метаданных (EXIF/IPTC/XMP/комментарии/профили).
  @override
  Future<File> stripMetadata(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _ensureParent(target);
    await _run(<String>[
      source.path,
      '-auto-orient',
      '-strip',
      '+profile',
      '*',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Редактирование тегов EXIF/GPS JPEG (чистый Dart, без перекодирования кадра).
  @override
  Future<File> updateMetadata(
    File source,
    File target, {
    required ExifEditRequest request,
    CancellationToken? cancel,
  }) {
    return JpegExifEditor.updateMetadata(
      source,
      target,
      request: request,
      cancel: cancel,
    );
  }

  /// Выравнивание наклона скана (`-deskew`) на белом фоне.
  @override
  Future<File> deskew(
    File source,
    File target, {
    double thresholdPercent = 40,
    CancellationToken? cancel,
  }) async {
    await _ensureParent(target);
    await _run(<String>[
      source.path,
      '-background',
      'white',
      '-deskew',
      '${thresholdPercent.clamp(1, 80)}%',
      '-strip',
      '+repage',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Адаптивная бинаризация (локальный порог) для контрастного ч/б скана.
  @override
  Future<File> binarize(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _ensureParent(target);
    await _run(<String>[
      source.path,
      '-auto-orient',
      '-colorspace',
      'Gray',
      '-auto-level',
      '-lat',
      '15x15-10%',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Сжатие изображения до строгого лимита [maxBytes]: бинарный поиск качества,
  /// при недостижимости — пропорциональное уменьшение размеров и повтор.
  @override
  Future<CompressResult> compressToSize(
    File source,
    File target, {
    required int maxBytes,
    String format = 'jpg',
    int minQuality = 25,
    int maxQuality = 92,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    if (maxBytes < 1024) {
      throw const EngineException('Целевой размер должен быть не меньше 1 КБ.');
    }
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    final normalized = normalizeImageFormat(format);
    if (!const <String>{'jpg', 'png', 'webp', 'avif'}.contains(normalized)) {
      throw EngineException(
        'Формат «$format» не поддерживается для сжатия до размера.',
      );
    }
    final info = await identify(source, cancel: cancel);
    if (info.width <= 0 || info.height <= 0) {
      throw const EngineException('Не удалось определить размеры изображения.');
    }
    final originalBytes = await source.length();
    await _ensureParent(target);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final candidate = File('${target.path}.try_$stamp.$normalized');
    final best = File('${target.path}.best_$stamp.$normalized');
    var attempts = 0;
    try {
      var scale = 1.0;
      var lastMinQualitySize = 0;
      for (var round = 0; round < 8; round++) {
        cancel?.throwIfCancelled();
        attempts++;
        final w = math.max(32, (info.width * scale).round());
        final h = math.max(32, (info.height * scale).round());
        var lo = minQuality.clamp(1, 100);
        var hi = maxQuality.clamp(lo, 100);
        int? bestQuality;
        int? bestSize;
        if (await best.exists()) await best.delete();
        lastMinQualitySize = 0;
        while (lo <= hi) {
          cancel?.throwIfCancelled();
          final q = ((lo + hi) / 2).round();
          await _run(<String>[
            source.path,
            '-auto-orient',
            '-strip',
            '-filter',
            'Lanczos',
            '-resize',
            '${w}x$h',
            ..._qualityArgs(normalized, q),
            candidate.path,
          ], cancel: cancel);
          final size = await candidate.length();
          lastMinQualitySize = lastMinQualitySize == 0
              ? size
              : math.min(lastMinQualitySize, size);
          if (size <= maxBytes) {
            if (await best.exists()) await best.delete();
            await candidate.copy(best.path);
            bestQuality = q;
            bestSize = size;
            lo = q + 1;
          } else {
            hi = q - 1;
          }
          onProgress?.call(
            ((round + (bestQuality != null ? 0.5 : 0.25)) / 8).clamp(0.0, 0.99),
            'Подбор параметров (${normalized.toUpperCase()}, качество $q)',
          );
        }
        if (bestQuality != null && bestSize != null) {
          if (await target.exists()) await target.delete();
          await best.rename(target.path);
          onProgress?.call(1.0, 'Готово');
          return CompressResult(
            file: target,
            originalBytes: originalBytes,
            outputBytes: bestSize,
            quality: bestQuality,
            width: w,
            height: h,
            attempts: attempts,
          );
        }
        // Даже минимальное качество не уложилось — уменьшаем габариты пропорционально.
        final basis = lastMinQualitySize > 0
            ? lastMinQualitySize
            : maxBytes * 2;
        final factor = math.sqrt(maxBytes / basis) * 0.92;
        final nextScale = scale * factor.clamp(0.35, 0.9).toDouble();
        if (nextScale * math.min(info.width, info.height) < 32) break;
        scale = nextScale;
        onProgress?.call(
          (round / 8 + 0.1).clamp(0.0, 0.95),
          'Уменьшение размеров до ${(scale * 100).round()}%',
        );
      }
      throw EngineException(
        'Не удалось сжать ${p.basename(source.path)} до ${(maxBytes / 1024).round()} КБ '
        '(формат ${normalized.toUpperCase()}).',
      );
    } finally {
      for (final tmp in <File>[candidate, best]) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on Object catch (error) {
          AppLogger.debug(
            'image',
            'Не удалось удалить временный файл ${tmp.path}: $error',
          );
        }
      }
    }
  }

  List<String> _qualityArgs(String format, int quality) {
    switch (format) {
      case 'jpg':
        return <String>[
          '-sampling-factor',
          quality < 80 ? '4:2:0' : '4:4:4',
          '-interlace',
          'Plane',
          '-quality',
          '$quality',
        ];
      case 'webp':
        return <String>['-define', 'webp:method=6', '-quality', '$quality'];
      case 'avif':
        return <String>['-define', 'heic:speed=6', '-quality', '$quality'];
      case 'png':
        return <String>[
          '-define',
          'png:compression-level=9',
          '-quality',
          '$quality',
        ];
      default:
        return <String>['-quality', '$quality'];
    }
  }

  /// Склейка изображений вертикально (`-append`) или горизонтально (`+append`).
  @override
  Future<File> stitch(
    List<File> inputs,
    File target, {
    bool horizontal = false,
    CancellationToken? cancel,
  }) async {
    if (inputs.isEmpty) {
      throw const EngineException('Нет изображений для склейки.');
    }
    for (final input in inputs) {
      if (!await input.exists()) {
        throw EngineException('Файл для склейки не найден: ${input.path}');
      }
    }
    await _ensureParent(target);
    await _run(<String>[
      ...inputs.map((file) => file.path),
      horizontal ? '+append' : '-append',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Контактный лист (сетка превью) через `magick montage`.
  @override
  Future<File> contactSheet(
    List<File> inputs,
    File target, {
    int columns = 4,
    int tileSize = 240,
    CancellationToken? cancel,
  }) async {
    if (inputs.isEmpty) {
      throw const EngineException('Нет изображений для контактного листа.');
    }
    await _ensureParent(target);
    final cols = columns.clamp(1, 20);
    final tile = tileSize.clamp(48, 1024);
    await _run(<String>[
      'montage',
      ...inputs.map((file) => file.path),
      '-thumbnail',
      '${tile}x$tile',
      '-tile',
      '${cols}x',
      '-geometry',
      '+6+6',
      '-background',
      'white',
      target.path,
    ], cancel: cancel);
    return target;
  }

  /// Рендерит текстовую надпись в PNG с прозрачным фоном (водяной знак).
  ///
  /// Текст передаётся ImageMagick через временный UTF-8 файл (`label:@файл`),
  /// поэтому корректно работают кириллица, пробелы, `@` и переводы строк.
  /// Временный файл удаляется в `finally`; при ошибке — [EngineException].
  Future<File> renderTextLabel(
    File target, {
    required String text,
    required String fontPath,
    required int fontSize,
    required String colorHex,
    CancellationToken? cancel,
  }) async {
    if (text.trim().isEmpty) {
      throw const EngineException('Текст водяного знака не может быть пустым.');
    }
    if (fontSize < 8 || fontSize > 512) {
      throw const EngineException(
        'Размер шрифта должен быть в диапазоне 8–512.',
      );
    }
    if (!File(fontPath).existsSync()) {
      throw EngineException('Файл шрифта не найден: $fontPath');
    }
    await _ensureParent(target);
    final scratch = File('${target.path}.label.txt');
    try {
      await scratch.writeAsString(text, flush: true);
      await _run(<String>[
        '-background',
        'none',
        '-fill',
        colorHex,
        '-font',
        fontPath,
        '-pointsize',
        '$fontSize',
        'label:@${scratch.path}',
        target.path,
      ], cancel: cancel);
    } finally {
      try {
        if (await scratch.exists()) await scratch.delete();
      } on Object catch (error) {
        AppLogger.debug(
          'image',
          'Не удалось удалить временный файл надписи ${scratch.path}: $error',
        );
      }
    }
    if (!await target.exists()) {
      throw EngineException('ImageMagick не создал надпись ${target.path}');
    }
    return target;
  }

  /// Диспетчеризация через общий контракт [ProcessingEngineAdapter].
  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    void report(double fraction, [String? stage]) {
      onProgress?.call(
        EngineProgress(percent: (fraction * 100).clamp(0, 100), stage: stage),
      );
    }

    List<File> files() => request.inputs.map(File.new).toList(growable: false);
    final outputDir = request.outputDir;
    File outFile(String name) {
      if (outputDir == null || outputDir.trim().isEmpty) {
        throw const EngineException(
          'Для операции ImageMagick не указан каталог результатов.',
        );
      }
      return File(p.join(outputDir, name));
    }

    switch (request.operation) {
      case 'identify':
        final target = files().first;
        final info = await identify(target, cancel: cancel);
        return EngineResult(
          exitCode: 0,
          outputs: <String>[target.path],
          metadata: <String, Object?>{
            'format': info.format,
            'width': info.width,
            'height': info.height,
            'depth': info.depth,
            'colorspace': info.colorspace,
            'has_gps': info.hasGps,
            'metadata': info.metadata,
            'json': jsonEncode(<String, Object?>{
              'format': info.format,
              'width': info.width,
              'height': info.height,
              'depth': info.depth,
              'colorspace': info.colorspace,
              'metadata': info.metadata,
            }),
          },
        );
      case 'convert':
        final names = (request.options['output_names'] as List?)
            ?.map((e) => '$e')
            .toList();
        final converted = <String>[];
        for (var i = 0; i < files().length; i++) {
          cancel.throwIfCancelled();
          final name = names != null && i < names.length
              ? names[i]
              : '${p.basenameWithoutExtension(files()[i].path)}.${request.options['format'] ?? 'png'}';
          final target = await convert(
            files()[i],
            outFile(name),
            maxWidth: (request.options['max_width'] as num?)?.toInt(),
            maxHeight: (request.options['max_height'] as num?)?.toInt(),
            quality: (request.options['quality'] as num?)?.toInt(),
            stripMetadata: request.options['strip'] == true,
            grayscale: request.options['grayscale'] == true,
            cancel: cancel,
          );
          converted.add(target.path);
          report((i + 1) / files().length, 'convert');
        }
        return EngineResult(exitCode: 0, outputs: converted);
      case 'strip':
        final stripped = <String>[];
        for (var i = 0; i < files().length; i++) {
          cancel.throwIfCancelled();
          final source = files()[i];
          final target = await stripMetadata(
            source,
            outFile(
              '${p.basenameWithoutExtension(source.path)}_clean${p.extension(source.path)}',
            ),
            cancel: cancel,
          );
          stripped.add(target.path);
          report((i + 1) / files().length, 'strip');
        }
        return EngineResult(exitCode: 0, outputs: stripped);
      case 'toSize':
        final target = files().first;
        final maxBytes = (request.options['max_bytes'] as num?)?.toInt();
        if (maxBytes == null || maxBytes <= 0) {
          throw const EngineException(
            'Для сжатия до размера не задан max_bytes.',
          );
        }
        final format = (request.options['format'] ?? 'jpg').toString();
        final ext = normalizeImageFormat(format);
        final result = await compressToSize(
          target,
          outFile('${p.basenameWithoutExtension(target.path)}_compressed.$ext'),
          maxBytes: maxBytes,
          format: format,
          cancel: cancel,
          onProgress: (fraction, stage) => report(fraction, stage),
        );
        return EngineResult(
          exitCode: 0,
          outputs: <String>[result.file.path],
          metrics: <String, Object?>{
            'original_bytes': result.originalBytes,
            'output_bytes': result.outputBytes,
            'quality': result.quality,
            'width': result.width,
            'height': result.height,
            'attempts': result.attempts,
          },
        );
      case 'stitch':
        final target = await stitch(
          files(),
          outFile('stitched_${DateTime.now().millisecondsSinceEpoch}.png'),
          horizontal: request.options['horizontal'] == true,
          cancel: cancel,
        );
        return EngineResult(exitCode: 0, outputs: <String>[target.path]);
      case 'contactSheet':
        final target = await contactSheet(
          files(),
          outFile('contact_sheet_${DateTime.now().millisecondsSinceEpoch}.png'),
          columns: (request.options['columns'] as num?)?.toInt() ?? 4,
          tileSize: (request.options['tile_size'] as num?)?.toInt() ?? 240,
          cancel: cancel,
        );
        return EngineResult(exitCode: 0, outputs: <String>[target.path]);
      case 'deskew':
        final target = files().first;
        final out = await deskew(
          target,
          outFile('${p.basenameWithoutExtension(target.path)}_deskewed.png'),
          thresholdPercent:
              (request.options['threshold'] as num?)?.toDouble() ?? 40,
          cancel: cancel,
        );
        return EngineResult(exitCode: 0, outputs: <String>[out.path]);
      case 'binarize':
        final target = files().first;
        final out = await binarize(
          target,
          outFile('${p.basenameWithoutExtension(target.path)}_bw.png'),
          cancel: cancel,
        );
        return EngineResult(exitCode: 0, outputs: <String>[out.path]);
      default:
        throw EngineException(
          'Операция «${request.operation}» не поддерживается ImageMagick-адаптером.',
        );
    }
  }

  @override
  Future<void> dispose() async {}
}
