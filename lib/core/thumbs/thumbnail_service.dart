import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../engines/sidecar/sidecar_paths.dart';

/// Минимальный размер стороны миниатюры для `twctl --size`.
const int twctlMinThumbnailSize = 16;

/// Максимальный размер стороны миниатюры для `twctl --size`.
const int twctlMaxThumbnailSize = 1024;

/// Размер стороны миниатюры по умолчанию.
const int twctlDefaultThumbnailSize = 256;

/// Поддерживаемые форматы вывода миниатюр.
const Set<String> twctlThumbnailFormats = <String>{'png', 'webp'};

/// Максимальный размер входного файла (защита от переполнения памяти/диска).
const int twctlMaxInputBytes = 512 * 1024 * 1024;

/// Таймаут внешних утилит (mutool, ffmpeg, ffprobe).
const Duration twctlProcessTimeout = Duration(minutes: 3);

/// Расширения растровых изображений, обрабатываемых `package:image`.
const Set<String> kThumbnailImageExtensions = <String>{
  'jpg',
  'jpeg',
  'jpe',
  'png',
  'bmp',
  'gif',
  'tif',
  'tiff',
  'webp',
  'tga',
  'ico',
  'psd',
};

/// Расширения видео, для которых кадр извлекается через ffmpeg.
const Set<String> kThumbnailVideoExtensions = <String>{
  'mp4',
  'm4v',
  'mov',
  'mkv',
  'webm',
  'avi',
  'wmv',
  'flv',
  'mpg',
  'mpeg',
  '3gp',
  'ts',
  'mts',
  'm2ts',
  'ogv',
};

/// Расширения офисных/текстовых документов: превью первой страницы без
/// LibreOffice не строится, `twctl thumbs` пропускает их с сообщением.
const Set<String> kThumbnailOfficeExtensions = <String>{
  'docx',
  'xlsx',
  'pptx',
  'odt',
  'ods',
  'odp',
  'doc',
  'xls',
  'ppt',
  'rtf',
  'txt',
  'md',
  'csv',
  'html',
  'htm',
  'epub',
  'fb2',
};

/// Тип источника миниатюры.
enum ThumbnailKind {
  image('image'),
  pdf('pdf'),
  video('video'),
  office('office'),
  unknown('unknown');

  const ThumbnailKind(this.wireName);

  final String wireName;
}

