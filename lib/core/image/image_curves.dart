import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../error/app_exception.dart';
import 'image_pixel_utils.dart';

/// Точка кривой `(x, y)` в нормализованных координатах 0..1.
class CurvePoint {
  const CurvePoint(this.x, this.y);

  final double x;
  final double y;

  @override
  String toString() => '${formatCurveNumber(x)}:${formatCurveNumber(y)}';
}

/// Форматирует координату кривой без лишних нулей (`0`, `0.5`, `0.6`, `1`).
String formatCurveNumber(double value) {
  var text = value.toStringAsFixed(4);
  if (text.contains('.')) {
    text = text.replaceFirst(RegExp(r'0+$'), '');
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  }
  return text;
}

/// Кривые и уровни изображения (тон-коррекция) на `package:image`.
///
/// Порядок преобразования одного канала (LUT 256):
/// 1. уровни: `v' = clamp((v - black) / (white - black), 0, 1)`;
/// 2. гамма: `v'' = v' ^ (1 / gamma)` (gamma > 1 — светлее, < 1 — темнее);
/// 3. кривая: монотонная кусочно-линейная интерполяция по точкам `(x, y)`
///    (вне крайних точек — горизонтальное продолжение).
abstract final class ImageCurves {
  static const int minPoints = 2;
  static const int maxPoints = 17;
  static const double minGamma = 0.1;
  static const double maxGamma = 5;
  static const double defaultBlack = 0;
  static const double defaultWhite = 1;
  static const double defaultGamma = 1;

  /// Канонические каналы: `rgb` (мастер-кривая для всех каналов), `r`, `g`, `b`.
  static const List<String> channels = <String>['rgb', 'r', 'g', 'b'];

  /// Приводит канал к `rgb`/`r`/`g`/`b` (`all` — алиас `rgb`).
  static String normalizeChannel(Object? raw) {
    final text = raw == null ? '' : '$raw'.trim().toLowerCase();
    if (text.isEmpty) return 'rgb';
    switch (text) {
      case 'rgb':
      case 'all':
      case 'master':
        return 'rgb';
      case 'r':
      case 'red':
        return 'r';
      case 'g':
      case 'green':
        return 'g';
      case 'b':
      case 'blue':
        return 'b';
      default:
        throw EngineException(
          'Неизвестный канал кривых «$raw». Доступны: rgb, r, g, b '
          '(all = rgb).',
        );
    }
  }

  /// Проверяет уровни: `0 ≤ black < white ≤ 1`, `0.1 ≤ gamma ≤ 5`.
  static void validateLevels({
    double black = defaultBlack,
    double white = defaultWhite,
    double gamma = defaultGamma,
  }) {
    checkDoubleRange(black, 0, 1, 'Чёрная точка');
    checkDoubleRange(white, 0, 1, 'Белая точка');
    checkDoubleRange(gamma, minGamma, maxGamma, 'Гамма');
    if (black >= white) {
      throw EngineException(
        'Чёрная точка (${formatRangeNumber(black)}) должна быть меньше белой '
        '(${formatRangeNumber(white)}).',
      );
    }
  }

