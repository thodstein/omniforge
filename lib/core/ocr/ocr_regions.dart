import 'dart:convert';
import 'dart:math' as math;

import 'ocr_models.dart';

const double _containmentEpsilon = 1e-9;

/// Прямоугольная область страницы, текст в которой игнорируется OCR
/// (аналог Umi-OCR `tbpu/ignore_area.py`).
///
/// Координаты нормализованы к размерам страницы: `0` — левый/верхний край,
/// `1` — правый/нижний. Конструктор принимает координаты в любом порядке и
/// нормализует пару (`x0 <= x1`, `y0 <= y1`), но отвергает нечисловые,
/// неконечные значения и выход за пределы `0..1` — ошибка вместо молчаливого
/// `clamp`, чтобы опечатка в параметрах задания не отключала фильтр незаметно.
class OcrIgnoreRegion {
  factory OcrIgnoreRegion({
    required double x0,
    required double y0,
    required double x1,
    required double y1,
  }) {
    final vx0 = _validateCoordinate(x0, 'x0');
    final vy0 = _validateCoordinate(y0, 'y0');
    final vx1 = _validateCoordinate(x1, 'x1');
    final vy1 = _validateCoordinate(y1, 'y1');
    return OcrIgnoreRegion._(
      math.min(vx0, vx1),
      math.min(vy0, vy1),
      math.max(vx0, vx1),
      math.max(vy0, vy1),
    );
  }

  const OcrIgnoreRegion._(this.x0, this.y0, this.x1, this.y1);

  /// Разбирает область из списка `[x0, y0, x1, y1]`.
  ///
  /// Бросает [FormatException] с русским сообщением, если элементов не четыре
  /// или значения не являются числами/выходят за пределы `0..1`.
  factory OcrIgnoreRegion.fromList(List<Object?> values) {
    if (values.length != 4) {
      throw FormatException(
        'Область должна содержать 4 числа [x0, y0, x1, y1], '
        'получено ${values.length}.',
      );
    }
    final x0 = _toDouble(values[0], 'x0');
    final y0 = _toDouble(values[1], 'y0');
    final x1 = _toDouble(values[2], 'x1');
    final y1 = _toDouble(values[3], 'y1');
    return _buildValidated(x0, y0, x1, y1);
  }

  /// Разбирает область из списка `[x0, y0, x1, y1]` или объекта
  /// `{x0, y0, x1, y1}` (ключи обязательны).
  factory OcrIgnoreRegion.fromJson(Object? raw) {
    if (raw is List) {
      return OcrIgnoreRegion.fromList(List<Object?>.of(raw));
    }
    if (raw is! Map) {
      throw const FormatException(
        'Область должна быть списком [x0, y0, x1, y1] '
        'или объектом {x0, y0, x1, y1}.',
      );
    }
    double read(String name) {
      if (!raw.containsKey(name)) {
        throw FormatException('В объекте области отсутствует поле «$name».');
      }
      return _toDouble(raw[name], name);
    }

    return _buildValidated(read('x0'), read('y0'), read('x1'), read('y1'));
  }

  static OcrIgnoreRegion _buildValidated(
    double x0,
    double y0,
    double x1,
    double y1,
  ) {
    try {
      return OcrIgnoreRegion(x0: x0, y0: y0, x1: x1, y1: y1);
    } on ArgumentError catch (error) {
      final field = error.name == null ? '' : ' «${error.name}»';
      throw FormatException('Некорректная область$field: ${error.message}.');
    }
  }

  /// Левая граница (`min(x0, x1)`), 0..1.
  final double x0;

  /// Верхняя граница (`min(y0, y1)`), 0..1.
  final double y0;

  /// Правая граница (`max(x0, x1)`), 0..1.
  final double x1;

  /// Нижняя граница (`max(y0, y1)`), 0..1.
  final double y1;

