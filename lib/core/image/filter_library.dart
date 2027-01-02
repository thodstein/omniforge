import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

/// Параметры именованного стилевого фильтра.
///
/// Конвейер обработки пикселя (нормализованные каналы 0..1):
/// матрица 3×3 → насыщенность → контраст → гамма → усиление → подъём
/// чёрного (`lift`) → виньетка. [blurRadius] применяется к изображению до
/// попиксельного прохода. Итог смешивается с оригиналом по `strength`.
class _FilterSpec {
  const _FilterSpec({
    this.matrix = _identityMatrix,
    this.saturation = 1,
    this.contrast = 1,
    this.gamma = 1,
    this.gain = 1,
    this.lift = 0,
    this.vignette = 0,
    this.blurRadius = 0,
  });

  final List<double> matrix;
  final double saturation;
  final double contrast;
  final double gamma;
  final double gain;
  final double lift;
  final double vignette;
  final int blurRadius;
}

const List<double> _identityMatrix = <double>[1, 0, 0, 0, 1, 0, 0, 0, 1];

const List<double> _luminanceMatrix = <double>[
  0.299,
  0.587,
  0.114,
  0.299,
  0.587,
  0.114,
  0.299,
  0.587,
  0.114,
];

const Map<String, _FilterSpec> _specs = <String, _FilterSpec>{
  // Тёплый оттенок: усиливает красный, приглушает синий.
  'warm': _FilterSpec(
    matrix: <double>[1.08, 0.03, 0.0, 0.01, 1.01, 0.0, 0.0, 0.02, 0.90],
    saturation: 1.05,
  ),
  // Холодный оттенок: усиливает синий, приглушает красный.
  'cool': _FilterSpec(
    matrix: <double>[0.90, 0.01, 0.02, 0.0, 1.01, 0.02, 0.02, 0.03, 1.10],
  ),
  // Винтаж: сепийная матрица с лёгким подъёмом чёрного.
  'vintage': _FilterSpec(
    matrix: <double>[
      0.393,
      0.769,
      0.189,
      0.349,
      0.686,
      0.168,
      0.272,
      0.534,
      0.131,
    ],
    contrast: 0.92,
    lift: 0.05,
  ),
  // Чёрно-белый «нуар» с контрастом.
  'noir': _FilterSpec(matrix: _luminanceMatrix, contrast: 1.25, gamma: 1.05),
  // Выцветший кадр: сниженный контраст и подъём чёрного.
  'fade': _FilterSpec(contrast: 0.82, lift: 0.12, saturation: 0.9),
  // Сочный: повышенные насыщенность и контраст.
  'vivid': _FilterSpec(saturation: 1.45, contrast: 1.12),
  // Кинематографичный: тёплые блики/холодные тени (teal-orange).
  'cinematic': _FilterSpec(
    matrix: <double>[1.06, 0.02, -0.04, -0.02, 1.0, 0.02, -0.04, 0.06, 1.06],
    contrast: 1.12,
    lift: 0.02,
  ),
  // Матовый: мягкий контраст, приподнятые тени.
  'matte': _FilterSpec(contrast: 0.85, lift: 0.10, saturation: 0.9),
  // Золотистый: выраженный тёплый сдвиг и лёгкая гамма.
  'golden': _FilterSpec(
    matrix: <double>[1.12, 0.04, 0.0, 0.02, 1.04, 0.0, 0.0, 0.02, 0.82],
    contrast: 1.05,
    gamma: 0.95,
  ),
  // Арктический: холодный сдвиг с пониженной насыщенностью.
  'arctic': _FilterSpec(
    matrix: <double>[0.88, 0.02, 0.02, 0.0, 1.02, 0.02, 0.02, 0.04, 1.12],
    saturation: 0.8,
    contrast: 1.05,
  ),
  // Закат: тёплый оранжево-красный сдвиг с повышенной насыщенностью.
  'sunset': _FilterSpec(
    matrix: <double>[1.10, 0.08, 0.0, 0.03, 0.97, 0.0, 0.0, 0.02, 0.82],
    saturation: 1.15,
    contrast: 1.06,
  ),
  // Плёночный: мягкий контраст, лёгкий зеленоватый сдвиг, подъём чёрного.
  'film': _FilterSpec(
    matrix: <double>[1.02, 0.02, 0.0, 0.0, 1.03, 0.01, 0.0, 0.03, 0.98],
    contrast: 0.95,
    lift: 0.05,
    saturation: 0.92,
  ),
  // Драматичный: высокий контраст, приглушённая насыщенность, виньетка.
  'dramatic': _FilterSpec(
    contrast: 1.3,
    saturation: 0.75,
    gamma: 1.05,
    vignette: 0.45,
  ),
  // Мягкий: лёгкое размытие, приподнятая яркость, чуть меньше контраста.
  'soft': _FilterSpec(
    contrast: 0.9,
    gain: 1.04,
    saturation: 0.95,
    blurRadius: 1,
  ),
};

