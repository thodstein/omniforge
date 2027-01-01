import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';

import '../pdf/pdf_overlay_builder.dart' show PdfFonts;
import 'ocr_models.dart';

/// Страница для сборки PDF с невидимым текстовым слоем OCR.
///
/// [jpegBytes] должен быть валидным JPEG-изображением страницы (passthrough
/// в PDF как `/DCTDecode`). Если исходник — PNG, вызывающий код обязан
/// заранее перекодировать его в JPEG. Координаты блоков [blocks] заданы в
/// пикселях изображения [pixelWidth] × [pixelHeight], начало — левый верхний
/// угол; страница PDF имеет размер [pageWidthPt] × [pageHeightPt] пунктов.
class SearchablePdfPage {
  const SearchablePdfPage({
    required this.jpegBytes,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.blocks,
  });

  final Uint8List jpegBytes;
  final int pixelWidth;
  final int pixelHeight;
  final double pageWidthPt;
  final double pageHeightPt;
  final List<OcrTextBlock> blocks;
}

/// Страница PDF-оверлея с невидимым текстовым слоем (без обязательного
/// растрового фона).
///
/// Если [jpegBytes] не задано, создаётся пустая страница размера
/// [pageWidthPt] × [pageHeightPt] (нужна для наложения невидимого текста на
/// исходные страницы PDF без растеризации либо для пустых страниц-заглушек).
/// Если [jpegBytes] задано, JPEG рисуется на всю страницу как `/DCTDecode`
/// (полнорастровый режим). Координаты блоков [blocks] заданы в пикселях
/// [pixelWidth] × [pixelHeight] и масштабируются в пункты страницы.
class SearchablePdfOverlayPage {
  const SearchablePdfOverlayPage({
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.blocks,
    this.jpegBytes,
  });

  final Uint8List? jpegBytes;
  final int pixelWidth;
  final int pixelHeight;
  final double pageWidthPt;
  final double pageHeightPt;
  final List<OcrTextBlock> blocks;
}

/// Результат сборки PDF с невидимым текстовым слоем.
class SearchablePdfResult {
  const SearchablePdfResult({
    required this.bytes,
    required this.pageCount,
    required this.lineCount,
    required this.skippedBlocks,
  });

  final Uint8List bytes;
  final int pageCount;

  /// Количество реально добавленных текстовых строк (сегментов блоков).
  final int lineCount;

  /// Количество блоков, пропущенных целиком (пустые, слишком маленькие,
  /// вне страницы или без символов, поддерживаемых шрифтом).
  final int skippedBlocks;
}

/// Сборка PDF, где каждая страница — JPEG-изображение и невидимый слой
/// текста OCR (`PdfTextRenderingMode.invisible`, режим 3 Tr) со шрифтом
/// Roboto (кириллица и латиница). Текст извлекается поиском/копированием.
///
/// [buildOverlay] собирает PDF-оверлей без обязательного растрового фона:
/// страницы могут быть пустыми или содержать только невидимый текст, что
/// позволяет накладывать текстовый слой на исходный PDF (`PdfEngine.overlay`)
/// без растеризации цифровых страниц.
abstract final class SearchablePdfBuilder {
  static const String _fontAsset = 'assets/fonts/Roboto-Regular.ttf';

  /// Минимальный размер блока/строки в пунктах.
  static const double _minBlockSizePt = 0.5;

  /// Минимальный кегль невидимого текста.
  static const double _minFontSize = 2.0;

  /// Доля высоты строки от её нижней границы до базовой линии.
  static const double _baselineFactor = 0.15;

  /// Доля высоты блока, занимаемая кеглем (остальное — выносные элементы).
  static const double _fontHeightFactor = 0.85;

