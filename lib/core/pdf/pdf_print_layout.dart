import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Размер листа для печати в точках PDF.
class PrintSheetSize {
  const PrintSheetSize(this.width, this.height);

  static const PrintSheetSize a4Portrait = PrintSheetSize(595.28, 841.89);
  static const PrintSheetSize a4Landscape = PrintSheetSize(841.89, 595.28);

  final double width;
  final double height;
}

/// Раскладка страниц для печати: N-up, буклет и разрезка разворотов.
///
/// Композиция выполняется растрово через пакет `image` из PNG-рендеров
/// страниц (по умолчанию 200 DPI; допустимо 72–600 DPI — печатное качество),
/// затем листы упаковываются в PDF движком/PdfOverlayBuilder.
abstract final class PdfPrintLayout {
  static const double a4WidthPt = 595.28;
  static const double a4HeightPt = 841.89;

  /// DPI рендера/листа по умолчанию (печатное качество вместо 96 DPI).
  static const int defaultDpi = 200;
  static const int minDpi = 72;
  static const int maxDpi = 600;

  /// Сетка (колонки, строки) для N страниц на листе.
  static ({int columns, int rows}) gridFor(int perSheet) {
    switch (perSheet) {
      case 2:
        return (columns: 1, rows: 2);
      case 4:
        return (columns: 2, rows: 2);
      case 6:
        return (columns: 2, rows: 3);
      case 9:
        return (columns: 3, rows: 3);
      case 16:
        return (columns: 4, rows: 4);
      default:
        throw ArgumentError.value(
          perSheet,
          'perSheet',
          'Поддерживается 2, 4, 6, 9 или 16 страниц на листе',
        );
    }
  }

  /// Пиксельные размеры листа при данном DPI.
  static ({int width, int height}) sheetPixels({
    bool landscape = false,
    int dpi = defaultDpi,
  }) {
    if (dpi < minDpi || dpi > maxDpi) {
      throw ArgumentError.value(dpi, 'dpi', 'Допустимо 72…600 DPI');
    }
    final widthPt = landscape ? a4HeightPt : a4WidthPt;
    final heightPt = landscape ? a4WidthPt : a4HeightPt;
    return (
      width: (widthPt / 72 * dpi).round(),
      height: (heightPt / 72 * dpi).round(),
    );
  }

  /// Собирает листы N-up. [pagePngs] — рендеры страниц исходного документа;
  /// неполный последний лист дополняется пустыми ячейками. Возвращает PNG
  /// каждого листа.
  static List<Uint8List> composeNUp({
    required List<Uint8List> pagePngs,
    int perSheet = 4,
    bool landscape = false,
    int dpi = defaultDpi,
    int gap = 8,
    int margin = 14,
    bool borders = true,
  }) {
    if (pagePngs.isEmpty) {
      throw ArgumentError.value(pagePngs, 'pagePngs', 'Нет страниц');
    }
    if (gap < 0 || margin < 0) {
      throw ArgumentError('Отступы раскладки не могут быть отрицательными.');
    }
    final grid = gridFor(perSheet);
    final sheetSize = sheetPixels(landscape: landscape, dpi: dpi);
    final sheetWidth = sheetSize.width;
    final sheetHeight = sheetSize.height;
    final cellWidth =
        (sheetWidth - margin * 2 - gap * (grid.columns - 1)) / grid.columns;
    final cellHeight =
        (sheetHeight - margin * 2 - gap * (grid.rows - 1)) / grid.rows;
    if (cellWidth < 8 || cellHeight < 8) {
      throw ArgumentError('Слишком маленький лист или большие отступы.');
    }
    final sheets = <Uint8List>[];
    for (var start = 0; start < pagePngs.length; start += perSheet) {
      final sheet = img.Image(
        width: sheetWidth,
        height: sheetHeight,
        numChannels: 3,
      );
      img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
      for (var slot = 0; slot < perSheet; slot++) {
        final pageIndex = start + slot;
        if (pageIndex >= pagePngs.length) break;
        final decoded = img.decodeImage(pagePngs[pageIndex]);
        if (decoded == null) {
          throw FormatException(
            'Не удалось декодировать рендер страницы ${pageIndex + 1}.',
          );
        }
        final column = slot % grid.columns;
        final row = slot ~/ grid.columns;
        final cellLeft = (margin + column * (cellWidth + gap)).round();
        final cellTop = (margin + row * (cellHeight + gap)).round();
        final cellW = cellWidth.floor();
        final cellH = cellHeight.floor();
        final scale = (cellW / decoded.width) < (cellH / decoded.height)
            ? cellW / decoded.width
            : cellH / decoded.height;
        final drawW = (decoded.width * scale).round().clamp(1, cellW);
        final drawH = (decoded.height * scale).round().clamp(1, cellH);
        final resized = img.copyResize(
          decoded,
          width: drawW,
          height: drawH,
          interpolation: img.Interpolation.linear,
        );
        final dstX = cellLeft + ((cellW - drawW) / 2).round();
        final dstY = cellTop + ((cellH - drawH) / 2).round();
        img.compositeImage(sheet, resized, dstX: dstX, dstY: dstY);
        if (borders) {
          _strokeRect(
            sheet,
            cellLeft,
            cellTop,
            cellLeft + cellW,
            cellTop + cellH,
          );
        }
      }
      sheets.add(Uint8List.fromList(img.encodePng(sheet)));
    }
    return sheets;
  }