/// Ошибка генерации миниатюры/чтения метаданных с понятным русским текстом.
class ThumbnailException implements Exception {
  const ThumbnailException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Результат кодирования миниатюры изображения.
class ThumbnailImage {
  const ThumbnailImage({
    required this.bytes,
    required this.width,
    required this.height,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.format,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int sourceWidth;
  final int sourceHeight;
  final String format;
}

/// Сведения об изображении (после применения EXIF-ориентации).
class ImageInspection {
  const ImageInspection({
    required this.format,
    required this.width,
    required this.height,
  });

  final String format;
  final int width;
  final int height;
}

/// Сведения о видео из вывода `ffprobe -of json`.
class VideoInspection {
  const VideoInspection({
    required this.width,
    required this.height,
    this.durationSeconds,
  });

  final int width;
  final int height;
  final double? durationSeconds;
}

/// Результат `twctl info` для одного файла.
class ThumbnailInspection {
  const ThumbnailInspection({
    required this.path,
    required this.kind,
    required this.format,
    required this.sizeBytes,
    this.width,
    this.height,
    this.pageCount,
    this.durationSeconds,
    this.note,
  });

  final String path;
  final ThumbnailKind kind;
  final String format;
  final int sizeBytes;
  final int? width;
  final int? height;
  final int? pageCount;
  final double? durationSeconds;
  final String? note;
}

/// Итог `twctl thumbs` для одного файла: либо созданный файл, либо пропуск.
class ThumbnailOutcome {
  const ThumbnailOutcome({
    required this.inputPath,
    this.outputPath,
    this.width,
    this.height,
    this.skipped = false,
    this.message,
  });

  final String inputPath;
  final String? outputPath;
  final int? width;
  final int? height;
  final bool skipped;
  final String? message;
}

/// Расширение файла в нижнем регистре без точки (`pdf`, `jpg`, ...).
String thumbnailSourceExtension(String path) {
  final extension = p.extension(path).toLowerCase();
  return extension.startsWith('.') ? extension.substring(1) : extension;
}

/// Классифицирует файл по расширению.
ThumbnailKind classifyThumbnailSource(String path) {
  final extension = thumbnailSourceExtension(path);
  if (extension.isEmpty) return ThumbnailKind.unknown;
  if (kThumbnailImageExtensions.contains(extension)) return ThumbnailKind.image;
  if (extension == 'pdf') return ThumbnailKind.pdf;
  if (kThumbnailVideoExtensions.contains(extension)) return ThumbnailKind.video;
  if (kThumbnailOfficeExtensions.contains(extension)) {
    return ThumbnailKind.office;
  }
  return ThumbnailKind.unknown;
}

/// Нормализует и проверяет формат миниатюры (`png` | `webp`).
String normalizeThumbnailFormat(String raw) {
  var value = raw.trim().toLowerCase();
  if (value.startsWith('.')) value = value.substring(1);
  if (!twctlThumbnailFormats.contains(value)) {
    throw ThumbnailException(
      'Неизвестный формат «$raw» (допустимо: png, webp).',
    );
  }
  return value;
}

/// Проверяет размер стороны миниатюры.
int validateThumbnailSize(int size) {
  if (size < twctlMinThumbnailSize || size > twctlMaxThumbnailSize) {
    throw ThumbnailException(
      'Размер миниатюры должен быть от $twctlMinThumbnailSize до '
      '$twctlMaxThumbnailSize пикселей (получено $size).',
    );
  }
  return size;
}

/// Вписывает изображение в квадрат [maxEdge] с сохранением пропорций.
///
/// Меньшие изображения не увеличиваются: возвращаются исходные размеры.
({int width, int height}) fitThumbnailDimensions(
  int sourceWidth,
  int sourceHeight,
  int maxEdge,
) {
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    throw const ThumbnailException('Некорректные размеры изображения.');
  }
  if (maxEdge <= 0) {
    throw const ThumbnailException('Размер миниатюры должен быть больше нуля.');
  }
  final longest = math.max(sourceWidth, sourceHeight);
  if (longest <= maxEdge) {
    return (width: sourceWidth, height: sourceHeight);
  }
  if (sourceWidth >= sourceHeight) {
    final height = math.max(1, (sourceHeight * maxEdge / sourceWidth).round());
    return (width: maxEdge, height: height);
  }
  final width = math.max(1, (sourceWidth * maxEdge / sourceHeight).round());
  return (width: width, height: maxEdge);
}

/// Декодирует изображение и возвращает уменьшенную копию в PNG/WebP.
///
/// Учитывает EXIF-ориентацию (bakeOrientation), пропорции сохраняются.
ThumbnailImage encodeImageThumbnail(
  Uint8List bytes, {
  required int size,
  required String format,
}) {
  validateThumbnailSize(size);
  final normalizedFormat = normalizeThumbnailFormat(format);
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const ThumbnailException('Не удалось декодировать изображение.');
  }
  final oriented = img.bakeOrientation(decoded);
  final dimensions = fitThumbnailDimensions(
    oriented.width,
    oriented.height,
    size,
  );
  final img.Image resized =
      oriented.width == dimensions.width && oriented.height == dimensions.height
      ? oriented
      : img.copyResize(
          oriented,
          width: dimensions.width,
          height: dimensions.height,
          interpolation: img.Interpolation.cubic,
        );
  final Uint8List encoded = normalizedFormat == 'png'
      ? img.encodePng(resized, level: 6)
      : img.encodeWebP(resized, lossless: false, quality: 80);
  return ThumbnailImage(
    bytes: encoded,
    width: resized.width,
    height: resized.height,
    sourceWidth: oriented.width,
    sourceHeight: oriented.height,
    format: normalizedFormat,
  );
}

/// Читает формат и размеры изображения из памяти.
ImageInspection inspectImageBytes(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw const ThumbnailException('Не удалось декодировать изображение.');
  }
  final oriented = img.bakeOrientation(decoded);
  final format = img.findFormatForData(bytes);
  return ImageInspection(
    format: format == img.ImageFormat.invalid ? 'image' : format.name,
    width: oriented.width,
    height: oriented.height,
  );
}