  static Future<SearchablePdfResult> build({
    required List<SearchablePdfPage> pages,
  }) async {
    if (pages.isEmpty) {
      throw ArgumentError.value(pages, 'pages', 'Нужна хотя бы одна страница');
    }
    final overlayPages = <SearchablePdfOverlayPage>[];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      _validateGeometry(
        page.pixelWidth,
        page.pixelHeight,
        page.pageWidthPt,
        page.pageHeightPt,
        i,
      );
      _validateJpeg(page.jpegBytes, i);
      overlayPages.add(
        SearchablePdfOverlayPage(
          jpegBytes: page.jpegBytes,
          pixelWidth: page.pixelWidth,
          pixelHeight: page.pixelHeight,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          blocks: page.blocks,
        ),
      );
    }
    return _build(overlayPages);
  }

  /// Собирает PDF-оверлей: для каждой страницы рисует JPEG (если задан) и
  /// невидимый текстовый слой. Страницы без [SearchablePdfOverlayPage.jpegBytes]
  /// остаются пустыми (для сохранения исходных цифровых страниц PDF).
  static Future<SearchablePdfResult> buildOverlay({
    required List<SearchablePdfOverlayPage> pages,
  }) async {
    if (pages.isEmpty) {
      throw ArgumentError.value(pages, 'pages', 'Нужна хотя бы одна страница');
    }
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      _validateGeometry(
        page.pixelWidth,
        page.pixelHeight,
        page.pageWidthPt,
        page.pageHeightPt,
        i,
      );
      final jpeg = page.jpegBytes;
      if (jpeg != null) _validateJpeg(jpeg, i);
    }
    return _build(pages);
  }

  static Future<SearchablePdfResult> _build(
    List<SearchablePdfOverlayPage> pages,
  ) async {
    final fontData = await PdfFonts.loader(_fontAsset);
    if (fontData.lengthInBytes <= 0) {
      throw StateError(
        'Не удалось загрузить шрифт Roboto для текстового слоя.',
      );
    }
    final document = PdfDocument(compress: true);
    final font = PdfTtfFont(document, fontData);
    var lineCount = 0;
    var skippedBlocks = 0;

    for (final page in pages) {
      final pdfPage = PdfPage(
        document,
        pageFormat: PdfPageFormat(page.pageWidthPt, page.pageHeightPt),
      );
      final graphics = pdfPage.getGraphics();
      final jpeg = page.jpegBytes;
      if (jpeg != null) {
        final image = PdfImage.file(document, bytes: jpeg);
        graphics.drawImage(image, 0, 0, page.pageWidthPt, page.pageHeightPt);
      }
      final scaleX = page.pageWidthPt / page.pixelWidth;
      final scaleY = page.pageHeightPt / page.pixelHeight;
      for (final block in page.blocks) {
        final drawn = _drawBlock(
          graphics: graphics,
          font: font,
          block: block,
          page: page,
          scaleX: scaleX,
          scaleY: scaleY,
        );
        if (drawn == 0) {
          skippedBlocks++;
        } else {
          lineCount += drawn;
        }
      }
    }

    final bytes = await document.save();
    return SearchablePdfResult(
      bytes: bytes,
      pageCount: pages.length,
      lineCount: lineCount,
      skippedBlocks: skippedBlocks,
    );
  }

  static void _validateGeometry(
    int pixelWidth,
    int pixelHeight,
    double pageWidthPt,
    double pageHeightPt,
    int index,
  ) {
    final number = index + 1;
    if (pixelWidth <= 0 || pixelHeight <= 0) {
      throw ArgumentError(
        'Страница $number: размер изображения должен быть положительным.',
      );
    }
    if (!pageWidthPt.isFinite ||
        !pageHeightPt.isFinite ||
        pageWidthPt <= 0 ||
        pageHeightPt <= 0) {
      throw ArgumentError(
        'Страница $number: размер страницы в пунктах должен быть '
        'положительным конечным числом.',
      );
    }
  }

  static void _validateJpeg(Uint8List bytes, int index) {
    final number = index + 1;
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      throw ArgumentError(
        'Страница $number: ожидается JPEG-изображение (сигнатура FF D8).',
      );
    }
  }

  /// Рисует невидимые строки блока. Возвращает количество нарисованных
  /// строк или 0, если блок пропущен.
  static int _drawBlock({
    required PdfGraphics graphics,
    required PdfTtfFont font,
    required OcrTextBlock block,
    required SearchablePdfOverlayPage page,
    required double scaleX,
    required double scaleY,
  }) {
    final rawText = block.text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u00AD', '');
    if (rawText.trim().isEmpty) return 0;
    if (!block.left.isFinite ||
        !block.right.isFinite ||
        !block.top.isFinite ||
        !block.bottom.isFinite) {
      return 0;
    }
    final minX = math.min(block.left, block.right) * scaleX;
    final maxX = math.max(block.left, block.right) * scaleX;
    final minY = math.min(block.top, block.bottom) * scaleY;
    final maxY = math.max(block.top, block.bottom) * scaleY;
    final left = minX.clamp(0.0, page.pageWidthPt).toDouble();
    final right = maxX.clamp(0.0, page.pageWidthPt).toDouble();
    final top = minY.clamp(0.0, page.pageHeightPt).toDouble();
    final bottom = maxY.clamp(0.0, page.pageHeightPt).toDouble();
    final widthPt = right - left;
    final heightPt = bottom - top;
    if (widthPt < _minBlockSizePt || heightPt < _minBlockSizePt) {
      return 0;
    }
    final lines = rawText
        .split('\n')
        .map((line) => _sanitizeLine(line, font))
        .whereType<String>()
        .toList(growable: false);
    if (lines.isEmpty) return 0;
    final lineHeightPt = heightPt / lines.length;
    if (lineHeightPt < _minBlockSizePt) return 0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final metrics = font.stringMetrics(line);
      final naturalWidth = metrics.advanceWidth;
      var fontSize = lineHeightPt * _fontHeightFactor;
      if (naturalWidth > 0) {
        fontSize = math.min(fontSize, widthPt / naturalWidth);
      }
      fontSize = math.max(_minFontSize, fontSize);
      final lineTop = top + lineHeightPt * i;
      final lineBottom = lineTop + lineHeightPt;
      final baseline =
          page.pageHeightPt - (lineBottom - lineHeightPt * _baselineFactor);
      graphics.drawString(
        font,
        fontSize,
        line,
        left,
        baseline,
        mode: PdfTextRenderingMode.invisible,
      );
    }
    return lines.length;
  }

  /// Убирает управляющие символы и символы, отсутствующие в шрифте.
  /// Возвращает `null`, если после очистки строка пуста.
  static String? _sanitizeLine(String line, PdfTtfFont font) {
    final buffer = StringBuffer();
    for (final rune in line.runes) {
      if (rune == 0x09) {
        if (font.isRuneSupported(0x20)) buffer.writeCharCode(0x20);
        continue;
      }
      if (rune < 0x20 || rune == 0x7F) continue;
      if (!font.isRuneSupported(rune)) continue;
      buffer.writeCharCode(rune);
    }
    final text = buffer.toString().trim();
    return text.isEmpty ? null : text;
  }
}