  /// Собирает развороты буклета: на каждом листе A4 landscape слева и справа
  /// размещены две страницы (или пустая ячейка). [pageByOrder] — функция,
  /// возвращающая PNG страницы по 0-based индексу либо `null` для пустой.
  static List<Uint8List> composeBooklet({
    required int pageCount,
    required Uint8List? Function(int index) pageByOrder,
    int dpi = defaultDpi,
  }) {
    if (pageCount <= 0) {
      throw ArgumentError.value(pageCount, 'pageCount', 'Нет страниц');
    }
    final total = ((pageCount + 3) ~/ 4) * 4;
    final sheetSize = sheetPixels(landscape: true, dpi: dpi);
    final width = sheetSize.width;
    final height = sheetSize.height;
    const margin = 14;
    const foldExtra = 10;
    final halfWidth = (width - margin * 2 - foldExtra) / 2;
    final cellHeight = height - margin * 2;
    List<Uint8List> renderSide(Uint8List? leftPng, Uint8List? rightPng) {
      final sheet = img.Image(width: width, height: height, numChannels: 3);
      img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
      void place(Uint8List? png, int cellLeft) {
        if (png == null) return;
        final decoded = img.decodeImage(png);
        if (decoded == null) {
          throw const FormatException(
            'Не удалось декодировать страницу буклета.',
          );
        }
        final scale =
            (halfWidth / decoded.width) < (cellHeight / decoded.height)
            ? halfWidth / decoded.width
            : cellHeight / decoded.height;
        final drawW = (decoded.width * scale).round().clamp(
          1,
          halfWidth.floor(),
        );
        final drawH = (decoded.height * scale).round().clamp(
          1,
          cellHeight.floor(),
        );
        final resized = img.copyResize(
          decoded,
          width: drawW,
          height: drawH,
          interpolation: img.Interpolation.linear,
        );
        final dstX = cellLeft + ((halfWidth - drawW) / 2).round();
        final dstY = margin + ((cellHeight - drawH) / 2).round();
        img.compositeImage(sheet, resized, dstX: dstX, dstY: dstY);
      }

      final leftCell = margin.round();
      final rightCell = (margin + halfWidth + foldExtra).round();
      place(leftPng, leftCell);
      place(rightPng, rightCell);
      // Линия сгиба по центру листа.
      final foldX = (width / 2).round();
      for (var y = margin; y < height - margin; y++) {
        sheet.setPixelRgb(foldX, y, 190, 190, 190);
      }
      return <Uint8List>[Uint8List.fromList(img.encodePng(sheet))];
    }

    final result = <Uint8List>[];
    final sheetCount = total ~/ 4;
    for (var i = 0; i < sheetCount; i++) {
      final frontLeft = total - 1 - 2 * i;
      final frontRight = 2 * i;
      final backLeft = 2 * i + 1;
      final backRight = total - 2 - 2 * i;
      Uint8List? pngOrNull(int index) =>
          index >= 0 && index < pageCount ? pageByOrder(index) : null;
      result.addAll(renderSide(pngOrNull(frontLeft), pngOrNull(frontRight)));
      result.addAll(renderSide(pngOrNull(backLeft), pngOrNull(backRight)));
    }
    return result;
  }

  static void _strokeRect(img.Image target, int x0, int y0, int x1, int y1) {
    final color = img.ColorRgb8(170, 170, 170);
    final maxX = target.width - 1;
    final maxY = target.height - 1;
    final left = x0.clamp(0, maxX);
    final top = y0.clamp(0, maxY);
    final right = x1.clamp(0, maxX);
    final bottom = y1.clamp(0, maxY);
    for (var x = left; x <= right; x++) {
      target.setPixelRgb(
        x,
        top,
        color.r.toInt(),
        color.g.toInt(),
        color.b.toInt(),
      );
      target.setPixelRgb(
        x,
        bottom,
        color.r.toInt(),
        color.g.toInt(),
        color.b.toInt(),
      );
    }
    for (var y = top; y <= bottom; y++) {
      target.setPixelRgb(
        left,
        y,
        color.r.toInt(),
        color.g.toInt(),
        color.b.toInt(),
      );
      target.setPixelRgb(
        right,
        y,
        color.r.toInt(),
        color.g.toInt(),
        color.b.toInt(),
      );
    }
  }
}
