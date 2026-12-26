import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Загрузчик шрифтов Roboto (кириллица) для PDF: по умолчанию из ассетов,
/// в тестах может быть заменён чтением файлов с диска.
class PdfFonts {
  static Future<ByteData> Function(String asset) loader = rootBundle.load;

  static Future<pw.Font>? _regularFuture;
  static Future<pw.Font>? _boldFuture;

  static Future<pw.Font> regular() {
    return _regularFuture ??= loader('assets/fonts/Roboto-Regular.ttf')
        .then(pw.Font.ttf);
  }

  static Future<pw.Font> bold() {
    return _boldFuture ??= loader('assets/fonts/Roboto-Bold.ttf')
        .then(pw.Font.ttf);
  }

  /// Сбрасывает кэш (используется тестами при подмене загрузчика).
  static void resetCache() {
    _regularFuture = null;
    _boldFuture = null;
  }
}

/// Геометрия страницы в точках PDF (1 pt = 1/72 дюйма).
class PdfSize {
  const PdfSize(this.width, this.height);

  static const PdfSize a4Portrait = PdfSize(595.28, 841.89);
  static const PdfSize a4Landscape = PdfSize(841.89, 595.28);
  static const PdfSize letterPortrait = PdfSize(612, 792);

  final double width;
  final double height;

  PdfSize get landscape => width >= height ? this : PdfSize(height, width);
  PdfSize get portrait => height >= width ? this : PdfSize(height, width);

  @override
  bool operator ==(Object other) =>
      other is PdfSize && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);
}

/// Размещение штампа ЭП на странице (координаты в точках PDF).
///
/// [x] — от левого края страницы; [y] — расстояние от нижнего края страницы
/// до нижней границы штампа (используется в `PdfOverlayBuilder`).
class PdfStampPlacement {
  const PdfStampPlacement({
    required this.x,
    required this.y,
    this.width = 280,
    this.height = 112,
  });

  final double x;
  final double y;
  final double width;
  final double height;
}

/// Горизонтальное выравнивание колонтитулов/номеров страниц.
enum PdfHAlign { left, center, right }

/// Построитель вспомогательных PDF-слоёв (чистый Dart, `pdf` 3.14, Roboto TTF):
/// пустые листы (в т.ч. миллиметровка/линейка), водяные знаки, нумерация,
/// Бейтс, штамп ЭП, оверлеи для AcroForm. Используются движками PDF-студии.
abstract final class PdfOverlayBuilder {
  static const double mm = 72 / 25.4;

  static PdfPageFormat _format(double width, double height) =>
      PdfPageFormat(width, height);

