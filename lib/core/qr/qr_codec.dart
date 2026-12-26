import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:zxing2/qrcode.dart';

import '../logging/app_logger.dart';
import '../pdf/pdf_overlay_builder.dart';

/// QR-коды OmniForge: генерация PNG, распознавание со сканов (ZXing2) и
/// сборка PDF-листов-разделителей для автонарезки пачек сканов.
///
/// Обход бага zxing2 0.2.4: декодер передаёт в `Utf8Codec.decode` знаковые
/// `Int8List`, поэтому байты >= 0x80 превращаются в U+FFFD. [extractText]
/// восстанавливает исходный UTF-8 из `ResultMetadataType.byteSegments`
/// (беззнаковые байты) с запасным декодированием Latin-1.
abstract final class QrCodec {
  static const String _logTag = 'QrCodec';

  /// Декодирует QR из PNG/JPEG/других форматов `image` в отдельном изоляте.
  ///
  /// Возвращает `null`, если QR-код не найден или изображение не распознано.
  static Future<String?> decodeImageBytes(
    Uint8List imageBytes, {
    bool tryHarder = true,
  }) async {
    if (imageBytes.isEmpty) {
      AppLogger.debug(_logTag, 'Пропуск QR: пустой буфер изображения');
      return null;
    }
    return Isolate.run(() => _decodeEncodedImage(imageBytes, tryHarder));
  }

  /// Читает файл изображения и декодирует QR (см. [decodeImageBytes]).
  ///
  /// Ошибки ввода-вывода (нет файла, нет доступа) не скрываются.
  static Future<String?> decodeImageFile(
    File file, {
    bool tryHarder = true,
  }) async {
    final bytes = await file.readAsBytes();
    return decodeImageBytes(bytes, tryHarder: tryHarder);
  }

  /// Синхронно декодирует QR из уже декодированного изображения.
  ///
  /// [pureBarcode] — изображение содержит только QR без искажений (быстрый
  /// путь zxing2), [globalHistogram] — глобальная бинаризация вместо
  /// адаптивной гибридной. Возвращает `null`, если QR не найден.
  static String? decodeImage(
    img.Image image, {
    bool tryHarder = true,
    bool pureBarcode = false,
    bool globalHistogram = false,
  }) {
    final width = image.width;
    final height = image.height;
    if (width <= 0 || height <= 0) {
      AppLogger.debug(
        _logTag,
        'Пропуск QR: пустое изображение ${width}x$height',
      );
      return null;
    }
    final rgba = image
        .convert(format: img.Format.uint8, numChannels: 4)
        .toUint8List();
    final pixels = Int32List(width * height);
    for (var i = 0; i < pixels.length; i++) {
      final offset = i * 4;
      final alpha = rgba[offset + 3];
      if (alpha == 255) {
        pixels[i] =
            0xFF000000 |
            (rgba[offset] << 16) |
            (rgba[offset + 1] << 8) |
            rgba[offset + 2];
      } else {
        // Полупрозрачные и прозрачные пиксели накладываем на белый фон.
        final inverse = 255 - alpha;
        final r = (rgba[offset] * alpha + 255 * inverse) ~/ 255;
        final g = (rgba[offset + 1] * alpha + 255 * inverse) ~/ 255;
        final b = (rgba[offset + 2] * alpha + 255 * inverse) ~/ 255;
        pixels[i] = 0xFF000000 | (r << 16) | (g << 8) | b;
      }
    }
    final source = RGBLuminanceSource(width, height, pixels);
    final binarizer = globalHistogram
        ? GlobalHistogramBinarizer(source)
        : HybridBinarizer(source);
    final bitmap = BinaryBitmap(binarizer);
    final hints = DecodeHints();
    if (tryHarder) {
      hints.put(DecodeHintType.tryHarder);
    }
    if (pureBarcode) {
      hints.put(DecodeHintType.pureBarcode);
    }
    try {
      final result = QRCodeReader().decode(bitmap, hints: hints);
      return extractText(result);
    } on NotFoundException catch (e) {
      AppLogger.debug(_logTag, 'QR не найден: ${e.cause ?? 'нет кода'}');
      return null;
    } on ChecksumException catch (e) {
      AppLogger.warn(_logTag, 'QR повреждён: ошибка контрольной суммы ($e)');
      return null;
    } on FormatReaderException catch (e) {
      AppLogger.debug(_logTag, 'QR не распознан: ${e.cause ?? 'формат'}');
      return null;
    } on FormatException catch (e) {
      AppLogger.warn(_logTag, 'QR не декодирован: ${e.message}');
      return null;
    } on ArgumentError catch (e) {
      AppLogger.debug(_logTag, 'QR не декодирован (геометрия): $e');
      return null;
    }
  }

