import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Подготовка изображения факсимиле/печати: удаление белого фона
/// (превращение близких к белому пикселей в прозрачные), обрезка пустых полей
/// и сохранение PNG с альфа-каналом для наложения на PDF.
abstract final class StampImageProcessor {
  /// Удаляет белый/почти белый фон и обрезает поля.
  ///
  /// [threshold] — минимальное значение каждого из каналов R/G/B (0..255),
  /// при котором пиксель считается фоном. [padding] — отступ вокруг найденного
  /// содержимого (в пикселях).
  static Uint8List removeWhiteBackground(
    Uint8List source, {
    int threshold = 235,
    int padding = 2,
  }) {
    if (threshold < 128 || threshold > 255) {
      throw ArgumentError.value(threshold, 'threshold', 'Ожидается 128…255');
    }
    if (padding < 0) {
      throw ArgumentError.value(padding, 'padding', 'Отрицательный отступ');
    }
    final decoded = img.decodeImage(source);
    if (decoded == null) {
      throw const FormatException(
        'Не удалось декодировать изображение штампа.',
      );
    }
    final image = decoded.convert(numChannels: 4);
    final width = image.width;
    final height = image.height;
    var minX = width;
    var minY = height;
    var maxX = -1;
    var maxY = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final pixel = image.getPixel(x, y);
        final alpha = pixel.a;
        final isWhite =
            pixel.r >= threshold &&
            pixel.g >= threshold &&
            pixel.b >= threshold;
        if (alpha < 8 || isWhite) {
          image.setPixelRgba(x, y, pixel.r, pixel.g, pixel.b, 0);
          continue;
        }
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
    if (maxX < minX || maxY < minY) {
      throw const FormatException(
        'Изображение штампа пустое: после удаления белого фона нет содержимого.',
      );
    }
    final left = (minX - padding).clamp(0, width - 1);
    final top = (minY - padding).clamp(0, height - 1);
    final right = (maxX + padding).clamp(0, width - 1);
    final bottom = (maxY + padding).clamp(0, height - 1);
    final cropped = img.copyCrop(
      image,
      x: left,
      y: top,
      width: right - left + 1,
      height: bottom - top + 1,
    );
    return Uint8List.fromList(img.encodePng(cropped));
  }
}