/// Разбирает JSON-вывод `ffprobe` (`streams[0]` + `format.duration`).
VideoInspection parseFfprobeInfo(String jsonOutput) {
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonOutput);
  } on FormatException {
    throw const ThumbnailException('ffprobe вернул некорректный JSON.');
  }
  if (decoded is! Map) {
    throw const ThumbnailException('ffprobe вернул неожиданный ответ.');
  }
  final streams = decoded['streams'];
  if (streams is! List || streams.isEmpty) {
    throw const ThumbnailException('В файле не найдена видеодорожка.');
  }
  final first = streams.first;
  if (first is! Map) {
    throw const ThumbnailException('В файле не найдена видеодорожка.');
  }
  final width = _positiveInt(first['width']);
  final height = _positiveInt(first['height']);
  if (width == null || height == null) {
    throw const ThumbnailException('ffprobe не определил размеры видео.');
  }
  double? duration;
  final format = decoded['format'];
  if (format is Map) {
    final raw = format['duration'];
    if (raw is String) {
      duration = double.tryParse(raw);
    } else if (raw is num) {
      duration = raw.toDouble();
    }
  }
  if (duration != null && (!duration.isFinite || duration < 0)) {
    duration = null;
  }
  return VideoInspection(
    width: width,
    height: height,
    durationSeconds: duration,
  );
}

int? _positiveInt(Object? raw) {
  if (raw is int && raw > 0) return raw;
  if (raw is String) {
    final parsed = int.tryParse(raw);
    if (parsed != null && parsed > 0) return parsed;
  }
  return null;
}

