/// Ошибка конвертации единиц (сообщение на русском языке).
class UnitConversionException implements Exception {
  const UnitConversionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Описание единицы измерения внутри категории.
class UnitDefinition {
  const UnitDefinition({
    required this.id,
    required this.symbol,
    required this.labelKey,
    this.factor = 1,
    this.toBase,
    this.fromBase,
  });

  /// Стабильный идентификатор (используется в UI и тестах).
  final String id;

  /// Краткое обозначение («км», «°C», «МБ»).
  final String symbol;

  /// Ключ локализации полного названия единицы.
  final String labelKey;

  /// Множитель к базовой единице категории (для линейных единиц).
  final double factor;

  /// Нелинейное преобразование в базовую единицу (температура).
  final double Function(double value)? toBase;

  /// Нелинейное преобразование из базовой единицы (температура).
  final double Function(double value)? fromBase;
}

/// Категория единиц измерения (длина, масса, температура и т.д.).
class UnitCategory {
  const UnitCategory({
    required this.id,
    required this.labelKey,
    required this.units,
  });

  final String id;

  /// Ключ локализации названия категории.
  final String labelKey;

  final List<UnitDefinition> units;
}

double _identity(double value) => value;

double _fahrenheitToCelsius(double value) => (value - 32) * 5 / 9;

double _celsiusToFahrenheit(double value) => value * 9 / 5 + 32;

double _kelvinToCelsius(double value) => value - 273.15;

double _celsiusToKelvin(double value) => value + 273.15;

/// Офлайн-конвертер единиц измерения (чистый Dart, без сети).
///
/// Поддерживаются длина, масса, температура (нелинейно), площадь, объём,
/// скорость, время и данные (1 КБ = 1024 байта). Ошибки — исключения
/// [UnitConversionException] с русским текстом.
abstract final class UnitConverter {
  static const String lengthId = 'length';
  static const String massId = 'mass';
  static const String temperatureId = 'temperature';
  static const String areaId = 'area';
  static const String volumeId = 'volume';
  static const String speedId = 'speed';
  static const String timeId = 'time';
  static const String dataId = 'data';

