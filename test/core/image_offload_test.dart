import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/isolate/isolate_pool.dart';
import 'package:omniforge/core/isolate/isolate_wire.dart';
import 'package:omniforge/core/process/cancellation.dart';

List<int> _rgbAt(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

Uint8List _samplePng(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 9) % 256, (y * 13) % 256, (x + y) % 256);
    }
  }
  return img.encodePng(image);
}

/// Псевдослучайное изображение, чтобы PNG превысил порог transferable-байтов.
Uint8List _largeNoisyPng(int width, int height) {
  var state = 123456789;
  int nextByte() {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    return (state >> 16) & 0xFF;
  }

  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, nextByte(), nextByte(), nextByte());
    }
  }
  return img.encodePng(image);
}

void main() {
  group('OffloadTasks.imageSplit', () {
    test('InlineCpuExecutor и IsolatePool дают одинаковые фрагменты', () async {
      const inline = InlineCpuExecutor();
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final bytes = _samplePng(24, 16);

      final direct = await OffloadTasks.imageSplit(
        inline,
        imageBytes: bytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 3,
        rowPercentages: const <double>[35, 65],
        columnPercentages: const <double>[20, 30, 50],
        format: 'png',
        cancel: CancellationToken(),
      );
      final pooled = await OffloadTasks.imageSplit(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 3,
        rowPercentages: const <double>[35, 65],
        columnPercentages: const <double>[20, 30, 50],
        format: 'png',
        cancel: CancellationToken(),
      );
      expect(pool.workerCount, 1);
      expect(pooled.sourceWidth, 24);
      expect(pooled.sourceHeight, 16);
      expect(pooled.format, 'png');
      expect(pooled.extension, 'png');
      expect(pooled.rowHeights, direct.rowHeights);
      expect(pooled.columnWidths, direct.columnWidths);
      expect(pooled.rowHeights.fold<int>(0, (a, b) => a + b), 16);
      expect(pooled.columnWidths.fold<int>(0, (a, b) => a + b), 24);
      expect(pooled.tiles, hasLength(direct.tiles.length));
      expect(pooled.tiles, hasLength(6));
      for (var i = 0; i < direct.tiles.length; i++) {
        final a = direct.tiles[i];
        final b = pooled.tiles[i];
        expect(b.row, a.row);
        expect(b.column, a.column);
        expect(b.x, a.x);
        expect(b.y, a.y);
        expect(b.width, a.width);
        expect(b.height, a.height);
        expect(b.bytes, a.bytes);
      }
    });

    test('формат jpg и keep через пул: расширение и валидность', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final bytes = _samplePng(16, 16);
      final jpg = await OffloadTasks.imageSplit(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
        format: 'jpg',
        quality: 80,
      );
      expect(jpg.format, 'jpg');
      expect(jpg.extension, 'jpg');
      expect(jpg.tiles, hasLength(4));
      expect(jpg.tiles.first.bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final decoded = img.decodeImage(jpg.tiles.first.bytes)!;
      expect(decoded.width, 8);
      expect(decoded.height, 8);

      final keep = await OffloadTasks.imageSplit(
        pool,
        imageBytes: bytes,
        sourceExtension: '.jpeg',
        rows: 1,
        columns: 2,
      );
      expect(keep.format, 'jpg');
      expect(keep.extension, 'jpeg');
      expect(keep.tiles, hasLength(2));
    });

    test('ошибки валидации восстанавливаются как EngineException', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final bytes = _samplePng(8, 8);
      await expectLater(
        OffloadTasks.imageSplit(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          rows: 1,
          columns: 1,
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('одновременно'),
          ),
        ),
      );
      await expectLater(
        OffloadTasks.imageSplit(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          rowPercentages: const <double>[50],
        ),
        throwsA(
          isA<EngineException>().having(
            (error) => error.message,
            'message',
            contains('rowPercentages'),
          ),
        ),
      );
      await inlineError(
        OffloadTasks.imageSplit(
          pool,
          imageBytes: bytes,
          sourceExtension: 'psd',
          rows: 2,
          columns: 2,
        ),
        'не поддерживается',
      );
      // После ошибки пул остаётся работоспособным.
      final ok = await OffloadTasks.imageSplit(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        rows: 2,
        columns: 2,
      );
      expect(ok.tiles, hasLength(4));
    });

    test('отмена до запуска — CancelledException в inline и пуле', () async {
      final bytes = _samplePng(8, 8);
      final inlineToken = CancellationToken()..cancel('Отмена inline');
      await expectLater(
        OffloadTasks.imageSplit(
          const InlineCpuExecutor(),
          imageBytes: bytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          cancel: inlineToken,
        ),
        throwsA(isA<CancelledException>()),
      );
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final poolToken = CancellationToken()..cancel('Отмена пула');
      await expectLater(
        OffloadTasks.imageSplit(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          rows: 2,
          columns: 2,
          cancel: poolToken,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(pool.workerCount, 0);
    });
  });

  group('OffloadTasks.imageAdjust', () {
    test(
      'InlineCpuExecutor и IsolatePool: крупные байты и одинаковый результат',
      () async {
        const inline = InlineCpuExecutor();
        final pool = IsolatePool(maxWorkers: 1);
        addTearDown(pool.dispose);
        final bytes = _largeNoisyPng(200, 150);
        expect(bytes.length, greaterThan(binaryTransferThreshold));

        final direct = await OffloadTasks.imageAdjust(
          inline,
          imageBytes: bytes,
          sourceExtension: 'png',
          preset: 'grayscale',
          brightness: 20,
          contrast: 10,
          format: 'png',
        );
        final pooled = await OffloadTasks.imageAdjust(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          preset: 'grayscale',
          brightness: 20,
          contrast: 10,
          format: 'png',
        );
        expect(pooled.width, 200);
        expect(pooled.height, 150);
        expect(pooled.format, 'png');
        expect(pooled.extension, 'png');
        expect(pooled.bytes.length, direct.bytes.length);
        expect(pooled.bytes, direct.bytes);
        final decoded = img.decodeImage(pooled.bytes)!;
        expect(decoded.width, 200);
        expect(decoded.height, 150);
        final pixel = _rgbAt(decoded, 10, 10);
        expect(pixel[0], pixel[1]);
        expect(pixel[1], pixel[2]);
      },
    );

    test('форматы jpg/webp через пул и ошибки параметров', () async {
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final bytes = _samplePng(16, 16);
      final jpg = await OffloadTasks.imageAdjust(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        preset: 'invert',
        format: 'jpg',
        quality: 80,
      );
      expect(jpg.format, 'jpg');
      expect(jpg.extension, 'jpg');
      expect(jpg.bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(img.decodeImage(jpg.bytes)!.width, 16);

      final webp = await OffloadTasks.imageAdjust(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        preset: 'sepia',
        format: 'webp',
        quality: 75,
      );
      expect(webp.format, 'webp');
      expect(webp.extension, 'webp');
      expect(String.fromCharCodes(webp.bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(webp.bytes.sublist(8, 12)), 'WEBP');
      expect(img.decodeImage(webp.bytes)!.height, 16);

      await inlineError(
        OffloadTasks.imageAdjust(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          preset: 'disco',
        ),
        'пресет',
      );
      await inlineError(
        OffloadTasks.imageAdjust(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          brightness: 500,
        ),
        'Яркость',
      );
      await inlineError(
        OffloadTasks.imageAdjust(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
        ),
        'Не заданы параметры',
      );
      final ok = await OffloadTasks.imageAdjust(
        pool,
        imageBytes: bytes,
        sourceExtension: 'png',
        preset: 'invert',
        format: 'png',
      );
      expect(ok.format, 'png');
      expect(ok.bytes, isNotEmpty);
    });

    test('отмена до запуска — CancelledException в inline и пуле', () async {
      final bytes = _samplePng(8, 8);
      final inlineToken = CancellationToken()..cancel('Отмена inline');
      await expectLater(
        OffloadTasks.imageAdjust(
          const InlineCpuExecutor(),
          imageBytes: bytes,
          sourceExtension: 'png',
          preset: 'invert',
          cancel: inlineToken,
        ),
        throwsA(isA<CancelledException>()),
      );
      final pool = IsolatePool(maxWorkers: 1);
      addTearDown(pool.dispose);
      final poolToken = CancellationToken()..cancel('Отмена пула');
      await expectLater(
        OffloadTasks.imageAdjust(
          pool,
          imageBytes: bytes,
          sourceExtension: 'png',
          preset: 'invert',
          cancel: poolToken,
        ),
        throwsA(isA<CancelledException>()),
      );
      expect(pool.workerCount, 0);
    });
  });
}

Future<void> inlineError(Future<Object?> future, String messagePart) async {
  await expectLater(
    future,
    throwsA(
      isA<EngineException>().having(
        (error) => error.message,
        'message',
        contains(messagePart),
      ),
    ),
  );
}
