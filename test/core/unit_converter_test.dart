import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/text/unit_converter.dart';

void main() {
  group('UnitConverter: категории', () {
    test('восемь категорий и ожидаемые единицы', () {
      expect(
        UnitConverter.categories.map((category) => category.id).toList(),
        <String>[
          'length',
          'mass',
          'temperature',
          'area',
          'volume',
          'speed',
          'time',
          'data',
        ],
      );
      List<String> ids(String categoryId) =>
          UnitConverter.categoryById(categoryId).units
              .map((unit) => unit.id)
              .toList();
      expect(ids('length'), <String>[
        'mm',
        'cm',
        'm',
        'km',
        'inch',
        'foot',
        'yard',
        'mile',
      ]);
      expect(ids('mass'), <String>['mg', 'g', 'kg', 'ton', 'ounce', 'pound']);
      expect(ids('temperature'), <String>['c', 'f', 'k']);
      expect(ids('area'), <String>['m2', 'km2', 'ha', 'ar', 'ft2', 'acre']);
      expect(ids('volume'), <String>['ml', 'l', 'm3', 'tsp', 'tbsp']);
      expect(ids('speed'), <String>['mps', 'kmh', 'mph', 'knot']);
      expect(ids('time'), <String>['ms', 's', 'min', 'h', 'day', 'week']);
      expect(ids('data'), <String>['bit', 'byte', 'kb', 'mb', 'gb', 'tb']);
    });
  });

  group('UnitConverter: длина, масса, площадь, объём', () {
    test('длина: км/м/см/дюйм/фут/ярд/миля', () {
      expect(UnitConverter.convert('length', 'km', 'm', 1), 1000);
      expect(UnitConverter.convert('length', 'm', 'km', 1500), 1.5);
      expect(
        UnitConverter.convert('length', 'inch', 'cm', 1),
        closeTo(2.54, 1e-9),
      );
      expect(
        UnitConverter.convert('length', 'foot', 'inch', 1),
        closeTo(12, 1e-9),
      );
      expect(
        UnitConverter.convert('length', 'yard', 'foot', 1),
        closeTo(3, 1e-9),
      );
      expect(
        UnitConverter.convert('length', 'mile', 'm', 1),
        closeTo(1609.344, 1e-9),
      );
      expect(UnitConverter.convert('length', 'mm', 'm', 2500), 2.5);
    });

    test('масса: мг/г/кг/т/унция/фунт', () {
      expect(UnitConverter.convert('mass', 'kg', 'g', 1), closeTo(1000, 1e-9));
      expect(
        UnitConverter.convert('mass', 'ton', 'kg', 1),
        closeTo(1000, 1e-9),
      );
      expect(UnitConverter.convert('mass', 'g', 'mg', 1), closeTo(1000, 1e-9));
      expect(
        UnitConverter.convert('mass', 'pound', 'kg', 1),
        closeTo(0.45359237, 1e-12),
      );
      expect(
        UnitConverter.convert('mass', 'ounce', 'g', 1),
        closeTo(28.349523125, 1e-9),
      );
      expect(
        UnitConverter.convert('mass', 'pound', 'ounce', 1),
        closeTo(16, 1e-9),
      );
    });

    test('площадь и объём', () {
      expect(UnitConverter.convert('area', 'ha', 'm2', 1), 10000);
      expect(UnitConverter.convert('area', 'km2', 'ha', 1), 100);
      expect(UnitConverter.convert('area', 'ar', 'm2', 1), 100);
      expect(
        UnitConverter.convert('area', 'acre', 'm2', 1),
        closeTo(4046.8564224, 1e-6),
      );
      expect(
        UnitConverter.convert('area', 'ft2', 'm2', 1),
        closeTo(0.09290304, 1e-12),
      );
      expect(UnitConverter.convert('volume', 'm3', 'l', 1), 1000);
      expect(
        UnitConverter.convert('volume', 'l', 'ml', 1),
        closeTo(1000, 1e-9),
      );
      expect(
        UnitConverter.convert('volume', 'tbsp', 'tsp', 1),
        closeTo(3, 1e-9),
      );
    });
  });

  group('UnitConverter: температура, скорость, время, данные', () {
    test('температура нелинейна: 0°C = 32°F = 273.15 K', () {
      expect(UnitConverter.convert('temperature', 'c', 'f', 0), 32);
      expect(UnitConverter.convert('temperature', 'c', 'k', 0), 273.15);
      expect(UnitConverter.convert('temperature', 'f', 'c', 32), 0);
      expect(UnitConverter.convert('temperature', 'k', 'c', 273.15), 0);
      expect(UnitConverter.convert('temperature', 'c', 'f', 100), 212);
      expect(UnitConverter.convert('temperature', 'c', 'k', 100), 373.15);
      expect(UnitConverter.convert('temperature', 'c', 'f', -40), -40);
      expect(UnitConverter.convert('temperature', 'f', 'k', 32), 273.15);
      expect(UnitConverter.convert('temperature', 'k', 'f', 273.15), 32);
      expect(
        UnitConverter.convert('temperature', 'c', 'f', 37),
        closeTo(98.6, 1e-9),
      );
    });

    test('скорость, время и данные (1024)', () {
      expect(
        UnitConverter.convert('speed', 'kmh', 'mps', 36),
        closeTo(10, 1e-9),
      );
      expect(
        UnitConverter.convert('speed', 'knot', 'kmh', 1),
        closeTo(1.852, 1e-9),
      );
      expect(
        UnitConverter.convert('speed', 'mph', 'kmh', 1),
        closeTo(1.609344, 1e-9),
      );
      expect(UnitConverter.convert('time', 'week', 'day', 1), 7);
      expect(UnitConverter.convert('time', 'day', 'h', 1), 24);
      expect(UnitConverter.convert('time', 'h', 's', 1), 3600);
      expect(UnitConverter.convert('time', 's', 'ms', 1), closeTo(1000, 1e-9));
      expect(UnitConverter.convert('data', 'byte', 'bit', 1), 8);
      expect(UnitConverter.convert('data', 'kb', 'byte', 1), 1024);
      expect(UnitConverter.convert('data', 'gb', 'mb', 1), 1024);
      expect(UnitConverter.convert('data', 'tb', 'gb', 1), 1024);
      expect(UnitConverter.convert('data', 'mb', 'kb', 1), 1024);
      expect(UnitConverter.convert('data', 'gb', 'byte', 1), 1073741824);
    });
  });

  group('UnitConverter: форматирование и ошибки', () {
    test('formatNumber: целые, дроби, экспонента, -0', () {
      expect(UnitConverter.formatNumber(32.0), '32');
      expect(UnitConverter.formatNumber(273.15), '273.15');
      expect(UnitConverter.formatNumber(0), '0');
      expect(UnitConverter.formatNumber(-0.0), '0');
      expect(UnitConverter.formatNumber(1 / 3), '0.333333');
      expect(UnitConverter.formatNumber(1.5), '1.5');
      expect(UnitConverter.formatNumber(1000), '1000');
      expect(UnitConverter.formatNumber(1e-7), '1e-7');
      expect(UnitConverter.formatNumber(1.5e15), '1.5e15');
      expect(
        () => UnitConverter.formatNumber(double.nan),
        throwsA(isA<UnitConversionException>()),
      );
    });

    test('formatResult: число и обозначение единицы', () {
      expect(UnitConverter.formatResult('length', 'm', 'km', 1500), '1.5 км');
      expect(UnitConverter.formatResult('temperature', 'c', 'f', 0), '32 °F');
      expect(
        UnitConverter.formatResult('temperature', 'c', 'k', 0),
        '273.15 K',
      );
      expect(UnitConverter.formatResult('data', 'gb', 'mb', 1), '1024 МБ');
    });

    test('ошибки с русским текстом', () {
      expect(
        () => UnitConverter.convert('unknown', 'm', 'km', 1),
        throwsA(
          isA<UnitConversionException>().having(
            (error) => error.message,
            'message',
            contains('Неизвестная категория'),
          ),
        ),
      );
      expect(
        () => UnitConverter.convert('length', 'parsec', 'km', 1),
        throwsA(
          isA<UnitConversionException>().having(
            (error) => error.message,
            'message',
            contains('Неизвестная единица'),
          ),
        ),
      );
      expect(
        () => UnitConverter.convert('length', 'm', 'km', double.nan),
        throwsA(
          isA<UnitConversionException>().having(
            (error) => error.message,
            'message',
            contains('конечным числом'),
          ),
        ),
      );
      expect(
        () => UnitConverter.convert('length', 'm', 'km', double.infinity),
        throwsA(isA<UnitConversionException>()),
      );
      expect(UnitConverter.convert('data', 'bit', 'bit', 0), 0);
    });
  });
}
