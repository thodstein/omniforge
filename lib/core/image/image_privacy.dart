import 'dart:convert';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

export 'image_pixel_utils.dart' show RgbColor;

/// Режим ручной редакции области приватности.
enum PrivacyMode {
  /// Размытие (гауссово) с радиусом `strength` (1..64).
  blur,

  /// Пикселизация блоками `strength × strength` (2..128).
  pixelate,

  /// Сплошная заливка цветом `solidColor` (по умолчанию чёрный).
  solid,
}

/// Каноническое имя режима редакции.
String privacyModeName(PrivacyMode mode) => mode.name;

/// Область приватности в относительных координатах 0..1.
class PrivacyRegion {
  const PrivacyRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.mode,
    this.strength = 0,
    this.solidColor = rgbBlack,
  });

  /// Левый край и верхняя граница (0..1 от ширины/высоты изображения).
  final double x;
  final double y;

  /// Ширина и высота области (0..1); `x + width ≤ 1`, `y + height ≤ 1`.
  final double width;
  final double height;

  final PrivacyMode mode;

  /// Радиус размытия (blur, 1..64) или размер блока (pixelate, 2..128);
  /// для solid не используется (0).
  final int strength;

  /// Цвет заливки для режима solid.
  final RgbColor solidColor;

  static const int defaultBlurRadius = 15;
  static const int minBlurRadius = 1;
  static const int maxBlurRadius = 64;
  static const int defaultPixelBlock = 12;
  static const int minPixelBlock = 2;
  static const int maxPixelBlock = 128;
  static const int maxRegions = 256;
}

/// Разбирает параметр задания `regions` c ручными областями приватности.
///
/// Поддерживаются:
/// * JSON-строка или список строк `"x,y,w,h[,blur|pixelate|solid[,strength]]"`
///   (несколько областей в строке разделяются `;` или переводом строки);
/// * JSON-список/список списков `[x, y, w, h, mode, strength]`;
/// * объекты `{x, y, w, h, mode, strength, color}` (также `width`/`height`);
/// * одиночная область в любом из перечисленных видов;
/// * `null`/пустая строка — пустой список.
///
/// Координаты относительные: `0…1`, `x + w ≤ 1`, `y + h ≤ 1`. Ошибки формата
/// и значений — [EngineException] с русским сообщением.
List<PrivacyRegion> parsePrivacyRegions(Object? raw) {
  if (raw == null) return const <PrivacyRegion>[];
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return const <PrivacyRegion>[];
    if (text.startsWith('[') || text.startsWith('{')) {
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException catch (error) {
        throw EngineException(
          'Параметр regions содержит некорректный JSON: ${error.message}',
        );
      }
      return parsePrivacyRegions(decoded);
    }
    final parts = text
        .split(RegExp(r'[;\n]+'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    final result = <PrivacyRegion>[];
    for (var i = 0; i < parts.length; i++) {
      try {
        result.add(_parseCsvRegion(parts[i].split(',')));
      } on EngineException catch (error) {
        throw EngineException(
          'Область приватности #${i + 1}: ${error.message}',
        );
      }
    }
    _checkCount(result);
    return List<PrivacyRegion>.unmodifiable(result);
  }
  if (raw is Map) {
    final region = _parseRegionMap(raw, 1);
    return List<PrivacyRegion>.unmodifiable(<PrivacyRegion>[region]);
  }
  if (raw is List) {
    if (raw.isEmpty) return const <PrivacyRegion>[];
    final single = raw.every((entry) => entry is! List && entry is! Map);
    if (single) {
      final region = _parseCsvRegion(
        raw.map((entry) => '$entry').toList(growable: false),
      );
      return List<PrivacyRegion>.unmodifiable(<PrivacyRegion>[region]);
    }
    final result = <PrivacyRegion>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      try {
        if (entry is String) {
          result.add(_parseCsvRegion(entry.split(',')));
        } else if (entry is Map) {
          result.add(_parseRegionMap(entry, i + 1));
        } else if (entry is List) {
          result.add(
            _parseCsvRegion(
              entry.map((item) => '$item').toList(growable: false),
            ),
          );
        } else {
          throw const EngineException(
            'ожидается строка «x,y,w,h,mode,strength», список или объект.',
          );
        }
      } on EngineException catch (error) {
        throw EngineException(
          'Область приватности #${i + 1}: ${error.message}',
        );
      }
    }
    _checkCount(result);
    return List<PrivacyRegion>.unmodifiable(result);
  }
  throw const EngineException(
    'Параметр regions должен быть списком областей или JSON-строкой.',
  );
}

