import 'dart:io';
import 'dart:math' as math;

import '../../core/error/app_exception.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/process/cancellation.dart';
import '../base_engine.dart';

/// Метаданные изображения, полученные через `identify`/`exif`.
class ImageInfo {
  const ImageInfo({
    required this.format,
    required this.width,
    required this.height,
    required this.depth,
    required this.colorspace,
    required this.metadata,
    this.resolutionX,
    this.resolutionY,
    this.resolutionUnit,
  });

  final String format;
  final int width;
  final int height;
  final int? depth;
  final String colorspace;

  /// EXIF/IPTC/комментарии: ключ → значение (`exif:Make`, `exif:GPSLatitude`, `comment`, ...).
  final Map<String, String> metadata;
  final double? resolutionX;
  final double? resolutionY;
  final String? resolutionUnit;

  bool get hasGps =>
      metadata.keys.any((key) => key.toLowerCase().contains('gps'));

  int countWithPrefix(String prefix) => metadata.keys
      .where((key) => key.toLowerCase().startsWith(prefix.toLowerCase()))
      .length;
}

/// Результат сжатия изображения до целевого размера.
class CompressResult {
  const CompressResult({
    required this.file,
    required this.originalBytes,
    required this.outputBytes,
    required this.quality,
    required this.width,
    required this.height,
    required this.attempts,
  });

  final File file;
  final int originalBytes;
  final int outputBytes;
  final int quality;
  final int width;
  final int height;
  final int attempts;

  double get savedPercent => originalBytes > 0
      ? (originalBytes - outputBytes) / originalBytes * 100
      : 0;
}

/// Нормализует имя формата изображения (`jpeg` → `jpg`, нижний регистр).
String normalizeImageFormat(String raw) {
  final value = raw.trim().toLowerCase().replaceAll('.', '');
  switch (value) {
    case 'jpeg':
    case 'jpe':
    case 'jfif':
      return 'jpg';
    case 'tif':
      return 'tiff';
    default:
      return value;
  }
}

/// Допустимые режимы изменения размера изображения.
const Set<String> kImageResizeModes = <String>{
  'fit',
  'fill',
  'pad',
  'longSide',
  'shortSide',
};

/// Является ли [mode] режимом привязки к длинной/короткой стороне.
bool isSideResizeMode(String mode) {
  final value = mode.trim().toLowerCase();
  return value == 'longside' || value == 'shortside';
}

/// Каноническое имя режима изменения размера (`longside` → `longSide`).
String normalizeImageResizeMode(String raw) {
  final value = raw.trim().toLowerCase();
  if (value == 'longside') return 'longSide';
  if (value == 'shortside') return 'shortSide';
  return value;
}

/// Целевые размеры изображения для режимов `longSide`/`shortSide`.
class ImageSideResizeTarget {
  const ImageSideResizeTarget({required this.width, required this.height});

  final int width;
  final int height;
}

/// Вычисляет точные целевые размеры для режимов `longSide` (длинная сторона
/// результата = [target]) и `shortSide` (короткая сторона = [target]) с
/// сохранением пропорций.
///
/// При `allowEnlarge = false` изображение не увеличивается: если масштаб
/// получился бы больше 1, размеры остаются исходными.
ImageSideResizeTarget computeSideResizeTarget({
  required int sourceWidth,
  required int sourceHeight,
  required int target,
  required bool longSide,
  required bool allowEnlarge,
}) {
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    throw const EngineException('Не удалось определить размеры изображения.');
  }
  if (target <= 0) {
    throw const EngineException(
      'Целевой размер стороны должен быть больше нуля.',
    );
  }
  final basis = longSide
      ? math.max(sourceWidth, sourceHeight)
      : math.min(sourceWidth, sourceHeight);
  var scale = target / basis;
  if (!allowEnlarge && scale > 1.0) scale = 1.0;
  final width = math.max(1, (sourceWidth * scale).round());
  final height = math.max(1, (sourceHeight * scale).round());
  return ImageSideResizeTarget(width: width, height: height);
}

/// Общие расширения изображений для выбора файлов и обхода каталогов.
/// На Android список сужается [ImageEngine.supportedInputExtensions].
const List<String> kCommonImageExtensions = <String>[
  'jpg',
  'jpeg',
  'jpe',
  'jfif',
  'png',
  'apng',
  'webp',
  'gif',
  'bmp',
  'tif',
  'tiff',
  'avif',
  'heic',
  'heif',
  'ico',
  'svg',
  'psd',
  'tga',
  'ppm',
  'pgm',
  'pbm',
  'pcx',
  'dds',
  'qoi',
  'exr',
  'hdr',
  'jp2',
  'jxl',
  'xcf',
  'raw',
  'cr2',
  'cr3',
  'nef',
  'arw',
  'dng',
  'orf',
  'rw2',
];

/// Контракт движка обработки изображений (Windows — ImageMagick CLI,
/// Android — нативные кодеки через MethodChannel).
///
/// Все операции пишут результат строго в [target]; исходный файл не изменяется.
abstract class ImageEngine implements ProcessingEngineAdapter {
  bool get isInstalled;

  /// Расширения без точки, которые движок умеет читать на текущей платформе.
  List<String> get supportedInputExtensions;

  /// Нормализованные имена форматов для конвертации (без точки).
  List<String> get outputFormats;

  /// Форматы, для которых поддерживается жёсткое сжатие до целевого веса.
  List<String> get compressFormats;

  /// Поддерживает ли движок запись формата [normalizedFormat] (без точки).
  bool canEncode(String normalizedFormat);

  Future<ImageInfo> identify(File file, {CancellationToken? cancel});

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
  });

  /// Изменяет размер изображения.
  ///
  /// [mode]: `fit` — вписать в габариты с сохранением пропорций, `fill` —
  /// заполнить кадр с обрезкой излишков, `pad` — вписать и дополнить полями,
  /// `longSide` — длинная сторона результата равна [width] (или [height],
  /// если [width] не задан), `shortSide` — короткая сторона равна [width]
  /// (или [height], если [width] не задан); при обоих заданных размерах
  /// приоритет у [width]. [percent] (1–1000) задаёт процентное масштабирование
  /// вместо габаритов и для режимов `longSide`/`shortSide` не используется.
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
  });

  Future<File> crop(
    File source,
    File target, {
    required int width,
    required int height,
    int x = 0,
    int y = 0,
    CancellationToken? cancel,
  });

  Future<File> rotate(
    File source,
    File target, {
    required int degrees,
    CancellationToken? cancel,
  });

  Future<File> stripMetadata(
    File source,
    File target, {
    CancellationToken? cancel,
  });

  /// Редактирует теги EXIF/GPS в заголовке JPEG без перекодирования изображения.
  Future<File> updateMetadata(
    File source,
    File target, {
    required ExifEditRequest request,
    CancellationToken? cancel,
  });

  Future<File> deskew(
    File source,
    File target, {
    double thresholdPercent = 40,
    CancellationToken? cancel,
  });

  Future<File> binarize(File source, File target, {CancellationToken? cancel});

  Future<CompressResult> compressToSize(
    File source,
    File target, {
    required int maxBytes,
    String format = 'jpg',
    int minQuality = 25,
    int maxQuality = 92,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  });

  Future<File> stitch(
    List<File> inputs,
    File target, {
    bool horizontal = false,
    CancellationToken? cancel,
  });

  Future<File> contactSheet(
    List<File> inputs,
    File target, {
    int columns = 4,
    int tileSize = 240,
    CancellationToken? cancel,
  });
}
