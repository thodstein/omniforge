import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_encoding.dart';

/// Результат коррекции изображения (байты + метаданные).
class ImageAdjustmentResult {
  const ImageAdjustmentResult({
    required this.bytes,
    required this.width,
    required this.height,
    required this.format,
    required this.extension,
  });

  final Uint8List bytes;
  final int width;
  final int height;

  /// Канонический формат кодирования (`jpg`, `png`, `webp`, ...).
  final String format;

  /// Расширение файла без точки.
  final String extension;
}

/// Чистые (без файлового ввода-вывода) фильтры и коррекция изображений
/// на `package:image`.
///
/// Порядок применения: сначала [preset] (стилизация/фильтр), затем ручные
/// поправки одним проходом `img.adjustColor` (яркость → насыщенность/оттенок
/// → контрастность → гамма → экспозиция — внутренний порядок пакета).
///
/// Диапазоны ручных параметров:
/// * `brightness` — -100..100 (0 — без изменений; внутри множитель
///   `1 + brightness / 100`, то есть -100 — чёрный, +100 — ×2);
/// * `contrast` — -100..100 (0 — без изменений; внутри множитель
///   `1 + contrast / 100` в диапазоне 0..2);
/// * `saturation` — 0..2 (1 — без изменений, 0 — оттенки серого, 2 — ×2);
/// * `gamma` — 0.1..5 (1 — без изменений; <1 светлее, >1 темнее);
/// * `exposure` — 0..2 (0 — без изменений; множитель `2^exposure`);
/// * `hue` — -180..180 градусов (0 — без изменений).
abstract final class ImageAdjustments {
  /// Поддерживаемые пресеты (без служебного `none`).
  static const List<String> presets = <String>[
    'grayscale',
    'invert',
    'sepia',
    'blur',
    'pixelate',
    'vignette',
    'solarize',
    'threshold',
    'sketch',
    'sobel',
    'emboss',
    'auto',
    'normalize',
  ];

  static const String neutralPreset = 'none';

  static const double minBrightness = -100;
  static const double maxBrightness = 100;
  static const double minContrast = -100;
  static const double maxContrast = 100;
  static const double minSaturation = 0;
  static const double maxSaturation = 2;
  static const double minGamma = 0.1;
  static const double maxGamma = 5;
  static const double minExposure = 0;
  static const double maxExposure = 2;
  static const double minHue = -180;
  static const double maxHue = 180;

  /// Приводит имя пресета к каноническому виду; неизвестное — ошибка.
  static String normalizePreset(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    if (value.isEmpty || value == 'none') return neutralPreset;
    switch (value) {
      case 'grayscale':
      case 'invert':
      case 'sepia':
      case 'blur':
      case 'pixelate':
      case 'vignette':
      case 'solarize':
      case 'threshold':
      case 'sketch':
      case 'sobel':
      case 'emboss':
      case 'auto':
        return value;
      case 'autocontrast':
      case 'auto-contrast':
      case 'auto_contrast':
        return 'auto';
      case 'normalize':
      case 'equalize':
      case 'histogram':
        return 'normalize';
      default:
        throw EngineException(
          'Неизвестный пресет коррекции «$raw». Доступны: '
          '${presets.join(', ')}.',
        );
    }
  }

  /// Проверяет параметры коррекции и возвращает канонический пресет.
  ///
  /// Требует хотя бы один пресет (кроме `none`) или ненулевую ручную поправку.
  static String validate({
    String preset = 'none',
    double? brightness,
    double? contrast,
    double? saturation,
    double? gamma,
    double? exposure,
    double? hue,
  }) {
    final normalized = normalizePreset(preset);
    _validateRange(brightness, minBrightness, maxBrightness, 'Яркость');
    _validateRange(contrast, minContrast, maxContrast, 'Контрастность');
    _validateRange(saturation, minSaturation, maxSaturation, 'Насыщенность');
    _validateRange(gamma, minGamma, maxGamma, 'Гамма');
    _validateRange(exposure, minExposure, maxExposure, 'Экспозиция');
    _validateRange(hue, minHue, maxHue, 'Оттенок');
    final hasManual =
        (brightness != null && brightness != 0) ||
        (contrast != null && contrast != 0) ||
        (saturation != null && saturation != 1) ||
        (gamma != null && gamma != 1) ||
        (exposure != null && exposure != 0) ||
        (hue != null && hue != 0);
    if (normalized == neutralPreset && !hasManual) {
      throw const EngineException('Не заданы параметры коррекции изображения.');
    }
    return normalized;
  }