void _checkCount(List<PrivacyRegion> regions) {
  if (regions.length > PrivacyRegion.maxRegions) {
    throw EngineException(
      'Слишком много областей приватности: ${regions.length} '
      '(максимум ${PrivacyRegion.maxRegions}).',
    );
  }
}

PrivacyRegion _parseCsvRegion(List<String> rawParts) {
  final parts = rawParts.map((part) => part.trim()).toList();
  while (parts.isNotEmpty && parts.last.isEmpty) {
    parts.removeLast();
  }
  if (parts.length < 4 || parts.length > 6) {
    throw const EngineException(
      'ожидается «x,y,w,h[,blur|pixelate|solid[,strength]]».',
    );
  }
  return _buildRegion(
    xRaw: parts[0],
    yRaw: parts[1],
    widthRaw: parts[2],
    heightRaw: parts[3],
    modeRaw: parts.length > 4 ? parts[4] : null,
    strengthRaw: parts.length > 5 ? parts[5] : null,
  );
}

PrivacyRegion _parseRegionMap(Map<Object?, Object?> raw, int index) {
  if (!raw.containsKey('x') || !raw.containsKey('y')) {
    throw EngineException(
      'Область #$index: в объекте отсутствуют поля x и/или y.',
    );
  }
  final widthRaw = raw.containsKey('w') ? raw['w'] : raw['width'];
  final heightRaw = raw.containsKey('h') ? raw['h'] : raw['height'];
  if (widthRaw == null || heightRaw == null) {
    throw EngineException(
      'Область #$index: в объекте отсутствуют поля w/h (или width/height).',
    );
  }
  return _buildRegion(
    xRaw: raw['x'],
    yRaw: raw['y'],
    widthRaw: widthRaw,
    heightRaw: heightRaw,
    modeRaw: raw['mode'],
    strengthRaw: raw['strength'],
    colorRaw: raw['color'],
  );
}

PrivacyRegion _buildRegion({
  required Object? xRaw,
  required Object? yRaw,
  required Object? widthRaw,
  required Object? heightRaw,
  required Object? modeRaw,
  required Object? strengthRaw,
  Object? colorRaw,
}) {
  final x = _readDouble(xRaw, 'x');
  final y = _readDouble(yRaw, 'y');
  final width = _readDouble(widthRaw, 'w');
  final height = _readDouble(heightRaw, 'h');
  if (x < 0 || x > 1) {
    throw EngineException(
      'координата x должна быть в диапазоне 0…1 (получено $xRaw).',
    );
  }
  if (y < 0 || y > 1) {
    throw EngineException(
      'координата y должна быть в диапазоне 0…1 (получено $yRaw).',
    );
  }
  if (width <= 0 || width > 1) {
    throw EngineException(
      'ширина w должна быть в диапазоне (0…1] (получено $widthRaw).',
    );
  }
  if (height <= 0 || height > 1) {
    throw EngineException(
      'высота h должна быть в диапазоне (0…1] (получено $heightRaw).',
    );
  }
  const eps = 1e-9;
  if (x + width > 1 + eps) {
    throw EngineException(
      'область выходит за правую границу: x + w = ${x + width} > 1.',
    );
  }
  if (y + height > 1 + eps) {
    throw EngineException(
      'область выходит за нижнюю границу: y + h = ${y + height} > 1.',
    );
  }
  final mode = _parseMode(modeRaw);
  return switch (mode) {
    PrivacyMode.blur => PrivacyRegion(
      x: x,
      y: y,
      width: width,
      height: height,
      mode: mode,
      strength: _readIntInRange(
        strengthRaw,
        fallback: PrivacyRegion.defaultBlurRadius,
        min: PrivacyRegion.minBlurRadius,
        max: PrivacyRegion.maxBlurRadius,
        label: 'Радиус размытия (strength) для blur',
      ),
    ),
    PrivacyMode.pixelate => PrivacyRegion(
      x: x,
      y: y,
      width: width,
      height: height,
      mode: mode,
      strength: _readIntInRange(
        strengthRaw,
        fallback: PrivacyRegion.defaultPixelBlock,
        min: PrivacyRegion.minPixelBlock,
        max: PrivacyRegion.maxPixelBlock,
        label: 'Размер блока (strength) для pixelate',
      ),
    ),
    PrivacyMode.solid => PrivacyRegion(
      x: x,
      y: y,
      width: width,
      height: height,
      mode: mode,
      solidColor: parseHexColor(
        colorRaw ?? _nonEmpty(strengthRaw),
        label: 'Цвет заливки (solid)',
        fallback: rgbBlack,
      ),
    ),
  };
}

