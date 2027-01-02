import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/cube_lut.dart';

/// Строит текст .cube размера [size] с функцией значений [value].
String _buildCube({
  required int size,
  required List<double> Function(double r, double g, double b) value,
  String? title,
  String? extraDirectives,
}) {
  final buffer = StringBuffer();
  if (title != null) buffer.writeln('TITLE "$title"');
  buffer.writeln('LUT_3D_SIZE $size');
  if (extraDirectives != null) buffer.writeln(extraDirectives);
  for (var b = 0; b < size; b++) {
    for (var g = 0; g < size; g++) {
      for (var r = 0; r < size; r++) {
        final v = value(r / (size - 1), g / (size - 1), b / (size - 1));
        buffer.writeln('${v[0]} ${v[1]} ${v[2]}');
      }
    }
  }
  return buffer.toString();
}

EngineException _expectError(void Function() action) {
  try {
    action();
  } on EngineException catch (error) {
    return error;
  }
  fail('Ожидалась EngineException');
}

img.Image _pixelImage(int r, int g, int b, {int? a}) {
  final image = img.Image(width: 1, height: 1, numChannels: a == null ? 3 : 4);
  if (a == null) {
    image.setPixelRgb(0, 0, r, g, b);
  } else {
    image.setPixelRgba(0, 0, r, g, b, a);
  }
  return image;
}

List<int> _rgb(img.Image image, [int x = 0, int y = 0]) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