  /// Проверяет, что нормализованный прямоугольник целиком лежит внутри
  /// области (частичное пересечение не считается попаданием).
  bool containsNormalizedRect(
    double left,
    double top,
    double right,
    double bottom,
  ) {
    final xMin = math.min(left, right);
    final xMax = math.max(left, right);
    final yMin = math.min(top, bottom);
    final yMax = math.max(top, bottom);
    if (!xMin.isFinite || !yMin.isFinite || !xMax.isFinite || !yMax.isFinite) {
      return false;
    }
    return xMin >= x0 - _containmentEpsilon &&
        yMin >= y0 - _containmentEpsilon &&
        xMax <= x1 + _containmentEpsilon &&
        yMax <= y1 + _containmentEpsilon;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'x0': x0,
    'y0': y0,
    'x1': x1,
    'y1': y1,
  };

  @override
  String toString() => 'OcrIgnoreRegion(x0: $x0, y0: $y0, x1: $x1, y1: $y1)';
}

double _validateCoordinate(double value, String name) {
  if (!value.isFinite) {
    throw ArgumentError.value(
      value,
      name,
      'Координата должна быть конечным числом',
    );
  }
  if (value < 0 || value > 1) {
    throw ArgumentError.value(
      value,
      name,
      'Координата должна быть в диапазоне 0…1',
    );
  }
  return value;
}

double _toDouble(Object? value, String name) {
  if (value is num) {
    final result = value.toDouble();
    if (result.isFinite) return result;
    throw FormatException('Поле «$name» должно быть конечным числом.');
  }
  if (value is String) {
    final normalized = value.trim().replaceAll(',', '.');
    if (normalized.isNotEmpty) {
      final parsed = double.tryParse(normalized);
      if (parsed != null && parsed.isFinite) return parsed;
    }
  }
  throw FormatException('Поле «$name» должно быть числом.');
}

/// Проверяет, целиком ли нормализованный прямоугольник (`0..1`) лежит хотя бы
/// в одной области игнорирования.
bool isNormalizedRectIgnored(
  double x0,
  double y0,
  double x1,
  double y1,
  List<OcrIgnoreRegion> regions,
) {
  if (regions.isEmpty) return false;
  for (final region in regions) {
    if (region.containsNormalizedRect(x0, y0, x1, y1)) return true;
  }
  return false;
}

/// Проверяет, нужно ли удалить OCR-блок [block] по областям [regions].
///
/// Как в Umi-OCR `ignore_area.py`, блок удаляется, только если целиком
/// находится внутри хотя бы одной области; частичное пересечение сохраняет
/// блок. Координаты блока переводятся в нормализованные делением на размеры
/// страницы [pageWidth]/[pageHeight]. Если размеры страницы или блока
/// некорректны/нулевые, фильтр для такого блока пропускается (`false`).
bool isBlockIgnored(
  OcrTextBlock block,
  List<OcrIgnoreRegion> regions, {
  required double pageWidth,
  required double pageHeight,
}) {
  if (regions.isEmpty) return false;
  if (!pageWidth.isFinite ||
      !pageHeight.isFinite ||
      pageWidth <= 0 ||
      pageHeight <= 0) {
    return false;
  }
  var left = block.left;
  var top = block.top;
  var right = block.right;
  var bottom = block.bottom;
  final polygon = block.polygon;
  if (polygon != null && polygon.isNotEmpty) {
    left = double.infinity;
    top = double.infinity;
    right = double.negativeInfinity;
    bottom = double.negativeInfinity;
    for (final point in polygon) {
      left = math.min(left, point.x);
      top = math.min(top, point.y);
      right = math.max(right, point.x);
      bottom = math.max(bottom, point.y);
    }
  }
  final xMin = math.min(left, right);
  final xMax = math.max(left, right);
  final yMin = math.min(top, bottom);
  final yMax = math.max(top, bottom);
  if (!xMin.isFinite ||
      !yMin.isFinite ||
      !xMax.isFinite ||
      !yMax.isFinite ||
      xMax <= xMin ||
      yMax <= yMin) {
    // Нет пригодных размеров блока — не фильтруем.
    return false;
  }
  return isNormalizedRectIgnored(
    xMin / pageWidth,
    yMin / pageHeight,
    xMax / pageWidth,
    yMax / pageHeight,
    regions,
  );
}

