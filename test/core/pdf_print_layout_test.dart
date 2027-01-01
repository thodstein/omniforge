import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/pdf/pdf_print_layout.dart';

Uint8List _solidPng(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('PdfPrintLayout', () {
    test('сетки N-up и размеры листа', () {
      expect(PdfPrintLayout.gridFor(2), (columns: 1, rows: 2));
      expect(PdfPrintLayout.gridFor(4), (columns: 2, rows: 2));
      expect(PdfPrintLayout.gridFor(6), (columns: 2, rows: 3));
      expect(PdfPrintLayout.gridFor(9), (columns: 3, rows: 3));
      expect(PdfPrintLayout.gridFor(16), (columns: 4, rows: 4));
      expect(() => PdfPrintLayout.gridFor(3), throwsA(isA<ArgumentError>()));
      final portrait = PdfPrintLayout.sheetPixels(dpi: 72);
      expect(portrait.width, 595);
      expect(portrait.height, 842);
      final landscape = PdfPrintLayout.sheetPixels(landscape: true, dpi: 72);
      expect(landscape.width, 842);
      expect(landscape.height, 595);
      expect(
        () => PdfPrintLayout.sheetPixels(dpi: 10),
        throwsA(isA<ArgumentError>()),
      );
      // Печатное качество по умолчанию — 200 DPI (72…600).
      expect(PdfPrintLayout.defaultDpi, 200);
      final defaultSheet = PdfPrintLayout.sheetPixels();
      expect(defaultSheet.width, 1654);
      expect(defaultSheet.height, 2339);
      final high = PdfPrintLayout.sheetPixels(dpi: 600);
      expect(high.width, 4961);
      expect(high.height, 7016);
      expect(
        () => PdfPrintLayout.sheetPixels(dpi: 71),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => PdfPrintLayout.sheetPixels(dpi: 601),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('N-up 4: 5 страниц → 2 листа, пустая ячейка и цвета страниц', () {
      final pagePngs = <Uint8List>[
        _solidPng(200, 280, 220, 40, 40),
        _solidPng(200, 280, 40, 200, 40),
        _solidPng(200, 280, 40, 40, 220),
        _solidPng(200, 280, 220, 200, 40),
        _solidPng(200, 280, 200, 40, 200),
      ];
      final sheets = PdfPrintLayout.composeNUp(
        pagePngs: pagePngs,
        perSheet: 4,
        dpi: 72,
      );
      expect(sheets, hasLength(2));
      final first = img.decodePng(sheets[0])!;
      final second = img.decodePng(sheets[1])!;
      expect(first.width, 595);
      expect(first.height, 842);
      // Верхняя левая ячейка — красная страница, верхняя правая — зелёная.
      final topLeft = first.getPixel(120, 200);
      expect(topLeft.r, greaterThan(180));
      expect(topLeft.g, lessThan(90));
      final topRight = first.getPixel(450, 200);
      expect(topRight.g, greaterThan(160));
      expect(topRight.r, lessThan(90));
      // На втором листе только одна страница (пурпурная) в левом верхнем углу.
      final fifth = second.getPixel(120, 200);
      expect(fifth.r, greaterThan(160));
      expect(fifth.b, greaterThan(160));
      expect(fifth.g, lessThan(90));
      // Пустая ячейка справа вверху — белая.
      final empty = second.getPixel(450, 200);
      expect(empty.r, 255);
      expect(empty.g, 255);
      expect(empty.b, 255);
    });

    test('N-up 2 и 6: альбомная ориентация и проверка ошибок', () {
      final pages = <Uint8List>[
        _solidPng(100, 140, 10, 10, 10),
        _solidPng(100, 140, 20, 20, 20),
        _solidPng(100, 140, 30, 30, 30),
        _solidPng(100, 140, 40, 40, 40),
        _solidPng(100, 140, 50, 50, 50),
        _solidPng(100, 140, 60, 60, 60),
        _solidPng(100, 140, 70, 70, 70),
      ];
      final sheets2 = PdfPrintLayout.composeNUp(
        pagePngs: pages,
        perSheet: 2,
        landscape: true,
        dpi: 72,
      );
      expect(sheets2, hasLength(4));
      expect(img.decodePng(sheets2.first)!.width, 842);
      final sheets6 = PdfPrintLayout.composeNUp(
        pagePngs: pages,
        perSheet: 6,
        dpi: 72,
      );
      expect(sheets6, hasLength(2));
      expect(
        () => PdfPrintLayout.composeNUp(pagePngs: const <Uint8List>[]),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => PdfPrintLayout.composeNUp(pagePngs: pages, perSheet: 4, gap: -1),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('буклет 8 страниц: 4 стороны листа с линией сгиба', () {
      final pngs = <Uint8List>[
        for (var i = 0; i < 8; i++)
          _solidPng(160, 220, 30 * (i + 1), 20, 200 - 15 * i),
      ];
      final sides = PdfPrintLayout.composeBooklet(
        pageCount: 8,
        pageByOrder: (index) => pngs[index],
        dpi: 72,
      );
      expect(sides, hasLength(4));
      final first = img.decodePng(sides.first)!;
      expect(first.width, 842);
      expect(first.height, 595);
      // Слева страница 8 (индекс 7) — цвет r=240, справа страница 1 (r=30).
      final leftPixel = first.getPixel(150, 300);
      final rightPixel = first.getPixel(690, 300);
      expect(leftPixel.r, greaterThan(200));
      expect(rightPixel.r, lessThan(70));
      // Линия сгиба в центре серая.
      final fold = first.getPixel(421, 300);
      expect(fold.r, inInclusiveRange(180, 200));
      expect(fold.g, inInclusiveRange(180, 200));
    });

    test('буклет 5 страниц: пустые ячейки и 4 стороны', () {
      final pngs = <Uint8List>[
        for (var i = 0; i < 5; i++) _solidPng(160, 220, 20 + i * 40, 80, 80),
      ];
      final sides = PdfPrintLayout.composeBooklet(
        pageCount: 5,
        pageByOrder: (index) => index < pngs.length ? pngs[index] : null,
        dpi: 72,
      );
      expect(sides, hasLength(4));
      // Первая сторона: слева пусто (белое), справа страница 1.
      final front = img.decodePng(sides.first)!;
      final left = front.getPixel(150, 300);
      expect(left.r, 255);
      expect(left.g, 255);
      expect(left.b, 255);
      final right = front.getPixel(690, 300);
      expect(right.r, 20);
      expect(
        () => PdfPrintLayout.composeBooklet(
          pageCount: 0,
          pageByOrder: (_) => null,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