void main() {
  group('parseText', () {
    test('identity-куб: заголовок, домен, трилинейная выборка', () {
      final text = _buildCube(
        size: 2,
        title: 'Identity',
        value: (r, g, b) => <double>[r, g, b],
        extraDirectives: 'DOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n# комментарий',
      );
      final lut = CubeLut.parseText(text);
      expect(lut.size, 2);
      expect(lut.title, 'Identity');
      expect(lut.domainMin, <double>[0, 0, 0]);
      expect(lut.domainMax, <double>[1, 1, 1]);
      expect(lut.table.length, 2 * 2 * 2 * 3);
      final origin = lut.lookup(0, 0, 0);
      expect(origin, <double>[0, 0, 0]);
      final white = lut.lookup(1, 1, 1);
      expect(white, <double>[1, 1, 1]);
      final mid = lut.lookup(0.25, 0.5, 0.75);
      expect(mid[0], closeTo(0.25, 1e-9));
      expect(mid[1], closeTo(0.5, 1e-9));
      expect(mid[2], closeTo(0.75, 1e-9));
    });

    test('порядок данных .cube: красный меняется быстрее всего', () {
      // Перестановка каналов: R_out = b, G_out = r, B_out = g.
      final text = _buildCube(size: 2, value: (r, g, b) => <double>[b, r, g]);
      final lut = CubeLut.parseText(text);
      final sample = lut.lookup(0.25, 0.5, 0.75);
      expect(sample[0], closeTo(0.75, 1e-9));
      expect(sample[1], closeTo(0.25, 1e-9));
      expect(sample[2], closeTo(0.5, 1e-9));
    });

    test('инвертирующий куб N=2 и N=3', () {
      final inv2 = CubeLut.parseText(
        _buildCube(size: 2, value: (r, g, b) => <double>[1 - r, 1 - g, 1 - b]),
      );
      final sample = inv2.lookup(0.25, 0.5, 1);
      expect(sample[0], closeTo(0.75, 1e-9));
      expect(sample[1], closeTo(0.5, 1e-9));
      expect(sample[2], closeTo(0.0, 1e-9));

      final inv3 = CubeLut.parseText(
        _buildCube(size: 3, value: (r, g, b) => <double>[1 - r, 1 - g, 1 - b]),
      );
      expect(inv3.size, 3);
      final mid = inv3.lookup(0.5, 0.5, 0.5);
      expect(mid[0], closeTo(0.5, 1e-9));
      expect(mid[1], closeTo(0.5, 1e-9));
      expect(mid[2], closeTo(0.5, 1e-9));
    });

    test('DOMAIN_MIN/DOMAIN_MAX и LUT_3D_INPUT_RANGE', () {
      final domain = CubeLut.parseText(
        _buildCube(
          size: 2,
          value: (r, g, b) => <double>[r, g, b],
          extraDirectives: 'DOMAIN_MIN 0 0 0\nDOMAIN_MAX 0.5 0.5 0.5',
        ),
      );
      expect(domain.lookup(0.25, 0.25, 0.25), <double>[0.5, 0.5, 0.5]);
      // Вне домена значение ограничивается.
      expect(domain.lookup(1, 1, 1), <double>[1, 1, 1]);

      final shifted = CubeLut.parseText(
        _buildCube(
          size: 2,
          value: (r, g, b) => <double>[r, g, b],
          extraDirectives:
              'DOMAIN_MIN 0.25 0.25 0.25\nDOMAIN_MAX 0.75 0.75 0.75',
        ),
      );
      expect(shifted.lookup(0.5, 0.5, 0.5), <double>[0.5, 0.5, 0.5]);
      expect(shifted.lookup(0.25, 0.25, 0.25), <double>[0, 0, 0]);

      final range = CubeLut.parseText(
        _buildCube(
          size: 2,
          value: (r, g, b) => <double>[r, g, b],
          extraDirectives: 'LUT_3D_INPUT_RANGE 0 2',
        ),
      );
      expect(range.domainMax, <double>[2, 2, 2]);
      expect(range.lookup(1, 1, 1), <double>[0.5, 0.5, 0.5]);
    });

    test('TITLE без кавычек и отсутствующий TITLE', () {
      final plain = CubeLut.parseText(
        'TITLE My Lut\nLUT_3D_SIZE 2\n${List<String>.filled(8, '0 0 0').join('\n')}',
      );
      expect(plain.title, 'My Lut');
      final noTitle = CubeLut.parseText(
        'LUT_3D_SIZE 2\n${List<String>.filled(8, '0.5 0.5 0.5').join('\n')}',
      );
      expect(noTitle.title, isNull);
      expect(noTitle.lookup(0.3, 0.4, 0.5), <double>[0.5, 0.5, 0.5]);
    });

    test('ошибки директив и данных', () {
      expect(
        _expectError(() => CubeLut.parseText('0 0 0\n')).message,
        contains('LUT_3D_SIZE'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE 2\n')).message,
        contains('Ожидалось 8 строк'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE 1\n0 0 0\n')).message,
        contains('2–65'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE 66\n')).message,
        contains('2–65'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_1D_SIZE 16\n')).message,
        contains('1D-LUT'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\n${List<String>.filled(9, '0 0 0').join('\n')}',
          ),
        ).message,
        contains('получено 9'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\n1.5 0 0\n${List<String>.filled(7, '0 0 0').join('\n')}',
          ),
        ).message,
        contains('0…1'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\n0 x 0\n${List<String>.filled(7, '0 0 0').join('\n')}',
          ),
        ).message,
        contains('Некорректное число'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\n0 0\n${List<String>.filled(7, '0 0 0').join('\n')}',
          ),
        ).message,
        contains('3 числа'),
      );
      expect(
        _expectError(() => CubeLut.parseText('FOO 1\n')).message,
        contains('Неподдерживаемая директива'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE 2\nLUT_3D_SIZE 2\n'))
            .message,
        contains('Повторная директива LUT_3D_SIZE'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\nDOMAIN_MAX 0.5 0.5 0.5\nDOMAIN_MAX 1 1 1\n',
          ),
        ).message,
        contains('Повторная директива DOMAIN_MAX'),
      );
      expect(
        _expectError(
          () => CubeLut.parseText(
            'LUT_3D_SIZE 2\nDOMAIN_MIN 0.8 0 0\nDOMAIN_MAX 0.5 1 1\n'
            '${List<String>.filled(8, '0 0 0').join('\n')}',
          ),
        ).message,
        contains('домен'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE\n')).message,
        contains('одно число'),
      );
      expect(
        _expectError(() => CubeLut.parseText('LUT_3D_SIZE abc\n')).message,
        contains('Некорректный размер'),
      );
    });

    test('parseBytes: UTF-8 и лимит 16 МБ', () {
      final valid = Uint8List.fromList(
        'LUT_3D_SIZE 2\n${List<String>.filled(8, '0 0 0').join('\n')}'
            .codeUnits,
      );
      expect(CubeLut.parseBytes(valid).size, 2);
      expect(
        _expectError(() => CubeLut.parseBytes(<int>[0xFF, 0xFE, 0xFD])).message,
        contains('UTF-8'),
      );
      final tooBig = Uint8List(CubeLut.maxFileBytes + 1);
      expect(
        _expectError(() => CubeLut.parseBytes(tooBig)).message,
        contains('слишком большой'),
      );
    });
  });

  group('apply', () {
    test('инверсия с intensity 100/50/0 и сохранение альфы', () {
      final lut = CubeLut.parseText(
        _buildCube(size: 2, value: (r, g, b) => <double>[1 - r, 1 - g, 1 - b]),
      );
      final black = _pixelImage(0, 0, 0);
      expect(_rgb(lut.apply(black, intensity: 1)), <int>[255, 255, 255]);
      final half = _rgb(lut.apply(black, intensity: 0.5));
      expect(half[0], closeTo(128, 1));
      expect(half[1], closeTo(128, 1));
      expect(half[2], closeTo(128, 1));
      expect(_rgb(lut.apply(black, intensity: 0)), <int>[0, 0, 0]);

      final rgba = _pixelImage(10, 20, 30, a: 77);
      final applied = lut.apply(rgba, intensity: 1);
      expect(applied.getPixel(0, 0).a.toInt(), 77);
      expect(_rgb(applied), <int>[245, 235, 225]);
      expect(_rgb(rgba), <int>[10, 20, 30]);
    });

    test('ошибки интенсивности', () {
      final lut = CubeLut.parseText(
        _buildCube(size: 2, value: (r, g, b) => <double>[r, g, b]),
      );
      final image = _pixelImage(1, 2, 3);
      expect(
        _expectError(() => lut.apply(image, intensity: 1.5)).message,
        contains('Интенсивность'),
      );
      expect(
        _expectError(() => lut.apply(image, intensity: -0.1)).message,
        contains('Интенсивность'),
      );
    });
  });
}