Object? _nonEmpty(Object? value) {
  if (value == null) return null;
  if (value is String && value.trim().isEmpty) return null;
  return value;
}

PrivacyMode _parseMode(Object? raw) {
  if (raw == null) return PrivacyMode.blur;
  final text = '$raw'.trim().toLowerCase();
  if (text.isEmpty) return PrivacyMode.blur;
  switch (text) {
    case 'blur':
    case 'blur_region':
      return PrivacyMode.blur;
    case 'pixelate':
    case 'pixel':
    case 'mosaic':
      return PrivacyMode.pixelate;
    case 'solid':
    case 'fill':
    case 'color':
      return PrivacyMode.solid;
    default:
      throw EngineException(
        'неизвестный режим «$raw». Доступны: blur, pixelate, solid.',
      );
  }
}

double _readDouble(Object? raw, String field) {
  double? value;
  if (raw is num) {
    value = raw.toDouble();
  } else if (raw is String) {
    value = double.tryParse(raw.trim().replaceAll(',', '.'));
  }
  if (value == null || !value.isFinite) {
    throw EngineException('поле «$field» должно быть числом.');
  }
  return value;
}

int _readIntInRange(
  Object? raw, {
  required int fallback,
  required int min,
  required int max,
  required String label,
}) {
  if (raw == null || (raw is String && raw.trim().isEmpty)) return fallback;
  int? value;
  if (raw is int) {
    value = raw;
  } else if (raw is num) {
    if (raw.isFinite && raw == raw.roundToDouble()) {
      value = raw.toInt();
    }
  } else if (raw is String) {
    value = int.tryParse(raw.trim());
  }
  if (value == null) {
    throw EngineException(
      'параметр «$label» должен быть целым числом в диапазоне $min–$max.',
    );
  }
  if (value < min || value > max) {
    throw EngineException(
      'параметр «$label» должен быть в диапазоне $min–$max '
      '(получено $value).',
    );
  }
  return value;
}

/// Ручная редакция областей приватности (размытие/пикселизация/заливка).
///
/// Координаты областей относительные и применяются к изображению уже после
/// EXIF-ориентации (декодер `decodeImageBytes` поворачивает пиксели).
/// Метаданные (EXIF/GPS) результата сбрасываются: редакция приватности не
/// должна оставлять исходные координаты съёмки и теги.
abstract final class ImagePrivacyRedactor {
  /// Применяет все [regions] последовательно к копии [source].
  static img.Image apply(img.Image source, List<PrivacyRegion> regions) {
    final output = toRgbImage(source);
    for (final region in regions) {
      _applyRegion(output, region);
    }
    output.exif = img.ExifData();
    return output;
  }

