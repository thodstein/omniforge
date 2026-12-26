import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/pdf/stamp_image_processor.dart';

Uint8List _png(img.Image image) => Uint8List.fromList(img.encodePng(image));

void main() {
  group('StampImageProcessor', () {
    test('удаляет белый фон, сохраняет цветные чернила и обрезает поля', () {
      final image = img.Image(width: 120, height: 80, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
      // Синий прямоугольник 30×20 в (40, 30).
      img.fillRect(
        image,
        x1: 40,
        y1: 30,
        x2: 69,
        y2: 49,
        color: img.ColorRgba8(15, 40, 160, 255),
      );
      final result = StampImageProcessor.removeWhiteBackground(
        _png(image),
        padding: 3,
      );
      final decoded = img.decodePng(result)!;
      expect(decoded.numChannels, 4);
      // 30+6 × 20+6.
      expect(decoded.width, 36);
      expect(decoded.height, 26);
      // Угол обрезки прозрачный (padding — белый фон).
      expect(decoded.getPixel(0, 0).a, 0);
      // Центр непрозрачный синий.
      final center = decoded.getPixel(18, 13);
      expect(center.a, greaterThan(200));
      expect(center.b, greaterThan(130));
      expect(center.r, lessThan(80));
    });

    test('сохраняет альфа-канал и игнорирует уже прозрачные пиксели', () {
      final image = img.Image(width: 60, height: 40, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(0, 0, 0, 0));
      img.fillRect(
        image,
        x1: 10,
        y1: 8,
        x2: 25,
        y2: 19,
        color: img.ColorRgba8(20, 120, 30, 200),
      );
      // Полупрозрачный почти белый — становится прозрачным.
      img.fillRect(
        image,
        x1: 40,
        y1: 8,
        x2: 45,
        y2: 19,
        color: img.ColorRgba8(250, 250, 250, 255),
      );
      final decoded = img.decodePng(
        StampImageProcessor.removeWhiteBackground(_png(image), padding: 0),
      )!;
      expect(decoded.width, 16);
      expect(decoded.height, 12);
      expect(decoded.getPixel(4, 4).a, 200);
    });

    test('ошибки: пустое изображение и некорректные параметры', () {
      final white = img.Image(width: 20, height: 20, numChannels: 3);
      img.fill(white, color: img.ColorRgb8(250, 250, 250));
      expect(
        () => StampImageProcessor.removeWhiteBackground(_png(white)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => StampImageProcessor.removeWhiteBackground(Uint8List(4)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => StampImageProcessor.removeWhiteBackground(
          Uint8List(0),
          threshold: 100,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => StampImageProcessor.removeWhiteBackground(
          Uint8List(0),
          padding: -1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
