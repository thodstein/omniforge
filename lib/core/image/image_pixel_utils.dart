import 'package:image/image.dart' as img;

import '../error/app_exception.dart';

/// RGB-цвет с каналами 0..255.
class RgbColor {
  const RgbColor(this.r, this.g, this.b);

  final int r;
  final int g;
  final int b;

  /// Строка `#RRGGBB` в верхнем регистре.
  String get hex {
    final rHex = r.toRadixString(16).padLeft(2, '0');
    final gHex = g.toRadixString(16).padLeft(2, '0');
    final bHex = b.toRadixString(16).padLeft(2, '0');
    return '#$rHex$gHex$bHex'.toUpperCase();
  }

  /// Цвет `package:image` для заливок.
  img.Color get color => img.ColorRgb8(r, g, b);

  @override
  bool operator ==(Object other) =>
      other is RgbColor && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(r, g, b);

  @override
  String toString() => hex;
}

const RgbColor rgbWhite = RgbColor(255, 255, 255);
const RgbColor rgbBlack = RgbColor(0, 0, 0);

final RegExp _hexColorPattern = RegExp(r'^#?([0-9a-fA-F]{6}|[0-9a-fA-F]{3})$');

/// Разбирает цвет `#RRGGBB` (допускаются также `RRGGBB` и `#RGB`).
///
/// Для `null`/пустой строки возвращается [fallback], если он задан; иначе —
/// [EngineException] с русским сообщением и именем параметра [label].
RgbColor parseHexColor(
  Object? raw, {
  required String label,
  RgbColor? fallback,
}) {
  if (raw == null || (raw is String && raw.trim().isEmpty)) {
    if (fallback != null) return fallback;
    throw EngineException('Не указан цвет ($label). Ожидается формат #RRGGBB.');
  }
  if (raw is! String) {
    throw EngineException(
      'Параметр «$label» должен быть строкой вида #RRGGBB.',
    );
  }
  final text = raw.trim();
  final match = _hexColorPattern.firstMatch(text);
  if (match == null) {
    throw EngineException(
      'Параметр «$label» должен быть цветом в формате #RRGGBB '
      '(получено «$text»).',
    );
  }
  var hex = match.group(1)!.toUpperCase();
  if (hex.length == 3) {
    hex = '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
  }
  return RgbColor(
    int.parse(hex.substring(0, 2), radix: 16),
    int.parse(hex.substring(2, 4), radix: 16),
    int.parse(hex.substring(4, 6), radix: 16),
  );
}

/// Копия изображения с тремя каналами RGB (альфа отбрасывается).
img.Image toRgbImage(img.Image source) => source.convert(numChannels: 3);

/// Копия изображения с RGB и сохранением альфа-канала, если он был.
img.Image toRgbOrRgbaCopy(img.Image source) =>
    source.convert(numChannels: source.hasAlpha ? 4 : 3);

/// Ограничивает целое значение диапазоном и бросает русскую ошибку.
int checkIntRange(int value, int min, int max, String label) {
  if (value < min || value > max) {
    throw EngineException(
      'Параметр «$label» должен быть в диапазоне $min–$max '
      '(получено $value).',
    );
  }
  return value;
}

/// Ограничивает дробное значение диапазоном и бросает русскую ошибку.
double checkDoubleRange(double value, double min, double max, String label) {
  if (!value.isFinite || value < min || value > max) {
    throw EngineException(
      'Параметр «$label» должен быть числом в диапазоне '
      '${formatRangeNumber(min)}–${formatRangeNumber(max)} '
      '(получено $value).',
    );
  }
  return value;
}

/// Число для сообщений/метрик без лишних нулей и с десятичной точкой.
String formatRangeNumber(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  return value.toString();
}