  static final List<UnitCategory> categories = List<UnitCategory>.unmodifiable(
    <UnitCategory>[
      const UnitCategory(
        id: lengthId,
        labelKey: 'utilities.unitConverter.category.length',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'mm',
            symbol: 'мм',
            labelKey: 'utilities.unitConverter.unit.mm',
            factor: 0.001,
          ),
          UnitDefinition(
            id: 'cm',
            symbol: 'см',
            labelKey: 'utilities.unitConverter.unit.cm',
            factor: 0.01,
          ),
          UnitDefinition(
            id: 'm',
            symbol: 'м',
            labelKey: 'utilities.unitConverter.unit.m',
            factor: 1,
          ),
          UnitDefinition(
            id: 'km',
            symbol: 'км',
            labelKey: 'utilities.unitConverter.unit.km',
            factor: 1000,
          ),
          UnitDefinition(
            id: 'inch',
            symbol: 'дюйм',
            labelKey: 'utilities.unitConverter.unit.inch',
            factor: 0.0254,
          ),
          UnitDefinition(
            id: 'foot',
            symbol: 'фут',
            labelKey: 'utilities.unitConverter.unit.foot',
            factor: 0.3048,
          ),
          UnitDefinition(
            id: 'yard',
            symbol: 'ярд',
            labelKey: 'utilities.unitConverter.unit.yard',
            factor: 0.9144,
          ),
          UnitDefinition(
            id: 'mile',
            symbol: 'миля',
            labelKey: 'utilities.unitConverter.unit.mile',
            factor: 1609.344,
          ),
        ],
      ),
      const UnitCategory(
        id: massId,
        labelKey: 'utilities.unitConverter.category.mass',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'mg',
            symbol: 'мг',
            labelKey: 'utilities.unitConverter.unit.mg',
            factor: 0.000001,
          ),
          UnitDefinition(
            id: 'g',
            symbol: 'г',
            labelKey: 'utilities.unitConverter.unit.g',
            factor: 0.001,
          ),
          UnitDefinition(
            id: 'kg',
            symbol: 'кг',
            labelKey: 'utilities.unitConverter.unit.kg',
            factor: 1,
          ),
          UnitDefinition(
            id: 'ton',
            symbol: 'т',
            labelKey: 'utilities.unitConverter.unit.ton',
            factor: 1000,
          ),
          UnitDefinition(
            id: 'ounce',
            symbol: 'унция',
            labelKey: 'utilities.unitConverter.unit.ounce',
            factor: 0.028349523125,
          ),
          UnitDefinition(
            id: 'pound',
            symbol: 'фунт',
            labelKey: 'utilities.unitConverter.unit.pound',
            factor: 0.45359237,
          ),
        ],
      ),
      UnitCategory(
        id: temperatureId,
        labelKey: 'utilities.unitConverter.category.temperature',
        units: <UnitDefinition>[
          const UnitDefinition(
            id: 'c',
            symbol: '°C',
            labelKey: 'utilities.unitConverter.unit.c',
            toBase: _identity,
            fromBase: _identity,
          ),
          const UnitDefinition(
            id: 'f',
            symbol: '°F',
            labelKey: 'utilities.unitConverter.unit.f',
            toBase: _fahrenheitToCelsius,
            fromBase: _celsiusToFahrenheit,
          ),
          const UnitDefinition(
            id: 'k',
            symbol: 'K',
            labelKey: 'utilities.unitConverter.unit.k',
            toBase: _kelvinToCelsius,
            fromBase: _celsiusToKelvin,
          ),
        ],
      ),
      const UnitCategory(
        id: areaId,
        labelKey: 'utilities.unitConverter.category.area',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'm2',
            symbol: 'м²',
            labelKey: 'utilities.unitConverter.unit.m2',
            factor: 1,
          ),
          UnitDefinition(
            id: 'km2',
            symbol: 'км²',
            labelKey: 'utilities.unitConverter.unit.km2',
            factor: 1000000,
          ),
          UnitDefinition(
            id: 'ha',
            symbol: 'га',
            labelKey: 'utilities.unitConverter.unit.ha',
            factor: 10000,
          ),
          UnitDefinition(
            id: 'ar',
            symbol: 'ар',
            labelKey: 'utilities.unitConverter.unit.ar',
            factor: 100,
          ),
          UnitDefinition(
            id: 'ft2',
            symbol: 'фут²',
            labelKey: 'utilities.unitConverter.unit.ft2',
            factor: 0.09290304,
          ),
          UnitDefinition(
            id: 'acre',
            symbol: 'акр',
            labelKey: 'utilities.unitConverter.unit.acre',
            factor: 4046.8564224,
          ),
        ],
      ),
      const UnitCategory(
        id: volumeId,
        labelKey: 'utilities.unitConverter.category.volume',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'ml',
            symbol: 'мл',
            labelKey: 'utilities.unitConverter.unit.ml',
            factor: 0.001,
          ),
          UnitDefinition(
            id: 'l',
            symbol: 'л',
            labelKey: 'utilities.unitConverter.unit.l',
            factor: 1,
          ),
          UnitDefinition(
            id: 'm3',
            symbol: 'м³',
            labelKey: 'utilities.unitConverter.unit.m3',
            factor: 1000,
          ),
          UnitDefinition(
            id: 'tsp',
            symbol: 'ч. л.',
            labelKey: 'utilities.unitConverter.unit.tsp',
            factor: 0.005,
          ),
          UnitDefinition(
            id: 'tbsp',
            symbol: 'ст. л.',
            labelKey: 'utilities.unitConverter.unit.tbsp',
            factor: 0.015,
          ),
        ],
      ),
      const UnitCategory(
        id: speedId,
        labelKey: 'utilities.unitConverter.category.speed',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'mps',
            symbol: 'м/с',
            labelKey: 'utilities.unitConverter.unit.mps',
            factor: 1,
          ),
          UnitDefinition(
            id: 'kmh',
            symbol: 'км/ч',
            labelKey: 'utilities.unitConverter.unit.kmh',
            factor: 1 / 3.6,
          ),
          UnitDefinition(
            id: 'mph',
            symbol: 'миль/ч',
            labelKey: 'utilities.unitConverter.unit.mph',
            factor: 0.44704,
          ),
          UnitDefinition(
            id: 'knot',
            symbol: 'узел',
            labelKey: 'utilities.unitConverter.unit.knot',
            factor: 1852 / 3600,
          ),
        ],
      ),
      const UnitCategory(
        id: timeId,
        labelKey: 'utilities.unitConverter.category.time',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'ms',
            symbol: 'мс',
            labelKey: 'utilities.unitConverter.unit.ms',
            factor: 0.001,
          ),
          UnitDefinition(
            id: 's',
            symbol: 'с',
            labelKey: 'utilities.unitConverter.unit.s',
            factor: 1,
          ),
          UnitDefinition(
            id: 'min',
            symbol: 'мин',
            labelKey: 'utilities.unitConverter.unit.min',
            factor: 60,
          ),
          UnitDefinition(
            id: 'h',
            symbol: 'ч',
            labelKey: 'utilities.unitConverter.unit.h',
            factor: 3600,
          ),
          UnitDefinition(
            id: 'day',
            symbol: 'сутки',
            labelKey: 'utilities.unitConverter.unit.day',
            factor: 86400,
          ),
          UnitDefinition(
            id: 'week',
            symbol: 'неделя',
            labelKey: 'utilities.unitConverter.unit.week',
            factor: 604800,
          ),
        ],
      ),
      const UnitCategory(
        id: dataId,
        labelKey: 'utilities.unitConverter.category.data',
        units: <UnitDefinition>[
          UnitDefinition(
            id: 'bit',
            symbol: 'бит',
            labelKey: 'utilities.unitConverter.unit.bit',
            factor: 0.125,
          ),
          UnitDefinition(
            id: 'byte',
            symbol: 'байт',
            labelKey: 'utilities.unitConverter.unit.byte',
            factor: 1,
          ),
          UnitDefinition(
            id: 'kb',
            symbol: 'КБ',
            labelKey: 'utilities.unitConverter.unit.kb',
            factor: 1024,
          ),
          UnitDefinition(
            id: 'mb',
            symbol: 'МБ',
            labelKey: 'utilities.unitConverter.unit.mb',
            factor: 1048576,
          ),
          UnitDefinition(
            id: 'gb',
            symbol: 'ГБ',
            labelKey: 'utilities.unitConverter.unit.gb',
            factor: 1073741824,
          ),
          UnitDefinition(
            id: 'tb',
            symbol: 'ТБ',
            labelKey: 'utilities.unitConverter.unit.tb',
            factor: 1099511627776,
          ),
        ],
      ),
    ],
  );

  /// Находит категорию по идентификатору или бросает русскую ошибку.
  static UnitCategory categoryById(String categoryId) {
    for (final category in categories) {
      if (category.id == categoryId) return category;
    }
    throw UnitConversionException(
      'Неизвестная категория единиц: «$categoryId».',
    );
  }

  /// Находит единицу внутри категории или бросает русскую ошибку.
  static UnitDefinition unitById(String categoryId, String unitId) {
    final category = categoryById(categoryId);
    for (final unit in category.units) {
      if (unit.id == unitId) return unit;
    }
    throw UnitConversionException(
      'Неизвестная единица «$unitId» в категории «$categoryId».',
    );
  }

  /// Пересчитывает [value] из единицы [fromId] в [toId] внутри категории.
  static double convert(
    String categoryId,
    String fromId,
    String toId,
    double value,
  ) {
    if (!value.isFinite) {
      throw const UnitConversionException(
        'Значение должно быть конечным числом.',
      );
    }
    final from = unitById(categoryId, fromId);
    final to = unitById(categoryId, toId);
    final base = from.toBase != null
        ? from.toBase!(value)
        : value * from.factor;
    final result = to.fromBase != null ? to.fromBase!(base) : base / to.factor;
    if (!result.isFinite) {
      throw const UnitConversionException(
        'Результат вне допустимого числового диапазона.',
      );
    }
    return result;
  }

  /// Форматирует число результата: до 6 знаков после запятой, без хвостовых
  /// нулей; очень большие/малые значения — в экспоненциальной записи.
  static String formatNumber(double value, {int maxFractionDigits = 6}) {
    if (!value.isFinite) {
      throw const UnitConversionException(
        'Значение должно быть конечным числом.',
      );
    }
    if (value == 0) return '0';
    final abs = value.abs();
    if (abs >= 1e15 || abs < 1e-6) {
      var text = value.toStringAsExponential(6);
      final split = text.indexOf('e');
      if (split > 0) {
        var mantissa = text.substring(0, split);
        final exponent = text.substring(split);
        if (mantissa.contains('.')) {
          mantissa = mantissa
              .replaceFirst(RegExp(r'0+$'), '')
              .replaceFirst(RegExp(r'\.$'), '');
        }
        text = '$mantissa$exponent';
      }
      return text.replaceFirst('e+', 'e');
    }
    var text = value.toStringAsFixed(maxFractionDigits);
    if (text.contains('.')) {
      text = text
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
    }
    if (text == '-0') return '0';
    return text;
  }

  /// Пересчитывает значение и возвращает строку вида «12.5 км».
  static String formatResult(
    String categoryId,
    String fromId,
    String toId,
    double value, {
    int maxFractionDigits = 6,
  }) {
    final to = unitById(categoryId, toId);
    final result = convert(categoryId, fromId, toId, value);
    final number = formatNumber(result, maxFractionDigits: maxFractionDigits);
    return '$number ${to.symbol}';
  }
}
