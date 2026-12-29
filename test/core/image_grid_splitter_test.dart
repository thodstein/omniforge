import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/image_grid_splitter.dart';

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

/// 4×4: левый верх — красный, правый верх — зелёный,
/// левый низ — синий, правый низ — светлый.
img.Image _quadrants() {
  final image = img.Image(width: 4, height: 4, numChannels: 3);
  for (var y = 0; y < 4; y++) {
    for (var x = 0; x < 4; x++) {
      if (y < 2 && x < 2) {
        image.setPixelRgb(x, y, 200, 30, 40);
      } else if (y < 2) {
        image.setPixelRgb(x, y, 20, 180, 50);
      } else if (x < 2) {
        image.setPixelRgb(x, y, 30, 50, 200);
      } else {
        image.setPixelRgb(x, y, 220, 220, 210);
      }
    }
  }
  return image;
}

void main() {
  group('ImageGridSplitter.splitBytes', () {
    test('4×4 → сетка 2×2: 4 фрагмента 2×2 с правильными квадрантами', () {
      final bytes = img.encodePng(_quadrants());
      final result = ImageGridSplitter.splitBytes(
        bytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
        format: 'png',
      );
      expect(result.sourceWidth, 4);
      expect(result.sourceHeight, 4);
      expect(result.rowHeights, <int>[2, 2]);
      expect(result.columnWidths, <int>[2, 2]);
      expect(result.format, 'png');
      expect(result.extension, 'png');
      expect(result.tiles, hasLength(4));

      final expected = <(int, int, int, int, List<int>)>[
        (1, 1, 0, 0, <int>[200, 30, 40]),
        (1, 2, 2, 0, <int>[20, 180, 50]),
        (2, 1, 0, 2, <int>[30, 50, 200]),
        (2, 2, 2, 2, <int>[220, 220, 210]),
      ];
      for (var i = 0; i < expected.length; i++) {
        final tile = result.tiles[i];
        final (row, column, x, y, color) = expected[i];
        expect(tile.row, row);
        expect(tile.column, column);
        expect(tile.x, x);
        expect(tile.y, y);
        expect(tile.width, 2);
        expect(tile.height, 2);
        expect(tile.bytes.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
        final decoded = img.decodeImage(tile.bytes)!;
        expect(decoded.width, 2);
        expect(decoded.height, 2);
        for (var dy = 0; dy < 2; dy++) {
          for (var dx = 0; dx < 2; dx++) {
            expect(_rgb(decoded, dx, dy), color);
          }
        }
      }
    });

    test('нечётные размеры: без потери пикселей и без сдвига координат', () {
      final source = img.Image(width: 5, height: 7, numChannels: 3);
      for (var y = 0; y < 7; y++) {
        for (var x = 0; x < 5; x++) {
          source.setPixelRgb(x, y, x * 40 + 10, y * 30 + 10, (x + y) * 20);
        }
      }
      final result = ImageGridSplitter.splitBytes(
        img.encodePng(source),
        sourceExtension: 'png',
        rows: 2,
        columns: 3,
        format: 'png',
      );
      expect(result.rowHeights, <int>[3, 4]);
      expect(result.columnWidths, <int>[1, 1, 3]);
      expect(result.rowHeights.fold<int>(0, (a, b) => a + b), 7);
      expect(result.columnWidths.fold<int>(0, (a, b) => a + b), 5);
      expect(result.tiles, hasLength(6));
      final seen = <String>{};
      for (final tile in result.tiles) {
        final decoded = img.decodeImage(tile.bytes)!;
        expect(decoded.width, tile.width);
        expect(decoded.height, tile.height);
        for (var dy = 0; dy < tile.height; dy++) {
          for (var dx = 0; dx < tile.width; dx++) {
            final sx = tile.x + dx;
            final sy = tile.y + dy;
            expect(_rgb(decoded, dx, dy), <int>[
              sx * 40 + 10,
              sy * 30 + 10,
              (sx + sy) * 20,
            ], reason: 'фрагмент r${tile.row}c${tile.column} ($sx,$sy)');
            expect(seen.add('$sx:$sy'), isTrue);
          }
        }
      }
      expect(seen, hasLength(35));
    });

    test('проценты нормализуются; остаток и минимум 1 px соблюдаются', () {
      expect(
        ImageGridSplitter.computePartSizes(
          totalSize: 10,
          count: 3,
          percentages: const <double>[1, 1, 2],
        ),
        <int>[3, 2, 5],
      );
      expect(
        ImageGridSplitter.computePartSizes(
          totalSize: 10,
          count: 2,
          percentages: const <double>[30, 90],
        ),
        <int>[3, 7],
      );
      expect(
        ImageGridSplitter.computePartSizes(
          totalSize: 5,
          count: 3,
          percentages: const <double>[100, 0.5, 0.5],
        ),
        <int>[3, 1, 1],
      );
      expect(ImageGridSplitter.computePartSizes(totalSize: 5, count: 2), <int>[
        2,
        3,
      ]);
      expect(ImageGridSplitter.computePartSizes(totalSize: 10, count: 3), <int>[
        3,
        3,
        4,
      ]);
      expect(
        ImageGridSplitter.computePartSizes(
          totalSize: 7,
          count: 2,
          percentages: const <double>[],
        ),
        <int>[3, 4],
      );
    });

    test('разрезание с процентами строк и колонок', () {
      final source = img.Image(width: 10, height: 5, numChannels: 3);
      for (var y = 0; y < 5; y++) {
        for (var x = 0; x < 10; x++) {
          source.setPixelRgb(x, y, x * 20, y * 40, 128);
        }
      }
      final result = ImageGridSplitter.splitBytes(
        img.encodePng(source),
        sourceExtension: 'png',
        rows: 2,
        columns: 3,
        rowPercentages: const <double>[40, 60],
        columnPercentages: const <double>[20, 30, 50],
        format: 'png',
      );
      expect(result.rowHeights, <int>[2, 3]);
      expect(result.columnWidths, <int>[2, 3, 5]);
      expect(result.tiles, hasLength(6));
      for (final tile in result.tiles) {
        final decoded = img.decodeImage(tile.bytes)!;
        expect(decoded.width, tile.width);
        expect(decoded.height, tile.height);
        for (var dy = 0; dy < tile.height; dy++) {
          for (var dx = 0; dx < tile.width; dx++) {
            final sx = tile.x + dx;
            final sy = tile.y + dy;
            expect(_rgb(decoded, dx, dy), <int>[sx * 20, sy * 40, 128]);
          }
        }
      }
      // Пустые списки процентов означают равномерное деление.
      final uniform = ImageGridSplitter.splitBytes(
        img.encodePng(source),
        sourceExtension: 'png',
        rows: 1,
        columns: 2,
        rowPercentages: const <double>[],
        columnPercentages: const <double>[],
        format: 'png',
      );
      expect(uniform.columnWidths, <int>[5, 5]);
      expect(uniform.rowHeights, <int>[5]);
      expect(uniform.tiles, hasLength(2));
    });

    test('форматы: png, jpg/jpeg, webp, keep и расширение bmp', () {
      final source = img.Image(width: 16, height: 16, numChannels: 3);
      for (var y = 0; y < 16; y++) {
        for (var x = 0; x < 16; x++) {
          source.setPixelRgb(x, y, x * 10, y * 10, 128);
        }
      }
      final pngBytes = img.encodePng(source);

      final jpg = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
        format: 'jpg',
        quality: 80,
      );
      expect(jpg.format, 'jpg');
      expect(jpg.extension, 'jpg');
      expect(jpg.tiles.first.bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final jpgDecoded = img.decodeImage(jpg.tiles.first.bytes)!;
      expect(jpgDecoded.width, 8);
      expect(jpgDecoded.height, 8);

      final jpegAlias = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'png',
        rows: 1,
        columns: 2,
        format: 'jpeg',
        quality: 70,
      );
      expect(jpegAlias.format, 'jpg');
      expect(jpegAlias.extension, 'jpg');

      final webp = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
        format: 'webp',
        quality: 75,
      );
      expect(webp.format, 'webp');
      expect(webp.extension, 'webp');
      final webpBytes = webp.tiles.first.bytes;
      expect(String.fromCharCodes(webpBytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(webpBytes.sublist(8, 12)), 'WEBP');
      final webpDecoded = img.decodeImage(webpBytes)!;
      expect(webpDecoded.width, 8);
      expect(webpDecoded.height, 8);

      final keepPng = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
      );
      expect(keepPng.format, 'png');
      expect(keepPng.extension, 'png');

      final keepJpeg = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: '.JPEG',
        rows: 2,
        columns: 2,
      );
      expect(keepJpeg.format, 'jpg');
      expect(keepJpeg.extension, 'jpeg');

      final keepBmp = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'bmp',
        rows: 1,
        columns: 2,
      );
      expect(keepBmp.format, 'bmp');
      expect(keepBmp.extension, 'bmp');
      expect(
        String.fromCharCodes(keepBmp.tiles.first.bytes.sublist(0, 2)),
        'BM',
      );
      expect(img.decodeImage(keepBmp.tiles.first.bytes)!.width, 8);

      final keepTif = ImageGridSplitter.splitBytes(
        pngBytes,
        sourceExtension: 'tif',
        rows: 1,
        columns: 2,
      );
      expect(keepTif.format, 'tiff');
      expect(keepTif.extension, 'tif');
    });

    test('ошибки форматов, качества и декодирования — по-русски', () {
      final pngBytes = img.encodePng(_quadrants());
      EngineException capture(void Function() action) {
        try {
          action();
        } on EngineException catch (error) {
          return error;
        }
        fail('Ожидалось EngineException');
      }

      final unsupportedKeep = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'psd',
          rows: 2,
          columns: 2,
        ),
      );
      expect(unsupportedKeep.message, contains('psd'));
      expect(unsupportedKeep.message, contains('не поддерживается'));

      final emptyExt = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: '',
          rows: 2,
          columns: 2,
        ),
      );
      expect(emptyExt.message, contains('формат'));

      for (final format in <String>['bmp', 'tiff', 'gif', 'heic']) {
        final error = capture(
          () => ImageGridSplitter.splitBytes(
            pngBytes,
            sourceExtension: 'png',
            rows: 2,
            columns: 2,
            format: format,
          ),
        );
        expect(error.message, contains('не поддерживается'));
      }

      final badQuality = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          quality: 0,
        ),
      );
      expect(badQuality.message, contains('Качество'));

      final tooHigh = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          quality: 101,
        ),
      );
      expect(tooHigh.message, contains('Качество'));

      final emptyBytes = capture(
        () => ImageGridSplitter.splitBytes(
          const <int>[],
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
        ),
      );
      expect(emptyBytes.message, contains('пуст'));

      final garbage = capture(
        () => ImageGridSplitter.splitBytes(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
        ),
      );
      expect(garbage.message, contains('декодировать'));
    });

    test('валидация сетки и процентов', () {
      final pngBytes = img.encodePng(_quadrants());
      EngineException capture(void Function() action) {
        try {
          action();
        } on EngineException catch (error) {
          return error;
        }
        fail('Ожидалось EngineException');
      }

      expect(
        capture(() => ImageGridSplitter.validateGrid(1, 1)).message,
        contains('одновременно'),
      );
      expect(
        capture(() => ImageGridSplitter.validateGrid(0, 2)).message,
        contains('1–20'),
      );
      expect(
        capture(() => ImageGridSplitter.validateGrid(21, 2)).message,
        contains('1–20'),
      );
      expect(
        capture(() => ImageGridSplitter.validateGrid(2, 0)).message,
        contains('1–20'),
      );
      expect(
        capture(() => ImageGridSplitter.validateGrid(2, 21)).message,
        contains('1–20'),
      );

      expect(
        capture(
          () => ImageGridSplitter.splitBytes(
            pngBytes,
            sourceExtension: 'png',
            rows: 1,
            columns: 1,
          ),
        ).message,
        contains('одновременно'),
      );
      expect(
        capture(
          () => ImageGridSplitter.splitBytes(
            pngBytes,
            sourceExtension: 'png',
            rows: 5,
            columns: 2,
          ),
        ).message,
        contains('высоты'),
      );
      expect(
        capture(
          () => ImageGridSplitter.splitBytes(
            pngBytes,
            sourceExtension: 'png',
            rows: 2,
            columns: 5,
          ),
        ).message,
        contains('ширины'),
      );

      final rowCountMismatch = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          rowPercentages: const <double>[50],
        ),
      );
      expect(rowCountMismatch.message, contains('rowPercentages'));
      expect(rowCountMismatch.message, contains('2'));

      final columnCountMismatch = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          columnPercentages: const <double>[10, 20, 70],
        ),
      );
      expect(columnCountMismatch.message, contains('columnPercentages'));

      final zeroRow = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          rowPercentages: const <double>[0, 100],
        ),
      );
      expect(zeroRow.message, contains('положительными'));

      final negativeColumn = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          columnPercentages: const <double>[-10, 110],
        ),
      );
      expect(negativeColumn.message, contains('положительными'));

      final nanPercent = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          rowPercentages: const <double>[double.nan, 50],
        ),
      );
      expect(nanPercent.message, contains('положительными'));

      final infPercent = capture(
        () => ImageGridSplitter.splitBytes(
          pngBytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          columnPercentages: const <double>[double.infinity, 50],
        ),
      );
      expect(infPercent.message, contains('положительными'));

      expect(
        capture(
          () => ImageGridSplitter.computePartSizes(totalSize: 4, count: 0),
        ).message,
        contains('1–20'),
      );
      expect(
        capture(
          () => ImageGridSplitter.computePartSizes(totalSize: 2, count: 3),
        ).message,
        contains('меньше числа частей'),
      );
    });

    test('сообщает прогресс по фрагментам', () {
      final progress = <String>[];
      final result = ImageGridSplitter.splitBytes(
        img.encodePng(_quadrants()),
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
        format: 'png',
        onTileProgress: (processed, total) => progress.add('$processed/$total'),
      );
      expect(result.tiles, hasLength(4));
      expect(progress, <String>['1/4', '2/4', '3/4', '4/4']);
    });
  });
}