  /// Документ из [count] пустых страниц с выбранной подложкой:
  /// `white`, `grid` (миллиметровка), `ruled` (линейка).
  static Future<Uint8List> blankPdf({
    PdfSize pageSize = PdfSize.a4Portrait,
    int count = 1,
    String background = 'white',
  }) async {
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'Нужна хотя бы одна страница');
    }
    final mode = background.trim().toLowerCase();
    if (mode != 'white' && mode != 'grid' && mode != 'ruled') {
      throw ArgumentError.value(
        background,
        'background',
        'Неизвестная подложка',
      );
    }
    final doc = pw.Document(compress: true);
    final format = _format(pageSize.width, pageSize.height);
    final theme = pw.PageTheme(
      pageFormat: format,
      margin: pw.EdgeInsets.zero,
      buildBackground: (context) => pw.FullPage(
        ignoreMargins: true,
        child: pw.CustomPaint(
          size: PdfPoint(pageSize.width, pageSize.height),
          painter: (canvas, size) =>
              _paintBackground(canvas, pageSize.width, pageSize.height, mode),
        ),
      ),
    );
    for (var i = 0; i < count; i++) {
      doc.addPage(pw.Page(pageTheme: theme, build: (_) => pw.SizedBox()));
    }
    return doc.save();
  }

  static void _paintBackground(
    PdfGraphics canvas,
    double width,
    double height,
    String mode,
  ) {
    if (mode == 'white') return;
    if (mode == 'grid') {
      final step = 5 * mm;
      canvas.setLineWidth(0.25);
      var index = 0;
      for (var x = step; x < width; x += step) {
        index++;
        canvas
          ..setStrokeColor(
            index % 2 == 0
                ? PdfColor.fromInt(0xFF9BB8D3)
                : PdfColor.fromInt(0xFFD3E2EE),
          )
          ..drawLine(x, 0, x, height);
      }
      index = 0;
      for (var y = step; y < height; y += step) {
        index++;
        canvas
          ..setStrokeColor(
            index % 2 == 0
                ? PdfColor.fromInt(0xFF9BB8D3)
                : PdfColor.fromInt(0xFFD3E2EE),
          )
          ..drawLine(0, y, width, y);
      }
    } else {
      final step = 8 * mm;
      canvas.setLineWidth(0.4);
      canvas.setStrokeColor(PdfColor.fromInt(0xFFC9D6E3));
      for (var y = height - 15 * mm; y > 10 * mm; y -= step) {
        canvas.drawLine(12 * mm, y, width - 8 * mm, y);
      }
      canvas
        ..setStrokeColor(PdfColor.fromInt(0xFFE57373))
        ..setLineWidth(0.5)
        ..drawLine(24 * mm, 10 * mm, 24 * mm, height - 10 * mm);
    }
  }

  /// Водяной знак: [pages] задаёт размеры страниц (по одной на страницу).
  static Future<Uint8List> watermarkPdf({
    required List<PdfSize> pages,
    required String text,
    double fontSize = 42,
    double opacity = 0.18,
    double angleDegrees = -35,
    bool tile = false,
    int colorArgb = 0xFF1565C0,
  }) async {
    final font = await PdfFonts.bold();
    final doc = pw.Document(compress: true);
    final color = PdfColor.fromInt(colorArgb);
    final angle = angleDegrees * math.pi / 180;
    for (final size in pages) {
      final content = tile
          ? pw.Stack(
              children: <pw.Widget>[
                for (var row = 0; row < 5; row++)
                  for (var col = 0; col < 4; col++)
                    pw.Positioned(
                      left: col * size.width / 4 - 20,
                      top: row * size.height / 5,
                      child: pw.Transform.rotate(
                        angle: angle,
                        child: pw.Opacity(
                          opacity: opacity,
                          child: pw.Text(
                            text,
                            style: pw.TextStyle(
                              font: font,
                              fontSize: fontSize * 0.6,
                              color: color,
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            )
          : pw.Center(
              child: pw.Transform.rotate(
                angle: angle,
                child: pw.Opacity(
                  opacity: opacity,
                  child: pw.Text(
                    text,
                    style: pw.TextStyle(
                      font: font,
                      fontSize: fontSize,
                      color: color,
                    ),
                  ),
                ),
              ),
            );
      doc.addPage(
        pw.Page(
          pageTheme: pw.PageTheme(
            pageFormat: _format(size.width, size.height),
            margin: pw.EdgeInsets.zero,
          ),
          build: (_) => content,
        ),
      );
    }
    return doc.save();
  }

  /// Номера страниц: шаблон с `{page}` и `{total}`.
  static Future<Uint8List> pageNumbersPdf({
    required List<PdfSize> pages,
    String template = 'Страница {page} из {total}',
    int startNumber = 1,
    PdfHAlign align = PdfHAlign.center,
    double fontSize = 10,
    double margin = 24,
    int colorArgb = 0xFF424242,
  }) async {
    final font = await PdfFonts.regular();
    final doc = pw.Document(compress: true);
    final total = pages.length;
    for (var i = 0; i < pages.length; i++) {
      final size = pages[i];
      final pageNumber = startNumber + i;
      final label = template
          .replaceAll('{page}', '$pageNumber')
          .replaceAll('{total}', '${startNumber + total - 1}');
      final alignment = switch (align) {
        PdfHAlign.left => pw.Alignment.bottomLeft,
        PdfHAlign.center => pw.Alignment.bottomCenter,
        PdfHAlign.right => pw.Alignment.bottomRight,
      };
      doc.addPage(
        pw.Page(
          pageTheme: pw.PageTheme(
            pageFormat: _format(size.width, size.height),
            margin: pw.EdgeInsets.zero,
          ),
          build: (_) => pw.Align(
            alignment: alignment,
            child: pw.Padding(
              padding: pw.EdgeInsets.only(
                left: align == PdfHAlign.left ? margin : 0,
                right: align == PdfHAlign.right ? margin : 0,
                bottom: margin,
              ),
              child: pw.Text(
                label,
                style: pw.TextStyle(
                  font: font,
                  fontSize: fontSize,
                  color: PdfColor.fromInt(colorArgb),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return doc.save();
  }

  /// Сквозная нумерация Бейтса: `{prefix}{номер с ведущими нулями}{suffix}`.
  static Future<Uint8List> batesPdf({
    required List<PdfSize> pages,
    String prefix = '',
    String suffix = '',
    int startNumber = 1,
    int digits = 6,
    PdfHAlign align = PdfHAlign.right,
    double fontSize = 9,
    double margin = 20,
    int colorArgb = 0xFF212121,
  }) async {
    final font = await PdfFonts.bold();
    final doc = pw.Document(compress: true);
    for (var i = 0; i < pages.length; i++) {
      final size = pages[i];
      final number = (startNumber + i).toString().padLeft(digits, '0');
      final label = '$prefix$number$suffix';
      final alignment = switch (align) {
        PdfHAlign.left => pw.Alignment.bottomLeft,
        PdfHAlign.center => pw.Alignment.bottomCenter,
        PdfHAlign.right => pw.Alignment.bottomRight,
      };
      doc.addPage(
        pw.Page(
          pageTheme: pw.PageTheme(
            pageFormat: _format(size.width, size.height),
            margin: pw.EdgeInsets.zero,
          ),
          build: (_) => pw.Align(
            alignment: alignment,
            child: pw.Padding(
              padding: pw.EdgeInsets.only(
                left: align == PdfHAlign.left ? margin : 0,
                right: align == PdfHAlign.right ? margin : 0,
                bottom: margin,
              ),
              child: pw.Text(
                label,
                style: pw.TextStyle(
                  font: font,
                  fontSize: fontSize,
                  color: PdfColor.fromInt(colorArgb),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return doc.save();
  }

  /// Штамп ЭП: синяя рамка «Документ подписан электронной подписью» с реквизитами.
  static Future<Uint8List> signatureStampPdf({
    required PdfSize pageSize,
    required PdfStampPlacement placement,
    String title = 'Документ подписан электронной подписью',
    required List<String> lines,
  }) async {
    final regular = await PdfFonts.regular();
    final bold = await PdfFonts.bold();
    final doc = pw.Document(compress: true);
    final blue = PdfColor.fromInt(0xFF0D47A1);
    final top = pageSize.height - placement.y - placement.height;
    doc.addPage(
      pw.Page(
        pageTheme: pw.PageTheme(
          pageFormat: _format(pageSize.width, pageSize.height),
          margin: pw.EdgeInsets.zero,
        ),
        build: (_) => pw.Stack(
          children: <pw.Widget>[
            pw.Positioned(
              left: placement.x,
              top: top,
              child: pw.Container(
                width: placement.width,
                height: placement.height,
                padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 8),
                decoration: pw.BoxDecoration(
                  color: PdfColors.white,
                  border: pw.Border.all(color: blue, width: 1.4),
                  borderRadius: pw.BorderRadius.circular(4),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  mainAxisSize: pw.MainAxisSize.min,
                  children: <pw.Widget>[
                    pw.Text(
                      title,
                      style: pw.TextStyle(
                        font: bold,
                        fontSize: 10,
                        color: blue,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Container(height: 0.8, color: blue),
                    pw.SizedBox(height: 3),
                    for (final line in lines)
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(bottom: 1.5),
                        child: pw.Text(
                          line,
                          style: pw.TextStyle(
                            font: regular,
                            fontSize: 7.8,
                            color: PdfColors.black,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  /// Изображение факсимиле/печати (подготовленный PNG с прозрачным фоном)
  /// в заданной области страницы (координаты от левого верхнего угла, pt).
  static Future<Uint8List> stampImagePdf({
    required PdfSize pageSize,
    required PdfStampPlacement placement,
    required Uint8List pngBytes,
  }) async {
    final doc = pw.Document(compress: true);
    final image = pw.MemoryImage(pngBytes);
    final top = pageSize.height - placement.y - placement.height;
    doc.addPage(
      pw.Page(
        pageTheme: pw.PageTheme(
          pageFormat: _format(pageSize.width, pageSize.height),
          margin: pw.EdgeInsets.zero,
        ),
        build: (_) => pw.Stack(
          children: <pw.Widget>[
            pw.Positioned(
              left: placement.x,
              top: top,
              child: pw.SizedBox(
                width: placement.width,
                height: placement.height,
                child: pw.Image(image, fit: pw.BoxFit.contain),
              ),
            ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  /// Страница-оверлей с текстовыми полями в точках (начало координат — левый
  /// верхний угол страницы). Используется для заполнения AcroForm/штампов.
  static Future<Uint8List> textOverlayPdf({
    required PdfSize pageSize,
    required List<PdfOverlayText> texts,
  }) async {
    final regular = await PdfFonts.regular();
    final doc = pw.Document(compress: true);
    doc.addPage(
      pw.Page(
        pageTheme: pw.PageTheme(
          pageFormat: _format(pageSize.width, pageSize.height),
          margin: pw.EdgeInsets.zero,
        ),
        build: (_) => pw.Stack(
          children: <pw.Widget>[
            for (final item in texts)
              pw.Positioned(
                left: item.x,
                top: item.y,
                child: pw.SizedBox(
                  width: item.width,
                  height: item.height,
                  child: pw.Align(
                    alignment: _align(item.align),
                    child: pw.Text(
                      item.text,
                      style: pw.TextStyle(
                        font: regular,
                        fontSize: item.fontSize,
                        color: PdfColor.fromInt(item.colorArgb),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  /// PDF из растровых страниц (например, необратимо отредактированных):
  /// каждая страница — полноразмерное PNG-изображение на листе [PdfRasterPage.size].
  static Future<Uint8List> imagePagesPdf({
    required List<PdfRasterPage> pages,
  }) async {
    if (pages.isEmpty) {
      throw ArgumentError.value(pages, 'pages', 'Нужна хотя бы одна страница');
    }
    final doc = pw.Document(compress: true);
    for (final page in pages) {
      final image = pw.MemoryImage(page.pngBytes);
      doc.addPage(
        pw.Page(
          pageTheme: pw.PageTheme(
            pageFormat: _format(page.size.width, page.size.height),
            margin: pw.EdgeInsets.zero,
          ),
          build: (_) => pw.SizedBox(
            width: page.size.width,
            height: page.size.height,
            child: pw.Image(image, fit: pw.BoxFit.fill),
          ),
        ),
      );
    }
    return doc.save();
  }

  static pw.Alignment _align(String value) {
    switch (value) {
      case 'left':
        return pw.Alignment.centerLeft;
      case 'right':
        return pw.Alignment.centerRight;
      default:
        return pw.Alignment.center;
    }
  }
}

/// Растровая страница для сборки PDF (PNG + размер листа в точках).
class PdfRasterPage {
  const PdfRasterPage({required this.pngBytes, required this.size});

  final Uint8List pngBytes;
  final PdfSize size;
}

/// Текстовый элемент оверлея (координаты от левого верхнего угла, pt).
class PdfOverlayText {
  const PdfOverlayText({
    required this.text,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.fontSize = 10,
    this.align = 'left',
    this.colorArgb = 0xFF000000,
  });

  final String text;
  final double x;
  final double y;
  final double width;
  final double height;
  final double fontSize;
  final String align;
  final int colorArgb;
}
