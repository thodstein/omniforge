import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_collage.dart';

img.Image _solid(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

img.Image _topBottom(int width, int height, int topR, int topG, int topB) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (y < height / 2) {
        image.setPixelRgb(x, y, topR, topG, topB);
      } else {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  return image;
}

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

EngineException _expectError(void Function() action) {
  try {
    action();
  } on EngineException catch (error) {
    return error;
  }
  fail('Ожидалась EngineException');
}

void main() {
  group('normalizeFit и rowsFor', () {
    test('алиасы и ошибка', () {
      expect(ImageCollage.normalizeFit(null), 'cover');
      expect(ImageCollage.normalizeFit(''), 'cover');
      expect(ImageCollage.normalizeFit('COVER'), 'cover');
      expect(ImageCollage.normalizeFit('fill'), 'cover');
      expect(ImageCollage.normalizeFit('contain'), 'contain');
      expect(ImageCollage.normalizeFit('fit'), 'contain');
      expect(
        _expectError(() => ImageCollage.normalizeFit('stretch')).message,
        contains('cover, contain'),
      );
    });

    test('rowsFor', () {
      expect(ImageCollage.rowsFor(0, 2), 0);
      expect(ImageCollage.rowsFor(1, 2), 1);
      expect(ImageCollage.rowsFor(2, 2), 1);
      expect(ImageCollage.rowsFor(3, 2), 2);
      expect(ImageCollage.rowsFor(7, 3), 3);
      expect(
        _expectError(() => ImageCollage.rowsFor(3, 0)).message,
        contains('1–12'),
      );
    });
  });

  group('compose', () {
    test('сетка, фон, cover и contain', () {
      final a = _topBottom(20, 10, 255, 0, 0);
      final b = _solid(10, 10, 255, 255, 255);
      final contain = ImageCollage.compose(
        <img.Image>[a, b],
        columns: 2,
        spacing: 2,
        background: const RgbColor(0, 255, 0),
        cellSize: 64,
        fit: 'contain',
      );
      // width = 2*64 + 3*2 = 134, height = 64 + 2*2 = 68.
      expect(contain.width, 134);
      expect(contain.height, 68);
      // Внешние поля и промежуток — фон.
      expect(_rgb(contain, 0, 0), <int>[0, 255, 0]);
      expect(_rgb(contain, 2 + 64, 2), <int>[0, 255, 0]);
      expect(_rgb(contain, 133, 67), <int>[0, 255, 0]);
      // Ячейка 1: a 20×10 (2:1) вписан 64×32 по центру ячейки 64×64:
      // верх/низ ячейки — фон, середина — верх красный, низ синий.
      expect(_rgb(contain, 34, 2 + 8), <int>[0, 255, 0]);
      expect(_rgb(contain, 34, 2 + 20), <int>[255, 0, 0]);
      expect(_rgb(contain, 34, 2 + 40), <int>[0, 0, 255]);
      expect(_rgb(contain, 34, 2 + 56), <int>[0, 255, 0]);
      // Ячейка 2: b квадратный заполняет ячейку целиком.
      expect(_rgb(contain, 68 + 32, 2 + 32), <int>[255, 255, 255]);
      expect(_rgb(contain, 68, 2), <int>[255, 255, 255]);

      final cover = ImageCollage.compose(
        <img.Image>[a, b],
        columns: 2,
        spacing: 0,
        background: const RgbColor(0, 255, 0),
        cellSize: 64,
        fit: 'cover',
      );
      expect(cover.width, 128);
      expect(cover.height, 64);
      // cover: a 20×10 → 128×64, центр 64×64: верх красный, низ синий.
      expect(_rgb(cover, 10, 5), <int>[255, 0, 0]);
      expect(_rgb(cover, 10, 60), <int>[0, 0, 255]);
    });

    test('одно изображение и три колонки дают корректные строки', () {
      final one = _solid(8, 8, 10, 20, 30);
      final single = ImageCollage.compose(
        <img.Image>[one],
        columns: 2,
        spacing: 0,
        cellSize: 64,
      );
      expect(single.width, 128);
      expect(single.height, 64);
      expect(_rgb(single, 32, 32), <int>[10, 20, 30]);
      expect(_rgb(single, 96, 32), <int>[255, 255, 255]);

      final images = <img.Image>[
        for (var i = 0; i < 4; i++) _solid(4, 4, i * 50, 0, 0),
      ];
      final grid = ImageCollage.compose(
        images,
        columns: 3,
        spacing: 0,
        cellSize: 64,
      );
      expect(grid.width, 192);
      expect(grid.height, 128);
      expect(_rgb(grid, 10, 10), <int>[0, 0, 0]);
      expect(_rgb(grid, 64 + 10, 10), <int>[50, 0, 0]);
      expect(_rgb(grid, 128 + 10, 10), <int>[100, 0, 0]);
      expect(_rgb(grid, 10, 64 + 10), <int>[150, 0, 0]);
      expect(_rgb(grid, 64 + 10, 64 + 10), <int>[255, 255, 255]);
    });

    test('ошибки параметров', () {
      final image = _solid(4, 4, 0, 0, 0);
      expect(
        _expectError(() => ImageCollage.compose(<img.Image>[])).message,
        contains('Нет изображений'),
      );
      expect(
        _expectError(() => ImageCollage.compose(<img.Image>[image], columns: 0))
            .message,
        contains('1–12'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], columns: 13),
        ).message,
        contains('1–12'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], spacing: -1),
        ).message,
        contains('0–256'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], spacing: 257),
        ).message,
        contains('0–256'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], cellSize: 32),
        ).message,
        contains('64–4096'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], cellSize: 5000),
        ).message,
        contains('64–4096'),
      );
      expect(
        _expectError(
          () => ImageCollage.compose(<img.Image>[image], fit: 'stretch'),
        ).message,
        contains('cover, contain'),
      );
    });
  });
}