/// Библиотека именованных стилевых фильтров (14 пресетов).
///
/// Дополняет пресеты [ImageAdjustments] (grayscale, sepia, blur, ...);
/// реализована матрицами каналов, насыщенностью, контрастом, гаммой,
/// подъёмом чёрного и виньеткой, без внешних бинарников.
abstract final class ImageFilterLibrary {
  /// Имена пресетов в порядке каталога.
  static const List<String> presetNames = <String>[
    'warm',
    'cool',
    'vintage',
    'noir',
    'fade',
    'vivid',
    'cinematic',
    'matte',
    'golden',
    'arctic',
    'sunset',
    'film',
    'dramatic',
    'soft',
  ];

  /// Русские названия пресетов (для UI/каталога/метрик).
  static const Map<String, String> presetTitles = <String, String>{
    'warm': 'Тёплый',
    'cool': 'Холодный',
    'vintage': 'Винтаж',
    'noir': 'Нуар (ч/б)',
    'fade': 'Выцветший',
    'vivid': 'Сочный',
    'cinematic': 'Кинематографичный',
    'matte': 'Матовый',
    'golden': 'Золотистый',
    'arctic': 'Арктический',
    'sunset': 'Закат',
    'film': 'Плёночный',
    'dramatic': 'Драматичный',
    'soft': 'Мягкий',
  };

  /// Проверяет имя пресета (регистр не важен) и возвращает каноническое.
  static String normalizePreset(Object? raw) {
    final text = raw == null ? '' : '$raw'.trim().toLowerCase();
    if (text.isEmpty) {
      throw EngineException(
        'Не указан фильтр (preset). Доступны: ${presetNames.join(', ')}.',
      );
    }
    if (_specs.containsKey(text)) return text;
    throw EngineException(
      'Неизвестный фильтр «$raw». Доступны: ${presetNames.join(', ')}.',
    );
  }