  /// Разбирает точки кривой из строки `"0:0,0.5:0.6,1:1"`, списка строк
  /// `"x:y"`, списка `[x, y]`, объектов `{x, y}` или их смеси.
  ///
  /// Возвращает `null` для `null`/пустой строки/пустого списка. Требования:
  /// 2..17 точек, `0 ≤ x, y ≤ 1`, `x` строго возрастает.
  static List<CurvePoint>? parsePoints(Object? raw) {
    if (raw == null) return null;
    if (raw is String) {
      final text = raw.trim();
      if (text.isEmpty) return null;
      final tokens = text
          .split(RegExp(r'[,;\n]+'))
          .map((token) => token.trim())
          .where((token) => token.isNotEmpty)
          .toList(growable: false);
      if (tokens.isEmpty) return null;
      final points = <CurvePoint>[];
      for (var i = 0; i < tokens.length; i++) {
        points.add(_parsePointToken(tokens[i], i + 1));
      }
      return validatePoints(points);
    }
    if (raw is Map) {
      return validatePoints(<CurvePoint>[_parsePointMap(raw, 1)]);
    }
    if (raw is List) {
      if (raw.isEmpty) return null;
      final points = <CurvePoint>[];
      for (var i = 0; i < raw.length; i++) {
        final entry = raw[i];
        if (entry is Map) {
          points.add(_parsePointMap(entry, i + 1));
        } else if (entry is List) {
          if (entry.length != 2) {
            throw EngineException(
              'Точка кривой #${i + 1} должна содержать ровно два числа [x, y].',
            );
          }
          points.add(
            _makePoint(
              _toCoordinate(entry[0], 'x', i + 1),
              _toCoordinate(entry[1], 'y', i + 1),
              i + 1,
            ),
          );
        } else if (entry is String) {
          points.add(_parsePointToken(entry, i + 1));
        } else {
          throw EngineException(
            'Точка кривой #${i + 1} должна быть строкой «x:y», списком [x, y] '
            'или объектом {x, y}.',
          );
        }
      }
      return validatePoints(points);
    }
    throw const EngineException(
      'Параметр points должен быть строкой «0:0,0.5:0.6,1:1» или списком '
      'точек.',
    );
  }