  static void _validateRange(
    double? value,
    double min,
    double max,
    String label,
  ) {
    if (value == null) return;
    if (!value.isFinite || value < min || value > max) {
      throw EngineException(
        'Параметр «$label» должен быть числом в диапазоне от '
        '${_formatNumber(min)} до ${_formatNumber(max)}.',
      );
    }
  }

  static String _formatNumber(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toString().replaceAll('.', ',');
  }

  /// Применяет пресет и ручные поправки к изображению (мутирует [source],
  /// как и фильтры `package:image`; для палитровых изображений может вернуть
  /// новый экземпляр — используйте возвращённое значение).
  static img.Image apply(
    img.Image source, {
    String preset = 'none',
    double? brightness,
    double? contrast,
    double? saturation,
    double? gamma,
    double? exposure,
    double? hue,
  }) {
    final normalized = validate(
      preset: preset,
      brightness: brightness,
      contrast: contrast,
      saturation: saturation,
      gamma: gamma,
      exposure: exposure,
      hue: hue,
    );
    var image = _applyPreset(source, normalized);
    final brightnessFactor = brightness == null || brightness == 0
        ? null
        : 1 + brightness / 100;
    final contrastFactor = contrast == null || contrast == 0
        ? null
        : 1 + contrast / 100;
    final saturationValue = saturation == null || saturation == 1
        ? null
        : saturation;
    final gammaValue = gamma == null || gamma == 1 ? null : gamma;
    final exposureValue = exposure == null || exposure == 0 ? null : exposure;
    final hueValue = hue == null || hue == 0 ? null : hue;
    if (brightnessFactor != null ||
        contrastFactor != null ||
        saturationValue != null ||
        gammaValue != null ||
        exposureValue != null ||
        hueValue != null) {
      image = img.adjustColor(
        image,
        brightness: brightnessFactor,
        contrast: contrastFactor,
        saturation: saturationValue,
        gamma: gammaValue,
        exposure: exposureValue,
        hue: hueValue,
      );
    }
    return image;
  }

  static img.Image _applyPreset(img.Image source, String preset) {
    switch (preset) {
      case 'none':
        return source;
      case 'grayscale':
        return img.grayscale(source);
      case 'invert':
        return img.invert(source);
      case 'sepia':
        return img.sepia(source);
      case 'blur':
        return img.gaussianBlur(source, radius: 3);
      case 'pixelate':
        return img.pixelate(source, size: 12, mode: img.PixelateMode.average);
      case 'vignette':
        return img.vignette(source);
      case 'solarize':
        // Пакетный solarize дополнительно растягивает контраст по min/max.
        return img.solarize(source, threshold: 128);
      case 'threshold':
        return img.luminanceThreshold(source, threshold: 0.5);
      case 'sketch':
        return img.sketch(source);
      case 'sobel':
        return img.sobel(source);
      case 'emboss':
        return img.emboss(source);
      case 'auto':
        return img.histogramStretch(
          source,
          mode: img.HistogramEqualizeMode.color,
        );
      case 'normalize':
        return img.histogramEqualization(
          source,
          mode: img.HistogramEqualizeMode.color,
        );
      default:
        throw EngineException(
          'Неизвестный пресет коррекции «$preset». Доступны: '
          '${presets.join(', ')}.',
        );
    }
  }

  /// Декодирует [bytes], применяет коррекцию и кодирует результат.
  static ImageAdjustmentResult applyBytes(
    List<int> bytes, {
    required String sourceExtension,
    String preset = 'none',
    double? brightness,
    double? contrast,
    double? saturation,
    double? gamma,
    double? exposure,
    double? hue,
    String format = 'keep',
    int? quality,
  }) {
    validate(
      preset: preset,
      brightness: brightness,
      contrast: contrast,
      saturation: saturation,
      gamma: gamma,
      exposure: exposure,
      hue: hue,
    );
    validateImageEncodeQuality(quality);
    final resolved = resolveImageOutputFormat(
      sourceExtension: sourceExtension,
      requested: format,
    );
    final decoded = decodeImageBytes(bytes);
    final img.Image adjusted;
    try {
      adjusted = apply(
        decoded,
        preset: preset,
        brightness: brightness,
        contrast: contrast,
        saturation: saturation,
        gamma: gamma,
        exposure: exposure,
        hue: hue,
      );
    } on EngineException {
      rethrow;
    } on Object catch (error) {
      throw EngineException(
        'Не удалось применить коррекцию изображения: $error',
        cause: error,
      );
    }
    final encoded = encodeImageOutput(
      adjusted,
      format: resolved.format,
      quality: quality,
    );
    return ImageAdjustmentResult(
      bytes: encoded,
      width: adjusted.width,
      height: adjusted.height,
      format: resolved.format,
      extension: resolved.extension,
    );
  }
}