  /// Применяет фильтр [preset] к копии [source].
  ///
  /// [strength] — сила эффекта 0..100 % (0 — оригинал, 100 — полный эффект).
  static img.Image apply(
    img.Image source, {
    required String preset,
    int strength = 100,
  }) {
    final name = normalizePreset(preset);
    checkIntRange(strength, 0, 100, 'Сила эффекта');
    final spec = _specs[name]!;
    final original = toRgbOrRgbaCopy(source);
    final strengthFraction = strength / 100;
    if (strengthFraction <= 0) return original;
    var filtered = toRgbOrRgbaCopy(source);
    if (spec.blurRadius > 0) {
      filtered = img.gaussianBlur(filtered, radius: spec.blurRadius);
    }
    final width = filtered.width;
    final height = filtered.height;
    final maxValue = filtered.maxChannelValue.toDouble();
    if (maxValue <= 0) return filtered;
    final matrix = spec.matrix;
    for (final pixel in filtered) {
      final r = pixel.r / maxValue;
      final g = pixel.g / maxValue;
      final b = pixel.b / maxValue;
      var nr = (matrix[0] * r + matrix[1] * g + matrix[2] * b)
          .clamp(0.0, 1.0)
          .toDouble();
      var ng = (matrix[3] * r + matrix[4] * g + matrix[5] * b)
          .clamp(0.0, 1.0)
          .toDouble();
      var nb = (matrix[6] * r + matrix[7] * g + matrix[8] * b)
          .clamp(0.0, 1.0)
          .toDouble();
      if (spec.saturation != 1) {
        final luminance = 0.299 * nr + 0.587 * ng + 0.114 * nb;
        nr = (luminance + (nr - luminance) * spec.saturation)
            .clamp(0.0, 1.0)
            .toDouble();
        ng = (luminance + (ng - luminance) * spec.saturation)
            .clamp(0.0, 1.0)
            .toDouble();
        nb = (luminance + (nb - luminance) * spec.saturation)
            .clamp(0.0, 1.0)
            .toDouble();
      }
      if (spec.contrast != 1) {
        nr = ((nr - 0.5) * spec.contrast + 0.5).clamp(0.0, 1.0).toDouble();
        ng = ((ng - 0.5) * spec.contrast + 0.5).clamp(0.0, 1.0).toDouble();
        nb = ((nb - 0.5) * spec.contrast + 0.5).clamp(0.0, 1.0).toDouble();
      }
      if (spec.gamma != 1) {
        final invGamma = 1 / spec.gamma;
        nr = nr <= 0 ? 0 : math.pow(nr, invGamma).toDouble();
        ng = ng <= 0 ? 0 : math.pow(ng, invGamma).toDouble();
        nb = nb <= 0 ? 0 : math.pow(nb, invGamma).toDouble();
      }
      if (spec.gain != 1) {
        nr = (nr * spec.gain).clamp(0.0, 1.0).toDouble();
        ng = (ng * spec.gain).clamp(0.0, 1.0).toDouble();
        nb = (nb * spec.gain).clamp(0.0, 1.0).toDouble();
      }
      if (spec.lift != 0) {
        final keep = 1 - spec.lift;
        nr = (spec.lift + nr * keep).clamp(0.0, 1.0).toDouble();
        ng = (spec.lift + ng * keep).clamp(0.0, 1.0).toDouble();
        nb = (spec.lift + nb * keep).clamp(0.0, 1.0).toDouble();
      }
      if (spec.vignette > 0 && width > 0 && height > 0) {
        final nx = (pixel.x + 0.5) / width * 2 - 1;
        final ny = (pixel.y + 0.5) / height * 2 - 1;
        final radial = (nx * nx + ny * ny) / 2;
        final factor = (1 - spec.vignette * radial).clamp(0.0, 1.0).toDouble();
        nr = (nr * factor).clamp(0.0, 1.0).toDouble();
        ng = (ng * factor).clamp(0.0, 1.0).toDouble();
        nb = (nb * factor).clamp(0.0, 1.0).toDouble();
      }
      pixel.r = nr * maxValue;
      pixel.g = ng * maxValue;
      pixel.b = nb * maxValue;
    }
    if (strengthFraction >= 1) return filtered;
    final originalMax = original.maxChannelValue.toDouble();
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final basePixel = original.getPixel(x, y);
        final filteredPixel = filtered.getPixel(x, y);
        final inv = 1 - strengthFraction;
        basePixel.r =
            ((basePixel.r / originalMax) * inv +
                (filteredPixel.r / maxValue) * strengthFraction) *
            originalMax;
        basePixel.g =
            ((basePixel.g / originalMax) * inv +
                (filteredPixel.g / maxValue) * strengthFraction) *
            originalMax;
        basePixel.b =
            ((basePixel.b / originalMax) * inv +
                (filteredPixel.b / maxValue) * strengthFraction) *
            originalMax;
      }
    }
    return original;
  }
}