  /// Проверяет список точек: 2..17, координаты 0..1, `x` строго возрастает.
  static List<CurvePoint> validatePoints(List<CurvePoint> points) {
    if (points.length < minPoints || points.length > maxPoints) {
      throw EngineException(
        'Кривая должна содержать от $minPoints до $maxPoints точек '
        '(получено ${points.length}).',
      );
    }
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      _checkCoordinate(point.x, 'x', i + 1);
      _checkCoordinate(point.y, 'y', i + 1);
      if (i > 0 && point.x <= points[i - 1].x) {
        throw EngineException(
          'Координаты x точек кривой должны строго возрастать '
          '(точка ${i + 1}: ${formatCurveNumber(point.x)} ≤ '
          '${formatCurveNumber(points[i - 1].x)}).',
        );
      }
    }
    return List<CurvePoint>.unmodifiable(points);
  }

  static CurvePoint _parsePointToken(String token, int index) {
    final parts = token
        .split(RegExp(r':'))
        .map((part) => part.trim())
        .toList(growable: false);
    if (parts.length != 2) {
      throw EngineException(
        'Точка кривой #$index «$token» должна иметь формат «x:y».',
      );
    }
    return _makePoint(
      _toCoordinate(parts[0], 'x', index),
      _toCoordinate(parts[1], 'y', index),
      index,
    );
  }

  static CurvePoint _parsePointMap(Map<Object?, Object?> map, int index) {
    if (!map.containsKey('x') || !map.containsKey('y')) {
      throw EngineException(
        'Точка кривой #$index должна содержать поля x и y.',
      );
    }
    return _makePoint(
      _toCoordinate(map['x'], 'x', index),
      _toCoordinate(map['y'], 'y', index),
      index,
    );
  }

  static double _toCoordinate(Object? raw, String axis, int index) {
    double? parsed;
    if (raw is num) {
      parsed = raw.toDouble();
    } else if (raw is String) {
      parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    }
    if (parsed == null || !parsed.isFinite) {
      throw EngineException(
        'Координата $axis точки кривой #$index должна быть числом 0…1.',
      );
    }
    _checkCoordinate(parsed, axis, index);
    return parsed;
  }

  static void _checkCoordinate(double value, String axis, int index) {
    if (!value.isFinite || value < 0 || value > 1) {
      throw EngineException(
        'Координата $axis точки кривой #$index должна быть в диапазоне 0…1 '
        '(получено ${formatRangeNumber(value)}).',
      );
    }
  }

  static CurvePoint _makePoint(double x, double y, int index) {
    if (!x.isFinite || x < 0 || x > 1) {
      throw EngineException(
        'Координата x точки кривой #$index должна быть в диапазоне 0…1.',
      );
    }
    if (!y.isFinite || y < 0 || y > 1) {
      throw EngineException(
        'Координата y точки кривой #$index должна быть в диапазоне 0…1.',
      );
    }
    return CurvePoint(x, y);
  }

  /// Строка точек в каноническом формате `0:0,0.5:0.6,1:1`.
  static String formatPoints(List<CurvePoint>? points) {
    if (points == null || points.isEmpty) return '';
    return points.map((point) => point.toString()).join(',');
  }

  /// Строит таблицу LUT 256 значений для одного канала.
  static Uint8List buildLut({
    List<CurvePoint>? points,
    double black = defaultBlack,
    double white = defaultWhite,
    double gamma = defaultGamma,
  }) {
    validateLevels(black: black, white: white, gamma: gamma);
    final validatedPoints = points == null ? null : validatePoints(points);
    final lut = Uint8List(256);
    final range = white - black;
    final invGamma = 1 / gamma;
    for (var i = 0; i < 256; i++) {
      var value = i / 255;
      if (black != 0 || white != 1) {
        value = ((value - black) / range).clamp(0.0, 1.0).toDouble();
      }
      if (gamma != 1) {
        value = value <= 0 ? 0 : math.pow(value, invGamma).toDouble();
      }
      if (validatedPoints != null) {
        value = _interpolate(validatedPoints, value);
      }
      value = value.clamp(0.0, 1.0).toDouble();
      lut[i] = (value * 255).round().clamp(0, 255);
    }
    return lut;
  }

  static double _interpolate(List<CurvePoint> points, double x) {
    if (x <= points.first.x) return points.first.y;
    if (x >= points.last.x) return points.last.y;
    for (var i = 1; i < points.length; i++) {
      final previous = points[i - 1];
      final next = points[i];
      if (x <= next.x) {
        final t = (x - previous.x) / (next.x - previous.x);
        return previous.y + (next.y - previous.y) * t;
      }
    }
    return points.last.y;
  }

  /// Применяет кривые/уровни к копии [source].
  ///
  /// [channel] — `rgb` (все каналы одной кривой), `r`, `g` или `b` (только
  /// выбранный канал).
  static img.Image apply(
    img.Image source, {
    String channel = 'rgb',
    List<CurvePoint>? points,
    double black = defaultBlack,
    double white = defaultWhite,
    double gamma = defaultGamma,
  }) {
    final normalizedChannel = normalizeChannel(channel);
    validateLevels(black: black, white: white, gamma: gamma);
    final validatedPoints = points == null ? null : validatePoints(points);
    final lut = buildLut(
      points: validatedPoints,
      black: black,
      white: white,
      gamma: gamma,
    );
    final output = toRgbOrRgbaCopy(source);
    final maxValue = output.maxChannelValue.toDouble();
    final applyRed = normalizedChannel == 'rgb' || normalizedChannel == 'r';
    final applyGreen = normalizedChannel == 'rgb' || normalizedChannel == 'g';
    final applyBlue = normalizedChannel == 'rgb' || normalizedChannel == 'b';
    final identity =
        validatedPoints == null &&
        black == defaultBlack &&
        white == defaultWhite &&
        gamma == defaultGamma;
    if (identity) return output;
    for (final pixel in output) {
      if (applyRed) {
        pixel.r = lut[_lutIndex(pixel.r, maxValue)] * maxValue / 255;
      }
      if (applyGreen) {
        pixel.g = lut[_lutIndex(pixel.g, maxValue)] * maxValue / 255;
      }
      if (applyBlue) {
        pixel.b = lut[_lutIndex(pixel.b, maxValue)] * maxValue / 255;
      }
    }
    return output;
  }

  static int _lutIndex(num value, double maxValue) {
    if (maxValue <= 0) return 0;
    final normalized = value / maxValue;
    return (normalized * 255).round().clamp(0, 255);
  }
}