/// Разбирает количество страниц из вывода `mutool info`.
int? parseMutoolPageCount(String output) {
  final match = RegExp(r'Pages:\s*(\d+)').firstMatch(output);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// Возвращает метаданные файла без создания миниатюры.
Future<ThumbnailInspection> inspectThumbnailSource(
  String inputPath, {
  SidecarPaths? sidecarPaths,
}) async {
  final input = File(inputPath);
  if (!await input.exists()) {
    throw ThumbnailException('Файл не найден: $inputPath');
  }
  final int sizeBytes;
  try {
    sizeBytes = await input.length();
  } on FileSystemException catch (error) {
    throw ThumbnailException(
      'Не удалось прочитать файл «$inputPath»: ${error.message}',
    );
  }
  final extension = thumbnailSourceExtension(inputPath);
  final format = extension.isEmpty ? 'unknown' : extension;
  final kind = classifyThumbnailSource(inputPath);
  switch (kind) {
    case ThumbnailKind.image:
      if (sizeBytes > twctlMaxInputBytes) {
        throw ThumbnailException(
          'Файл «${p.basename(inputPath)}» превышает лимит '
          '${_formatBytes(twctlMaxInputBytes)}.',
        );
      }
      final Uint8List bytes;
      try {
        bytes = await input.readAsBytes();
      } on FileSystemException catch (error) {
        throw ThumbnailException(
          'Не удалось прочитать файл «$inputPath»: ${error.message}',
        );
      }
      final info = inspectImageBytes(bytes);
      return ThumbnailInspection(
        path: inputPath,
        kind: kind,
        format: info.format,
        sizeBytes: sizeBytes,
        width: info.width,
        height: info.height,
      );
    case ThumbnailKind.pdf:
      final paths = sidecarPaths ?? SidecarPaths.locate();
      final mutool = _requireEngine(paths, 'mutool.exe');
      final result = await _runProcess(mutool, <String>['info', inputPath]);
      if (result.exitCode != 0) {
        throw ThumbnailException(
          'mutool info не смог прочитать «${p.basename(inputPath)}»: '
          '${result.stderrText.trim().isEmpty ? 'код ${result.exitCode}' : result.stderrText.trim()}',
        );
      }
      return ThumbnailInspection(
        path: inputPath,
        kind: kind,
        format: 'pdf',
        sizeBytes: sizeBytes,
        pageCount: parseMutoolPageCount(result.stdoutText),
      );
    case ThumbnailKind.video:
      final paths = sidecarPaths ?? SidecarPaths.locate();
      final ffprobe = _requireEngine(paths, 'ffprobe.exe');
      final result = await _runProcess(ffprobe, <String>[
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=width,height:format=duration',
        '-of',
        'json',
        inputPath,
      ]);
      if (result.exitCode != 0) {
        throw ThumbnailException(
          'ffprobe не смог прочитать «${p.basename(inputPath)}»: '
          '${result.stderrText.trim().isEmpty ? 'код ${result.exitCode}' : result.stderrText.trim()}',
        );
      }
      final info = parseFfprobeInfo(result.stdoutText);
      return ThumbnailInspection(
        path: inputPath,
        kind: kind,
        format: format,
        sizeBytes: sizeBytes,
        width: info.width,
        height: info.height,
        durationSeconds: info.durationSeconds,
      );
    case ThumbnailKind.office:
      return ThumbnailInspection(
        path: inputPath,
        kind: kind,
        format: format,
        sizeBytes: sizeBytes,
        note: 'Предпросмотр офисных документов не поддерживается.',
      );
    case ThumbnailKind.unknown:
      return ThumbnailInspection(
        path: inputPath,
        kind: kind,
        format: format,
        sizeBytes: sizeBytes,
        note: 'Формат файла не поддерживается для миниатюр.',
      );
  }
}

/// Создаёт миниатюру файла в [outputDirectory].
///
/// Изображения обрабатываются встроенно (`package:image`), PDF — через
/// `mutool draw` (если установлен), видео — через `ffmpeg` (если установлен).
/// Офисные документы пропускаются с понятным сообщением.
Future<ThumbnailOutcome> generateThumbnail(
  String inputPath, {
  required String outputDirectory,
  required int size,
  required String format,
  SidecarPaths? sidecarPaths,
  String? outputName,
}) async {
  validateThumbnailSize(size);
  final normalizedFormat = normalizeThumbnailFormat(format);
  final input = File(inputPath);
  if (!await input.exists()) {
    throw ThumbnailException('Файл не найден: $inputPath');
  }
  final int sourceBytes;
  try {
    sourceBytes = await input.length();
  } on FileSystemException catch (error) {
    throw ThumbnailException(
      'Не удалось прочитать файл «$inputPath»: ${error.message}',
    );
  }
  if (sourceBytes > twctlMaxInputBytes) {
    throw ThumbnailException(
      'Файл «${p.basename(inputPath)}» превышает лимит '
      '${_formatBytes(twctlMaxInputBytes)}.',
    );
  }
  final kind = classifyThumbnailSource(inputPath);
  if (kind == ThumbnailKind.office) {
    return ThumbnailOutcome(
      inputPath: inputPath,
      skipped: true,
      message:
          'Предпросмотр офисных документов не поддерживается — файл пропущен.',
    );
  }
  if (kind == ThumbnailKind.unknown) {
    throw ThumbnailException(
      'Формат файла «${p.basename(inputPath)}» не поддерживается для миниатюр.',
    );
  }
  final directory = await _ensureDirectory(outputDirectory);
  final baseName = _outputBaseName(inputPath, outputName);
  final outputPath = p.join(directory.path, '$baseName.$normalizedFormat');

  ThumbnailImage image;
  switch (kind) {
    case ThumbnailKind.image:
      final Uint8List bytes;
      try {
        bytes = await input.readAsBytes();
      } on FileSystemException catch (error) {
        throw ThumbnailException(
          'Не удалось прочитать файл «$inputPath»: ${error.message}',
        );
      }
      image = encodeImageThumbnail(bytes, size: size, format: normalizedFormat);
      break;
    case ThumbnailKind.pdf:
      image = await _renderPdfThumbnail(
        inputPath: inputPath,
        size: size,
        format: normalizedFormat,
        sidecarPaths: sidecarPaths,
      );
      break;
    case ThumbnailKind.video:
      image = await _renderVideoThumbnail(
        inputPath: inputPath,
        size: size,
        format: normalizedFormat,
        sidecarPaths: sidecarPaths,
      );
      break;
    case ThumbnailKind.office:
    case ThumbnailKind.unknown:
      throw ThumbnailException(
        'Формат файла «${p.basename(inputPath)}» не поддерживается.',
      );
  }
  try {
    await File(outputPath).writeAsBytes(image.bytes, flush: true);
  } on FileSystemException catch (error) {
    throw ThumbnailException(
      'Не удалось записать миниатюру «$outputPath»: ${error.message}',
    );
  }
  return ThumbnailOutcome(
    inputPath: inputPath,
    outputPath: outputPath,
    width: image.width,
    height: image.height,
  );
}

Future<ThumbnailImage> _renderPdfThumbnail({
  required String inputPath,
  required int size,
  required String format,
  SidecarPaths? sidecarPaths,
}) async {
  final paths = sidecarPaths ?? SidecarPaths.locate();
  final mutool = _requireEngine(paths, 'mutool.exe');
  final tempDir = await _createTempDir('twctl_pdf_');
  try {
    final pagePng = p.join(tempDir.path, 'page.png');
    final result = await _runProcess(mutool, <String>[
      'draw',
      '-q',
      '-r',
      '144',
      '-w',
      '$size',
      '-h',
      '$size',
      '-o',
      pagePng,
      inputPath,
      '1',
    ]);
    if (result.exitCode != 0) {
      throw ThumbnailException(
        'mutool draw не смог отрисовать «${p.basename(inputPath)}»: '
        '${result.stderrText.trim().isEmpty ? 'код ${result.exitCode}' : result.stderrText.trim()}',
      );
    }
    final pngFile = File(pagePng);
    if (!await pngFile.exists()) {
      throw const ThumbnailException(
        'mutool draw не создал файл миниатюры PDF.',
      );
    }
    final bytes = await pngFile.readAsBytes();
    return encodeImageThumbnail(bytes, size: size, format: format);
  } finally {
    await _deleteTempDir(tempDir);
  }
}

Future<ThumbnailImage> _renderVideoThumbnail({
  required String inputPath,
  required int size,
  required String format,
  SidecarPaths? sidecarPaths,
}) async {
  final paths = sidecarPaths ?? SidecarPaths.locate();
  final ffmpeg = _requireEngine(paths, 'ffmpeg.exe');
  final tempDir = await _createTempDir('twctl_video_');
  try {
    final framePng = p.join(tempDir.path, 'frame.png');
    final result = await _runProcess(ffmpeg, <String>[
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-i',
      inputPath,
      '-frames:v',
      '1',
      '-vf',
      'scale=$size:$size:force_original_aspect_ratio=decrease',
      '-f',
      'image2',
      '-vcodec',
      'png',
      framePng,
    ]);
    if (result.exitCode != 0) {
      throw ThumbnailException(
        'ffmpeg не смог извлечь кадр из «${p.basename(inputPath)}»: '
        '${result.stderrText.trim().isEmpty ? 'код ${result.exitCode}' : result.stderrText.trim()}',
      );
    }
    final frameFile = File(framePng);
    if (!await frameFile.exists()) {
      throw const ThumbnailException('ffmpeg не создал кадр видео.');
    }
    final bytes = await frameFile.readAsBytes();
    return encodeImageThumbnail(bytes, size: size, format: format);
  } finally {
    await _deleteTempDir(tempDir);
  }
}

String _outputBaseName(String inputPath, String? outputName) {
  final candidate = outputName?.trim();
  if (candidate != null && candidate.isNotEmpty) {
    final sanitized = candidate.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (sanitized.isNotEmpty) return sanitized;
  }
  final base = p.basenameWithoutExtension(inputPath).trim();
  return base.isEmpty ? 'thumbnail' : base;
}

Future<Directory> _ensureDirectory(String path) async {
  final directory = Directory(p.normalize(p.absolute(path)));
  try {
    await directory.create(recursive: true);
  } on FileSystemException catch (error) {
    throw ThumbnailException(
      'Не удалось создать каталог «$path»: ${error.message}',
    );
  }
  return directory;
}

Future<Directory> _createTempDir(String prefix) async {
  try {
    return await Directory.systemTemp.createTemp(prefix);
  } on FileSystemException catch (error) {
    throw ThumbnailException(
      'Не удалось создать временный каталог: ${error.message}',
    );
  }
}

Future<void> _deleteTempDir(Directory directory) async {
  try {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  } on FileSystemException catch (error) {
    // Временный каталог очищается ОС; ошибка удаления не должна скрывать
    // исходную ошибку генерации.
    stderr.writeln(
      'Предупреждение: не удалось удалить временный каталог '
      '«${directory.path}»: ${error.message}',
    );
  }
}

String _requireEngine(SidecarPaths paths, String name) {
  final executable = p.join(paths.enginesDir.path, name);
  if (!File(executable).existsSync()) {
    throw ThumbnailException(
      'Не найден компонент «$name» (${paths.enginesDir.path}). '
      'Установите компоненты в настройках приложения.',
    );
  }
  return executable;
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} КБ';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
}

