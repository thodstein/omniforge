import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Ошибка конвертации изображения в PDF (сообщение на русском).
class ImagePdfException implements Exception {
  const ImagePdfException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Простая офлайн-конвертация растрового изображения в одностраничный PDF
/// (A4, изображение вписывается с сохранением пропорций). Используется
/// конвертером `image-pdf` и универсальным объединением PDF.
abstract final class ImagePdfWriter {
  static Future<Uint8List> imageBytesToPdf(
    List<int> bytes, {
    String? title,
  }) async {
    if (bytes.isEmpty) {
      throw const ImagePdfException('Файл изображения пуст.');
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final decoded = img.decodeImage(data);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      throw const ImagePdfException(
        'Не удалось декодировать изображение (поддерживаются JPEG, PNG, WebP, '
        'BMP, TIFF, GIF).',
      );
    }
    final isJpeg =
        bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF;
    final isPng =
        bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47;
    final Uint8List embedded;
    if (isJpeg) {
      embedded = Uint8List.fromList(bytes);
    } else if (isPng) {
      embedded = Uint8List.fromList(bytes);
    } else {
      embedded = Uint8List.fromList(img.encodePng(decoded));
    }
    final doc = pw.Document(compress: true);
    final image = pw.MemoryImage(embedded);
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(18),
        build: (context) =>
            pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
      ),
    );
    return doc.save();
  }
}
