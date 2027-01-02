import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/svg_vectorizer.dart';
import 'package:omniforge/core/python/python_sidecar.dart';
import 'package:path/path.dart' as p;

Uint8List _shapePng() {
  final image = img.Image(width: 80, height: 80, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  for (var y = 10; y < 40; y++) {
    for (var x = 10; x < 40; x++) {
      image.setPixelRgb(x, y, 255, 0, 0);
    }
  }
  for (var y = 0; y < 80; y++) {
    for (var x = 0; x < 80; x++) {
      final dx = x - 55;
      final dy = y - 55;
      if (dx * dx + dy * dy <= 15 * 15) {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _ringPng() {
  final image = img.Image(width: 80, height: 80, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  for (var y = 10; y < 70; y++) {
    for (var x = 10; x < 70; x++) {
      final inHole = x >= 25 && x < 55 && y >= 25 && y < 55;
      if (!inHole) image.setPixelRgb(x, y, 255, 0, 0);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Set<String> _fills(String svg) {
  final regex = RegExp(r'fill="(#[0-9a-fA-F]{6})"');
  return regex.allMatches(svg).map((match) => match.group(1)!).toSet();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory workDir;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_svg_test_');
    workDir = Directory(p.join(sandbox.path, 'work'))
      ..createSync(recursive: true);
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('SvgVectorizer', () {
    test('валидация параметров и недоступный движок', () async {
      final unavailable = SvgVectorizer(
        sidecar: PythonSidecar(
          executableOverride: 'omniforge-missing-interpreter-xyz',
        ),
      );
      final bytes = _shapePng();
      await expectLater(
        unavailable.vectorizeBytes(Uint8List(0)),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        unavailable.vectorizeBytes(bytes, colors: 1),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        unavailable.vectorizeBytes(bytes, colors: 33),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        unavailable.vectorizeBytes(bytes, tolerance: -0.1),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        unavailable.vectorizeBytes(bytes, tolerance: 10.5),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        unavailable.vectorizeBytes(Uint8List(20 * 1024 * 1024 + 1)),
        throwsA(isA<ArgumentError>()),
      );
      expect(await unavailable.isAvailable(workDir: workDir), isFalse);
      await expectLater(
        unavailable.vectorizeBytes(bytes, workDir: workDir),
        throwsA(isA<SvgVectorizerUnavailable>()),
      );
    });

    test('векторизация фигур: SVG, контуры, палитра ≤ заданной', () async {
      final vectorizer = SvgVectorizer();
      if (!await vectorizer.isAvailable(workDir: workDir)) {
        markTestSkipped('Движок векторизации (OpenCV/NumPy) недоступен');
        return;
      }
      final result = await vectorizer.vectorize(
        _shapePng(),
        colors: 4,
        tolerance: 1.0,
        workDir: workDir,
      );
      expect(result.width, 80);
      expect(result.height, 80);
      expect(result.requestedColors, 4);
      expect(result.usedColors, inInclusiveRange(2, 4));
      expect(result.paths, greaterThanOrEqualTo(2));
      expect(result.bytes, result.svg.length);
      final svg = utf8.decode(result.svg);
      expect(svg, startsWith('<svg'));
      expect(svg, contains('<path'));
      expect(svg, contains('fill-rule="evenodd"'));
      expect(svg, contains('<rect'));
      expect(svg, contains('fill="#ff0000"'));
      expect(svg, contains('fill="#0000ff"'));
      final fills = _fills(svg);
      expect(fills.length, lessThanOrEqualTo(4));
      expect(fills, contains('#ff0000'));
      expect(fills, contains('#0000ff'));
      expect(fills, contains('#ffffff'));
      expect(workDir.listSync(), isEmpty);

      final plain = utf8.decode(
        await vectorizer.vectorizeBytes(_shapePng(), colors: 4),
      );
      expect(plain, contains('<svg'));
      expect(plain, contains('<path'));
    });

    test('прозрачный фон: без фонового прямоугольника', () async {
      final vectorizer = SvgVectorizer();
      if (!await vectorizer.isAvailable(workDir: workDir)) {
        markTestSkipped('Движок векторизации (OpenCV/NumPy) недоступен');
        return;
      }
      final result = await vectorizer.vectorize(
        _shapePng(),
        colors: 4,
        tolerance: 1.0,
        transparentBackground: true,
        workDir: workDir,
      );
      final svg = utf8.decode(result.svg);
      expect(svg, startsWith('<svg'));
      expect(svg, contains('<path'));
      expect(svg, isNot(contains('<rect')));
      expect(svg, contains('fill="#ff0000"'));
      expect(result.transparentBackground, isTrue);
    });

    test('дырка в контуре: несколько подпутей и fill-rule evenodd', () async {
      final vectorizer = SvgVectorizer();
      if (!await vectorizer.isAvailable(workDir: workDir)) {
        markTestSkipped('Движок векторизации (OpenCV/NumPy) недоступен');
        return;
      }
      final result = await vectorizer.vectorize(
        _ringPng(),
        colors: 2,
        tolerance: 1.0,
        workDir: workDir,
      );
      final svg = utf8.decode(result.svg);
      expect(result.paths, 1);
      expect(svg, contains('<rect'));
      expect(svg, contains('fill-rule="evenodd"'));
      expect(svg, contains('fill="#ff0000"'));
      expect('M'.allMatches(svg).length, greaterThanOrEqualTo(2));
      expect(workDir.listSync(), isEmpty);
    });
  });
}