class _ProcessOutput {
  const _ProcessOutput({
    required this.exitCode,
    required this.stdoutBytes,
    required this.stderrBytes,
  });

  final int exitCode;
  final Uint8List stdoutBytes;
  final Uint8List stderrBytes;

  String get stdoutText => utf8.decode(stdoutBytes, allowMalformed: true);
  String get stderrText => utf8.decode(stderrBytes, allowMalformed: true);
}

Future<_ProcessOutput> _runProcess(
  String executable,
  List<String> arguments, {
  Duration timeout = twctlProcessTimeout,
}) async {
  if (!File(executable).existsSync()) {
    throw ThumbnailException('Не найден исполняемый файл: $executable');
  }
  final Process process;
  try {
    process = await Process.start(executable, arguments, runInShell: false);
  } on ProcessException catch (error) {
    throw ThumbnailException(
      'Не удалось запустить «${p.basename(executable)}»: ${error.message}',
    );
  }
  const maxCaptureBytes = 1024 * 1024;
  final stdoutBuilder = BytesBuilder(copy: false);
  final stderrBuilder = BytesBuilder(copy: false);
  final outDone = Completer<void>();
  final errDone = Completer<void>();
  final outSub = process.stdout.listen(
    (chunk) {
      if (stdoutBuilder.length < maxCaptureBytes) {
        stdoutBuilder.add(chunk);
      }
    },
    onError: (Object _) {
      if (!outDone.isCompleted) outDone.complete();
    },
    onDone: () {
      if (!outDone.isCompleted) outDone.complete();
    },
    cancelOnError: false,
  );
  final errSub = process.stderr.listen(
    (chunk) {
      if (stderrBuilder.length < maxCaptureBytes) {
        stderrBuilder.add(chunk);
      }
    },
    onError: (Object _) {
      if (!errDone.isCompleted) errDone.complete();
    },
    onDone: () {
      if (!errDone.isCompleted) errDone.complete();
    },
    cancelOnError: false,
  );
  var timedOut = false;
  try {
    final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(
        timeout,
        onTimeout: () async {
          timedOut = true;
          await _killProcessTree(process);
          return process.exitCode;
        },
      );
    } on ProcessException catch (error) {
      throw ThumbnailException(
        'Ошибка выполнения «${p.basename(executable)}»: ${error.message}',
      );
    }
    try {
      await Future.wait<void>(<Future<void>>[outDone.future, errDone.future])
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      await outSub.cancel();
      await errSub.cancel();
    }
    if (timedOut) {
      throw ThumbnailException(
        'Превышен таймаут выполнения «${p.basename(executable)}» '
        '(${timeout.inSeconds} с).',
      );
    }
    return _ProcessOutput(
      exitCode: exitCode,
      stdoutBytes: stdoutBuilder.takeBytes(),
      stderrBytes: stderrBuilder.takeBytes(),
    );
  } finally {
    await outSub.cancel();
    await errSub.cancel();
  }
}

Future<void> _killProcessTree(Process process) async {
  if (Platform.isWindows) {
    try {
      final result = await Process.run('taskkill', <String>[
        '/F',
        '/T',
        '/PID',
        '${process.pid}',
      ], runInShell: false).timeout(const Duration(seconds: 10));
      if (result.exitCode == 0) {
        return;
      }
    } on ProcessException {
      // taskkill недоступен — завершаем процесс напрямую ниже.
    } on TimeoutException {
      // taskkill не ответил — завершаем процесс напрямую ниже.
    }
  }
  process.kill(ProcessSignal.sigkill);
}