  /// Генерирует PNG с QR-кодом (ECI UTF-8, коррекция M, nearest-neighbor).
  ///
  /// [scale] — размер модуля в пикселях, [quietZone] — белое поле в модулях.
  static Uint8List encodePng(
    String payload, {
    int scale = 8,
    int quietZone = 4,
  }) {
    if (payload.isEmpty) {
      throw ArgumentError.value(
        payload,
        'payload',
        'Payload QR-кода не может быть пустым',
      );
    }
    if (scale < 1) {
      throw ArgumentError.value(scale, 'scale', 'Масштаб должен быть >= 1');
    }
    if (quietZone < 0) {
      throw ArgumentError.value(
        quietZone,
        'quietZone',
        'Тихая зона не может быть отрицательной',
      );
    }
    final qr = Encoder.encode(
      payload,
      ErrorCorrectionLevel.m,
      hints: EncodeHints()
        ..put(EncodeHintType.characterSet, CharacterSetECI.UTF8),
    );
    final matrix = qr.matrix;
    if (matrix == null) {
      throw StateError('Кодировщик QR не сформировал матрицу');
    }
    final modulesWidth = matrix.width;
    final modulesHeight = matrix.height;
    final image = img.Image(
      width: (modulesWidth + quietZone * 2) * scale,
      height: (modulesHeight + quietZone * 2) * scale,
      numChannels: 3,
    );
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    final black = img.ColorRgb8(0, 0, 0);
    for (var y = 0; y < modulesHeight; y++) {
      for (var x = 0; x < modulesWidth; x++) {
        if (matrix.get(x, y) == 0) continue;
        final left = (x + quietZone) * scale;
        final top = (y + quietZone) * scale;
        img.fillRect(
          image,
          x1: left,
          y1: top,
          x2: left + scale - 1,
          y2: top + scale - 1,
          color: black,
        );
      }
    }
    return img.encodePng(image);
  }

  /// Преобразует результат zxing2 в строку, восстанавливая UTF-8 из
  /// `byteSegments`, если `result.text` содержит U+FFFD (баг zxing2 0.2.4).
  ///
  /// Восстановление рассчитано на QR с одним byte-сегментом (так кодирует
  /// [encodePng]). Если метаданных нет или байты не декодируются, возвращается
  /// исходный `result.text` без исключения.
  static String extractText(Result result) {
    final text = result.text;
    if (!text.contains('\uFFFD')) {
      return text;
    }
    final segments = result.resultMetadata[ResultMetadataType.byteSegments];
    if (segments is! List) {
      return text;
    }
    final bytes = <int>[];
    for (final segment in segments) {
      if (segment is! List<int>) {
        return text;
      }
      for (final byte in segment) {
        bytes.add(byte & 0xFF);
      }
    }
    if (bytes.isEmpty) {
      return text;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      try {
        return latin1.decode(bytes);
      } on FormatException {
        return text;
      }
    }
  }

  /// Строит PDF из листов-разделителей A4: на каждый payload — отдельная
  /// страница с заголовком [title], QR-кодом, подписью payload и номером.
  static Future<Uint8List> buildSeparatorPdf(
    List<String> payloads, {
    String title = 'QR-разделитель',
  }) async {
    if (payloads.isEmpty) {
      throw ArgumentError.value(
        payloads.length,
        'payloads',
        'Нужен хотя бы один QR-payload',
      );
    }
    for (var i = 0; i < payloads.length; i++) {
      if (payloads[i].isEmpty) {
        throw ArgumentError.value(
          payloads[i],
          'payloads[$i]',
          'Payload QR-кода не может быть пустым',
        );
      }
    }
    final regular = await PdfFonts.regular();
    final bold = await PdfFonts.bold();
    final document = pw.Document();
    for (var i = 0; i < payloads.length; i++) {
      final payload = payloads[i];
      document.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.symmetric(horizontal: 36, vertical: 48),
          build: (context) => pw.Column(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            children: <pw.Widget>[
              pw.Text(
                title,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: bold, fontSize: 20),
              ),
              pw.SizedBox(height: 24),
              pw.BarcodeWidget(
                barcode: pw.Barcode.qrCode(),
                data: payload,
                width: 240,
                height: 240,
                drawText: false,
              ),
              pw.SizedBox(height: 20),
              pw.Text(
                payload,
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(font: regular, fontSize: 12),
              ),
              pw.SizedBox(height: 12),
              pw.Text(
                'Лист ${i + 1} из ${payloads.length}',
                style: pw.TextStyle(
                  font: regular,
                  fontSize: 10,
                  color: PdfColors.grey700,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return document.save();
  }

  static String? _decodeEncodedImage(Uint8List imageBytes, bool tryHarder) {
    img.Image? image;
    try {
      image = img.decodeImage(imageBytes);
    } on img.ImageException catch (e) {
      AppLogger.warn(_logTag, 'Изображение не декодировано: ${e.message}');
      return null;
    } on FormatException catch (e) {
      AppLogger.warn(_logTag, 'Изображение повреждено: ${e.message}');
      return null;
    } on ArgumentError catch (e) {
      AppLogger.warn(_logTag, 'Некорректные данные изображения: $e');
      return null;
    }
    if (image == null) {
      AppLogger.warn(_logTag, 'Формат изображения не распознан');
      return null;
    }
    return decodeImage(image, tryHarder: tryHarder);
  }
}