/// Разбирает параметр задания `ignoreRegions`.
///
/// Поддерживаются:
/// * список областей: `[[x0, y0, x1, y1], ...]` или `[{x0, y0, x1, y1}, ...]`;
/// * одна область: `[x0, y0, x1, y1]` или `{x0, y0, x1, y1}`;
/// * JSON-строка с любым из перечисленных вариантов;
/// * `null`/пустая строка — пустой список.
///
/// Ошибки формата/значений — [FormatException] с русским сообщением.
List<OcrIgnoreRegion> parseOcrIgnoreRegions(Object? raw) {
  if (raw == null) return const <OcrIgnoreRegion>[];
  Object? value = raw;
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return const <OcrIgnoreRegion>[];
    try {
      value = jsonDecode(trimmed);
    } on FormatException {
      throw const FormatException(
        'Параметр ignoreRegions должен содержать корректный JSON '
        '(список областей или объект {x0, y0, x1, y1}).',
      );
    }
  }
  if (value is Map) {
    try {
      return <OcrIgnoreRegion>[OcrIgnoreRegion.fromJson(value)];
    } on FormatException catch (error) {
      throw FormatException('Параметр ignoreRegions: ${error.message}');
    }
  }
  if (value is! List) {
    throw const FormatException(
      'Параметр ignoreRegions должен быть списком областей '
      '[[x0, y0, x1, y1], ...] или [{x0, y0, x1, y1}, ...].',
    );
  }
  if (value.isEmpty) return const <OcrIgnoreRegion>[];
  final singleRegion =
      value.length == 4 &&
      value.every((entry) => entry is num || entry is String);
  if (singleRegion) {
    try {
      return <OcrIgnoreRegion>[
        OcrIgnoreRegion.fromList(List<Object?>.of(value)),
      ];
    } on FormatException catch (error) {
      throw FormatException('Параметр ignoreRegions: ${error.message}');
    }
  }
  final result = <OcrIgnoreRegion>[];
  for (var index = 0; index < value.length; index++) {
    try {
      result.add(OcrIgnoreRegion.fromJson(value[index]));
    } on FormatException catch (error) {
      throw FormatException('Параметр ignoreRegions[$index]: ${error.message}');
    }
  }
  return List<OcrIgnoreRegion>.unmodifiable(result);
}

/// Разбирает процентную полосу игнорирования (`0..40`).
///
/// `null` и пустая строка — `0`. Некорректное значение/выход за диапазон —
/// [FormatException] с именем параметра [name] в сообщении.
double parseOcrIgnorePercent(Object? raw, {required String name}) {
  if (raw == null) return 0;
  if (raw is String && raw.trim().isEmpty) return 0;
  double? value;
  if (raw is num) {
    value = raw.toDouble();
  } else if (raw is String) {
    value = double.tryParse(raw.trim().replaceAll(',', '.'));
  }
  if (value == null || !value.isFinite) {
    throw FormatException(
      'Параметр $name должен быть числом в диапазоне 0…40.',
    );
  }
  if (value < 0 || value > 40) {
    throw FormatException(
      'Параметр $name должен быть в диапазоне 0…40 (получено $raw).',
    );
  }
  return value;
}

/// Собирает итоговый список областей игнорирования из параметров задания:
/// явных `ignoreRegions` и процентных полос `ignoreTopPercent` /
/// `ignoreBottomPercent` (0…40, верхняя и нижняя полосы страницы).
List<OcrIgnoreRegion> buildOcrIgnoreRegions({
  Object? ignoreRegions,
  Object? ignoreTopPercent,
  Object? ignoreBottomPercent,
}) {
  final regions = List<OcrIgnoreRegion>.of(
    parseOcrIgnoreRegions(ignoreRegions),
  );
  final top = parseOcrIgnorePercent(ignoreTopPercent, name: 'ignoreTopPercent');
  final bottom = parseOcrIgnorePercent(
    ignoreBottomPercent,
    name: 'ignoreBottomPercent',
  );
  if (top > 0) {
    regions.add(OcrIgnoreRegion(x0: 0, y0: 0, x1: 1, y1: top / 100));
  }
  if (bottom > 0) {
    regions.add(OcrIgnoreRegion(x0: 0, y0: 1 - bottom / 100, x1: 1, y1: 1));
  }
  return List<OcrIgnoreRegion>.unmodifiable(regions);
}
