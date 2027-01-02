import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

/// Пресет фото на документ (физический размер в миллиметрах).
class IdPhotoPreset {
  const IdPhotoPreset({
    required this.id,
    required this.title,
    required this.widthMm,
    required this.heightMm,
  });

  /// Канонический идентификатор пресета.
  final String id;

  /// Русское название для UI/каталога.
  final String title;

  /// Ширина отпечатка, мм.
  final double widthMm;

  /// Высота отпечатка, мм.
  final double heightMm;

  /// Доступные пресеты (размеры в мм; 2×2 дюйма = 50,8 мм).
  static const List<IdPhotoPreset> values = <IdPhotoPreset>[
    IdPhotoPreset(
      id: '3x4',
      title: '3×4 см (30×40 мм)',
      widthMm: 30,
      heightMm: 40,
    ),
    IdPhotoPreset(
      id: '35x45',
      title: '35×45 мм (паспорт РФ, виза)',
      widthMm: 35,
      heightMm: 45,
    ),
    IdPhotoPreset(
      id: '35x45-eu',
      title: '35×45 мм (Шенген/ЕС)',
      widthMm: 35,
      heightMm: 45,
    ),
    IdPhotoPreset(
      id: '2x2in',
      title: '2×2 дюйма (51×51 мм, США)',
      widthMm: 50.8,
      heightMm: 50.8,
    ),
    IdPhotoPreset(
      id: '4x6',
      title: '4×6 см (40×60 мм)',
      widthMm: 40,
      heightMm: 60,
    ),
  ];

  /// Разбирает идентификатор пресета (регистр не важен; `×`/`х` → `x`).
  ///
  /// Пустое значение даёт `3x4` (30×40 мм).
  static IdPhotoPreset parse(Object? raw) {
    final text = raw == null ? '' : '$raw';
    final normalized = text
        .trim()
        .toLowerCase()
        .replaceAll('×', 'x')
        .replaceAll('х', 'x')
        .replaceAll(RegExp(r'[\s_]'), '');
    final id = normalized.isEmpty ? '3x4' : normalized;
    for (final preset in values) {
      if (preset.id == id) return preset;
    }
    throw EngineException(
      'Неизвестный пресет фото на документ «$text». Доступны: '
      '${values.map((preset) => preset.id).join(', ')}.',
    );
  }
}

/// Результат кадрирования/масштабирования фото на документ.
class IdPhotoResult {
  const IdPhotoResult({
    required this.image,
    required this.preset,
    required this.width,
    required this.height,
    required this.dpi,
    required this.offsetX,
    required this.offsetY,
    required this.cropX,
    required this.cropY,
    required this.cropWidth,
    required this.cropHeight,
    required this.sourceWidth,
    required this.sourceHeight,
  });

  final img.Image image;
  final IdPhotoPreset preset;
  final int width;
  final int height;
  final int dpi;
  final double offsetX;
  final double offsetY;
  final int cropX;
  final int cropY;
  final int cropWidth;
  final int cropHeight;
  final int sourceWidth;
  final int sourceHeight;
}

/// Чистое (без файлового ввода-вывода) изготовление фото на документ.
///
/// Кадрирует исходник по аспекту пресета (центр + сдвиг `offsetX/offsetY`
/// в процентах доступного запаса, −100…100), масштабирует до пикселей
/// пресета при заданном DPI и сбрасывает EXIF. Исходник должен быть не
/// меньше целевого размера в пикселях (без апскейла) — иначе ошибка.
abstract final class IdPhotoMaker {
  static const int minDpi = 150;
  static const int maxDpi = 600;
  static const int defaultDpi = 300;
  static const double minOffset = -100;
  static const double maxOffset = 100;
  static const int minQuality = 70;
  static const int maxQuality = 100;
  static const int defaultQuality = 92;

  /// Пиксельные размеры пресета при [dpi] (1 дюйм = 25,4 мм).
  static ({int width, int height}) pixelSize(IdPhotoPreset preset, int dpi) {
    checkIntRange(dpi, minDpi, maxDpi, 'DPI');
    final width = (preset.widthMm / 25.4 * dpi).round();
    final height = (preset.heightMm / 25.4 * dpi).round();
    if (width <= 0 || height <= 0) {
      throw const EngineException(
        'Не удалось вычислить пиксельный размер фото на документ.',
      );
    }
    return (width: width, height: height);
  }

  /// Готовит фото на документ из декодированного (уже прямого) [source].
  static IdPhotoResult compose(
    img.Image source, {
    required IdPhotoPreset preset,
    int dpi = defaultDpi,
    double offsetX = 0,
    double offsetY = 0,
  }) {
    checkIntRange(dpi, minDpi, maxDpi, 'DPI');
    checkDoubleRange(offsetX, minOffset, maxOffset, 'Сдвиг по X');
    checkDoubleRange(offsetY, minOffset, maxOffset, 'Сдвиг по Y');
    final size = pixelSize(preset, dpi);
    final targetWidth = size.width;
    final targetHeight = size.height;
    if (source.width < targetWidth || source.height < targetHeight) {
      throw EngineException(
        'Исходное изображение слишком маленькое для пресета ${preset.id}: '
        'нужно не менее $targetWidth×$targetHeight px при $dpi DPI '
        '(получено ${source.width}×${source.height}).',
      );
    }
    final aspect = targetWidth / targetHeight;
    double cropWidth;
    double cropHeight;
    if (source.width / source.height > aspect) {
      cropHeight = source.height.toDouble();
      cropWidth = cropHeight * aspect;
    } else {
      cropWidth = source.width.toDouble();
      cropHeight = cropWidth / aspect;
    }
    final slackX = source.width - cropWidth;
    final slackY = source.height - cropHeight;
    final offsetFractionX = slackX * (0.5 + offsetX / 200);
    final offsetFractionY = slackY * (0.5 + offsetY / 200);
    final cropX = offsetFractionX.round().clamp(0, source.width - 1);
    final cropY = offsetFractionY.round().clamp(0, source.height - 1);
    final cropPixelsWidth = cropWidth.round().clamp(1, source.width - cropX);
    final cropPixelsHeight = cropHeight.round().clamp(1, source.height - cropY);
    final rgb = toRgbImage(source);
    img.Image cropped;
    if (cropPixelsWidth == rgb.width && cropPixelsHeight == rgb.height) {
      cropped = rgb;
    } else {
      cropped = img.copyCrop(
        rgb,
        x: cropX,
        y: cropY,
        width: cropPixelsWidth,
        height: cropPixelsHeight,
      );
    }
    final img.Image resized;
    if (cropped.width == targetWidth && cropped.height == targetHeight) {
      resized = cropped;
    } else {
      resized = img.copyResize(
        cropped,
        width: targetWidth,
        height: targetHeight,
        interpolation: img.Interpolation.cubic,
      );
    }
    resized.exif = img.ExifData();
    return IdPhotoResult(
      image: resized,
      preset: preset,
      width: targetWidth,
      height: targetHeight,
      dpi: dpi,
      offsetX: offsetX,
      offsetY: offsetY,
      cropX: cropX,
      cropY: cropY,
      cropWidth: cropPixelsWidth,
      cropHeight: cropPixelsHeight,
      sourceWidth: source.width,
      sourceHeight: source.height,
    );
  }
}