  static void _applyRegion(img.Image image, PrivacyRegion region) {
    final width = image.width;
    final height = image.height;
    if (width <= 0 || height <= 0) return;
    final x0 = math.max(0, math.min(width - 1, (region.x * width).floor()));
    final y0 = math.max(0, math.min(height - 1, (region.y * height).floor()));
    final x1 = math.max(
      x0 + 1,
      math.min(width, ((region.x + region.width) * width).ceil()),
    );
    final y1 = math.max(
      y0 + 1,
      math.min(height, ((region.y + region.height) * height).ceil()),
    );
    if (x1 <= x0 || y1 <= y0) return;
    switch (region.mode) {
      case PrivacyMode.solid:
        _fillSolid(image, x0, y0, x1, y1, region.solidColor);
      case PrivacyMode.pixelate:
        _pixelate(image, x0, y0, x1, y1, region.strength);
      case PrivacyMode.blur:
        _blur(image, x0, y0, x1, y1, region.strength);
    }
  }

  static void _fillSolid(
    img.Image image,
    int x0,
    int y0,
    int x1,
    int y1,
    RgbColor color,
  ) {
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        image.setPixelRgb(x, y, color.r, color.g, color.b);
      }
    }
  }

  static void _pixelate(
    img.Image image,
    int x0,
    int y0,
    int x1,
    int y1,
    int block,
  ) {
    for (var blockY = y0; blockY < y1; blockY += block) {
      final endY = math.min(y1, blockY + block);
      for (var blockX = x0; blockX < x1; blockX += block) {
        final endX = math.min(x1, blockX + block);
        var sumR = 0;
        var sumG = 0;
        var sumB = 0;
        var count = 0;
        for (var y = blockY; y < endY; y++) {
          for (var x = blockX; x < endX; x++) {
            final pixel = image.getPixel(x, y);
            sumR += pixel.r.round();
            sumG += pixel.g.round();
            sumB += pixel.b.round();
            count++;
          }
        }
        if (count == 0) continue;
        final avgR = (sumR / count).round().clamp(0, 255);
        final avgG = (sumG / count).round().clamp(0, 255);
        final avgB = (sumB / count).round().clamp(0, 255);
        for (var y = blockY; y < endY; y++) {
          for (var x = blockX; x < endX; x++) {
            image.setPixelRgb(x, y, avgR, avgG, avgB);
          }
        }
      }
    }
  }

  static void _blur(
    img.Image image,
    int x0,
    int y0,
    int x1,
    int y1,
    int radius,
  ) {
    final cropX0 = math.max(0, x0 - radius);
    final cropY0 = math.max(0, y0 - radius);
    final cropX1 = math.min(image.width, x1 + radius);
    final cropY1 = math.min(image.height, y1 + radius);
    final cropWidth = cropX1 - cropX0;
    final cropHeight = cropY1 - cropY0;
    if (cropWidth <= 0 || cropHeight <= 0) return;
    final crop = img.copyCrop(
      image,
      x: cropX0,
      y: cropY0,
      width: cropWidth,
      height: cropHeight,
    );
    final blurred = img.gaussianBlur(crop, radius: radius);
    final regionWidth = x1 - x0;
    final regionHeight = y1 - y0;
    for (var y = 0; y < regionHeight; y++) {
      final sourceY = y0 - cropY0 + y;
      if (sourceY < 0 || sourceY >= blurred.height) continue;
      for (var x = 0; x < regionWidth; x++) {
        final sourceX = x0 - cropX0 + x;
        if (sourceX < 0 || sourceX >= blurred.width) continue;
        final sourcePixel = blurred.getPixel(sourceX, sourceY);
        image.setPixelRgb(
          x0 + x,
          y0 + y,
          sourcePixel.r,
          sourcePixel.g,
          sourcePixel.b,
        );
      }
    }
  }
}
