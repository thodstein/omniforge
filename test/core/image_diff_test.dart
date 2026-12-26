import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/pdf/image_diff.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_imgdiff_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<File> sample(String name, List<List<int>> rows) async {
    // 1 = чёрный пиксель, 0 = белый.
    final image = img.Image(
      width: rows.first.length,
      height: rows.length,
      numChannels: 3,
    );
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows[y].length; x++) {
        if (rows[y][x] != 0) image.setPixelRgb(x, y, 0, 0, 0);
      }
    }
    final file = File(p.join(sandbox.path, name));
    await file.writeAsBytes(img.encodePng(image), flush: true);
    return file;
  }

  test(
    'совпадающие элементы серые, удалённые красные, добавленные зелёные',
    () async {
      final a = await sample('a.png', <List<int>>[
        <int>[1, 1, 0, 0],
        <int>[0, 0, 0, 0],
      ]);
      final b = await sample('b.png', <List<int>>[
        <int>[0, 0, 1, 1],
        <int>[0, 0, 1, 0],
      ]);
      final out = File(p.join(sandbox.path, 'diff.png'));
      final result = await ImageDiff.compareFrames(a, b, out);
      expect(await out.exists(), isTrue);
      expect(result.totalPixels, 8);
      expect(result.removedPixels, 2);
      expect(result.addedPixels, 3);
      final decoded = img.decodePng(await out.readAsBytes())!;
      // (0,0) был только в A → красный (R > G).
      final removed = decoded.getPixel(0, 0);
      expect(removed.r, greaterThan(removed.g));
      // (2,0) есть только в B → зелёный (G > R).
      final added = decoded.getPixel(2, 0);
      expect(added.g, greaterThan(added.r));
      // (2,1) только в B → зелёный.
      expect(decoded.getPixel(2, 1).g, greaterThan(decoded.getPixel(2, 1).r));
      // (1,1) пусто в обоих → белый.
      final empty = decoded.getPixel(1, 1);
      expect(
        <int>[empty.r.toInt(), empty.g.toInt(), empty.b.toInt()],
        <int>[255, 255, 255],
      );
    },
  );

  test('одинаковые изображения не дают изменённых пикселей', () async {
    final a = await sample('same.png', <List<int>>[
      <int>[1, 0, 1],
      <int>[0, 1, 0],
    ]);
    final out = File(p.join(sandbox.path, 'same_diff.png'));
    final result = await ImageDiff.compareFrames(a, a, out);
    expect(result.removedPixels, 0);
    expect(result.addedPixels, 0);
    expect(result.changedFraction, 0);
  });

  test('ошибки: отсутствующий или повреждённый файл', () async {
    final out = File(p.join(sandbox.path, 'x.png'));
    final valid = await sample('valid.png', <List<int>>[
      <int>[1, 0],
      <int>[0, 1],
    ]);
    await expectLater(
      ImageDiff.compareFrames(
        File(p.join(sandbox.path, 'missing.png')),
        valid,
        out,
      ),
      throwsA(isA<EngineException>()),
    );
    final bad = File(p.join(sandbox.path, 'bad.png'))
      ..writeAsStringSync('not png');
    await expectLater(
      ImageDiff.compareFrames(bad, valid, out),
      throwsA(isA<EngineException>()),
    );
  });
}
