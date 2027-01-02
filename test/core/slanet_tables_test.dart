import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/ocr/slanet_tables.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/python/python_sidecar.dart';
import 'package:path/path.dart' as p;

/// Синтетическая таблица 2×2 (600×400): белый фон, тёмная сетка и
/// текстоподобные штрихи в ячейках.
Uint8List _syntheticTablePng() {
  final image = img.Image(width: 600, height: 400, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  void horizontal(int y, int x0, int x1) {
    for (var x = x0; x <= x1; x++) {
      image.setPixelRgb(x, y, 20, 20, 20);
      image.setPixelRgb(x, y + 1, 20, 20, 20);
    }
  }

  void vertical(int x, int y0, int y1) {
    for (var y = y0; y <= y1; y++) {
      image.setPixelRgb(x, y, 20, 20, 20);
      image.setPixelRgb(x + 1, y, 20, 20, 20);
    }
  }

  horizontal(50, 50, 552);
  horizontal(200, 50, 552);
  horizontal(348, 50, 552);
  vertical(50, 50, 350);
  vertical(299, 50, 350);
  vertical(550, 50, 350);
  for (final cell in <(int, int)>[
    (80, 120),
    (330, 120),
    (80, 270),
    (330, 270),
  ]) {
    for (var line = 0; line < 3; line++) {
      final y = cell.$2 + line * 12;
      for (var x = cell.$1; x < cell.$1 + 140; x++) {
        image.setPixelRgb(x, y, 40, 40, 40);
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory workDir;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_slanet_test_');
    workDir = Directory(p.join(sandbox.path, 'work'))
      ..createSync(recursive: true);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('SlanetTables', () {
    test('пустое изображение и отмена проверяются до запуска', () async {
      final tables = SlanetTables();
      await expectLater(
        tables.recognize(Uint8List(0)),
        throwsA(isA<ArgumentError>()),
      );
      final token = CancellationToken()..cancel('тест отмены');
      await expectLater(
        tables.recognize(_syntheticTablePng(), cancel: token),
        throwsA(isA<CancelledException>()),
      );
    });

    test(
      'отсутствующая модель: isAvailable=false, SlanetTablesUnavailable',
      () async {
        final tables = SlanetTables(
          modelPath: p.join(sandbox.path, 'missing_slanet.onnx'),
        );
        expect(await tables.isAvailable(), isFalse);
        await expectLater(
          tables.recognize(_syntheticTablePng(), workDir: workDir),
          throwsA(isA<SlanetTablesUnavailable>()),
        );
      },
    );

    test('недоступный интерпретатор: isAvailable=false', () async {
      final tables = SlanetTables(
        sidecar: PythonSidecar(
          executableOverride: 'omniforge-missing-interpreter-xyz',
        ),
      );
      expect(await tables.isAvailable(), isFalse);
      await expectLater(
        tables.recognize(_syntheticTablePng(), workDir: workDir),
        throwsA(isA<SlanetTablesUnavailable>()),
      );
    });

    test('распознавание синтетической таблицы 2×2', () async {
      final tables = SlanetTables();
      final available = await tables.isAvailable(workDir: workDir);
      if (!available) {
        markTestSkipped(
          'Распознавание таблиц SLANet недоступно (нет модели или модулей)',
        );
        return;
      }
      final imageBytes = _syntheticTablePng();
      final result = await tables.recognize(imageBytes, workDir: workDir);
      expect(result, isNotEmpty);
      final table = result.first;
      expect(table.cells, isNotEmpty);
      expect(table.rows, greaterThanOrEqualTo(1));
      expect(table.cols, greaterThanOrEqualTo(1));
      expect(table.html, contains('<table'));
      expect(table.confidence, greaterThan(0.5));
      expect(table.left, greaterThanOrEqualTo(0));
      expect(table.top, greaterThanOrEqualTo(0));
      expect(table.right, lessThanOrEqualTo(600));
      expect(table.bottom, lessThanOrEqualTo(400));
      expect(table.right, greaterThanOrEqualTo(table.left));
      expect(table.bottom, greaterThanOrEqualTo(table.top));

      var hasNonDegenerateCell = false;
      for (final cell in table.cells) {
        expect(cell.row, greaterThanOrEqualTo(0));
        expect(cell.col, greaterThanOrEqualTo(0));
        expect(cell.rowspan, greaterThanOrEqualTo(1));
        expect(cell.colspan, greaterThanOrEqualTo(1));
        expect(cell.row, lessThan(table.rows));
        expect(cell.col, lessThan(table.cols));
        expect(cell.left, greaterThanOrEqualTo(0));
        expect(cell.top, greaterThanOrEqualTo(0));
        expect(cell.right, lessThanOrEqualTo(600));
        expect(cell.bottom, lessThanOrEqualTo(400));
        expect(cell.right, greaterThanOrEqualTo(cell.left));
        expect(cell.bottom, greaterThanOrEqualTo(cell.top));
        expect(cell.quad.length, 8);
        for (final value in cell.quad) {
          expect(value.isFinite, isTrue);
        }
        if (cell.width > 0 && cell.height > 0) hasNonDegenerateCell = true;
      }
      expect(hasNonDegenerateCell, isTrue);
      final json = table.toJson();
      expect(json['rows'], table.rows);
      expect(json['cells'], hasLength(table.cells.length));
      expect(workDir.listSync(), isEmpty);
    });
  });
}
