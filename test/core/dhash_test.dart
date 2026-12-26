import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/dedup/dhash.dart';
import 'package:omniforge/core/dedup/duplicate_finder.dart';

img.Image _horizontalGradient({
  required int width,
  required int height,
  required bool ascending,
  int channels = 3,
}) {
  final image = img.Image(width: width, height: height, numChannels: channels);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final ratio = x / (width - 1);
      final value = ((ascending ? ratio : 1 - ratio) * 255).round();
      image.setPixelRgb(x, y, value, value, value);
    }
  }
  return image;
}

img.Image _checkerboard9x8() {
  final image = img.Image(
    width: DHash.width,
    height: DHash.height,
    numChannels: 4,
  );
  for (var y = 0; y < DHash.height; y++) {
    for (var x = 0; x < DHash.width; x++) {
      final value = x.isEven ? 255 : 0;
      image.setPixelRgba(x, y, value, value, value, 255);
    }
  }
  return image;
}

void main() {
  group('DHash.fromGrayscale: порядок битов', () {
    test('возрастающие строки → все нули, убывающие → все единицы', () {
      final ascending = <int>[
        for (var y = 0; y < DHash.height; y++)
          for (var x = 0; x < DHash.width; x++) x,
      ];
      final descending = <int>[
        for (var y = 0; y < DHash.height; y++)
          for (var x = 0; x < DHash.width; x++) DHash.width - 1 - x,
      ];
      expect(DHash.fromGrayscale(ascending), 0);
      expect(DHash.toHex(DHash.fromGrayscale(ascending)), '0000000000000000');
      expect(DHash.fromGrayscale(descending), -1);
      expect(DHash.toHex(DHash.fromGrayscale(descending)), 'ffffffffffffffff');
    });

    test(
      'первая пара (y=0,x=0) — старший бит, последняя (y=7,x=7) — младший',
      () {
        final firstBit = List<int>.filled(DHash.pixelCount, 0);
        firstBit[0] = 255;
        expect(DHash.toHex(DHash.fromGrayscale(firstBit)), '8000000000000000');

        final lastBit = List<int>.filled(DHash.pixelCount, 0);
        lastBit[DHash.pixelCount - 2] = 255;
        expect(DHash.toHex(DHash.fromGrayscale(lastBit)), '0000000000000001');
      },
    );

    test('неверное количество пикселей отклоняется', () {
      expect(
        () => DHash.fromGrayscale(<int>[1, 2, 3]),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('DHash.compute: изображения', () {
    test(
      'RGB, RGBA и grayscale дают одинаковый хэш на одинаковой картинке',
      () {
        final rgb = DHash.compute(
          _horizontalGradient(width: 9, height: 8, ascending: true),
        );
        final rgba = DHash.compute(
          _horizontalGradient(
            width: 9,
            height: 8,
            ascending: true,
            channels: 4,
          ),
        );
        final gray = DHash.compute(
          _horizontalGradient(
            width: 9,
            height: 8,
            ascending: true,
            channels: 1,
          ),
        );
        expect(rgb, 0);
        expect(rgba, rgb);
        expect(gray, rgb);

        final descending = DHash.compute(
          _horizontalGradient(width: 9, height: 8, ascending: false),
        );
        expect(descending, -1);
        expect(descending, DHash.fromHex('ffffffffffffffff'));
      },
    );

    test('крупное изображение масштабируется к 9×8 усреднением', () {
      final small = DHash.compute(
        _horizontalGradient(width: 9, height: 8, ascending: true),
      );
      final large = DHash.compute(
        _horizontalGradient(width: 900, height: 800, ascending: true),
      );
      expect(large, small);
      expect(
        DHash.compute(
          _horizontalGradient(width: 450, height: 400, ascending: false),
        ),
        -1,
      );
    });

    test('шахматная сетка 9×8 даёт 0xAAAAAAAAAAAAAAAA', () {
      final hash = DHash.compute(_checkerboard9x8());
      expect(DHash.toHex(hash), 'aaaaaaaaaaaaaaaa');
      expect(
        DHash.hammingDistance(hash, 0),
        32,
        reason: 'в каждой из 8 строк 4 единичных бита из 8',
      );
    });

    test('разные изображения различаются, одинаковые совпадают', () {
      final gradient = _horizontalGradient(
        width: 90,
        height: 80,
        ascending: true,
      );
      final copy = _horizontalGradient(width: 90, height: 80, ascending: true);
      final checker = _checkerboard9x8();
      final gradientHash = DHash.compute(gradient);
      final copyHash = DHash.compute(copy);
      final checkerHash = DHash.compute(checker);
      expect(gradientHash, copyHash);
      expect(DHash.hammingDistance(gradientHash, checkerHash), greaterThan(0));
    });

    test('пустое изображение отклоняется', () {
      final empty = img.Image(width: 0, height: 0);
      expect(() => DHash.compute(empty), throwsA(isA<ArgumentError>()));
    });
  });

  group('DHash.hammingDistance и hex', () {
    test('0/64 и симметрия без знаковых сюрпризов', () {
      expect(DHash.hammingDistance(0, 0), 0);
      expect(DHash.hammingDistance(-1, -1), 0);
      expect(DHash.hammingDistance(42, 42), 0);
      expect(DHash.hammingDistance(0, -1), 64);
      expect(DHash.hammingDistance(-1, 0), 64);
      expect(DHash.hammingDistance(0, 1 << 63), 1);
      expect(DHash.hammingDistance(0xFFFFFFFF, 0), 32);
      expect(
        DHash.hammingDistance(0x00000000FFFFFFFF, -0x100000000),
        64,
        reason: 'младшие 32 бита против старших 32 бит',
      );
      final mixed = DHash.fromHex('0f0f0f0f0f0f0f0f');
      expect(DHash.hammingDistance(mixed, 0), 32);
      expect(
        DHash.hammingDistance(mixed, DHash.fromHex('f0f0f0f0f0f0f0f0')),
        64,
      );
    });

    test('toHex/fromHex: 16 hex-символов, туда и обратно', () {
      expect(DHash.toHex(0), '0000000000000000');
      expect(DHash.toHex(1), '0000000000000001');
      expect(DHash.toHex(-1), 'ffffffffffffffff');
      expect(DHash.toHex(1 << 63), '8000000000000000');

      const samples = <int>[
        0,
        1,
        -1,
        -9223372036854775808,
        9223372036854775807,
      ];
      for (final value in samples) {
        final hex = DHash.toHex(value);
        expect(hex.length, 16);
        expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(hex), isTrue);
        expect(DHash.fromHex(hex), value);
        expect(DHash.fromHex(hex.toUpperCase()), value);
      }
      expect(DHash.fromHex(' 8000000000000000 '), 1 << 63);

      expect(() => DHash.fromHex('123'), throwsFormatException);
      expect(() => DHash.fromHex('zzzzzzzzzzzzzzzz'), throwsFormatException);
    });
  });

  group('DHash.areAspectCompatible', () {
    test('допуск 8% от большего соотношения', () {
      expect(DHash.areAspectCompatible(1.0, 1.0), isTrue);
      expect(DHash.areAspectCompatible(1.0, 1.08), isTrue);
      expect(DHash.areAspectCompatible(1.0, 1.09), isFalse);
      expect(DHash.areAspectCompatible(2.0, 2.16), isTrue);
      expect(DHash.areAspectCompatible(2.0, 1.5), isFalse);
      expect(DHash.areAspectCompatible(0, 5.0), isTrue);
      expect(DHash.areAspectCompatible(5.0, -1), isTrue);
    });
  });

  group('DHash.clusterEntries', () {
    DHashEntry entry(String path, int hash, {double aspect = 1.0}) =>
        DHashEntry(path: path, hash: hash, aspectRatio: aspect);

    test('одиночные записи не включаются в результат', () {
      expect(DHash.clusterEntries(const <DHashEntry>[]), isEmpty);
      expect(
        DHash.clusterEntries(<DHashEntry>[entry('a', 0), entry('b', -1)]),
        isEmpty,
      );
    });

    test(
      'одинаковые хэши группируются, расстояние чувствительности учитывается',
      () {
        final sixBits = DHash.fromHex('000000000000003f');
        expect(DHash.hammingDistance(0, sixBits), 6);
        final clusters = DHash.clusterEntries(<DHashEntry>[
          entry('a', 0),
          entry('b', sixBits),
          entry('c', 0),
          entry('d', -1),
        ]);
        expect(clusters.length, 1);
        expect(clusters.single.map((e) => e.path), <String>['a', 'b', 'c']);

        expect(
          DHash.clusterEntries(<DHashEntry>[
            entry('a', 0),
            entry('b', sixBits),
          ], sensitivity: 5),
          isEmpty,
        );
        expect(
          DHash.clusterEntries(<DHashEntry>[
            entry('a', 0),
            entry('b', sixBits),
          ], sensitivity: 6).single.map((e) => e.path),
          <String>['a', 'b'],
        );
      },
    );

    test('полная связность: транзитивный «мост» не склеивает кластеры', () {
      // a↔b = 6 бит, b↔c = 6 бит, a↔c = 12 бит > 6.
      final c = entry('c', DHash.fromHex('0000000000000fff'));
      final clusters = DHash.clusterEntries(<DHashEntry>[
        entry('a', 0),
        entry('b', DHash.fromHex('000000000000003f')),
        c,
      ]);
      expect(clusters.length, 1);
      expect(clusters.single.map((e) => e.path), <String>['a', 'b']);
    });

    test('несовместимое соотношение сторон разводит по разным кластерам', () {
      final clusters = DHash.clusterEntries(<DHashEntry>[
        entry('sq1', 0, aspect: 1.0),
        entry('wide1', 0, aspect: 2.0),
        entry('sq2', 0, aspect: 1.0),
        entry('wide2', 0, aspect: 2.0),
      ]);
      expect(clusters.length, 2);
      expect(clusters[0].map((e) => e.path), <String>['sq1', 'sq2']);
      expect(clusters[1].map((e) => e.path), <String>['wide1', 'wide2']);
    });

    test('чувствительность ограничивается диапазоном 0..16', () {
      final bits16 = DHash.fromHex('000000000000ffff');
      final bits17 = DHash.fromHex('000000000001ffff');
      expect(DHash.hammingDistance(0, bits16), 16);
      expect(DHash.hammingDistance(0, bits17), 17);

      expect(DHash.normalizeSensitivity(-5), DHash.minSensitivity);
      expect(DHash.normalizeSensitivity(99), DHash.maxSensitivity);

      expect(
        DHash.clusterEntries(<DHashEntry>[entry('a', 0), entry('b', bits16)]),
        isEmpty,
        reason: 'при defaultSensitivity = 6 расстояние 16 слишком велико',
      );
      expect(
        DHash.clusterEntries(<DHashEntry>[
          entry('a', 0),
          entry('b', bits16),
        ], sensitivity: 99).single.length,
        2,
      );
      expect(
        DHash.clusterEntries(<DHashEntry>[
          entry('a', 0),
          entry('b', bits17),
        ], sensitivity: 99),
        isEmpty,
      );
      expect(
        DHash.clusterEntries(<DHashEntry>[
          entry('a', 0),
          entry('b', 1),
        ], sensitivity: -3),
        isEmpty,
      );
      expect(
        DHash.clusterEntries(<DHashEntry>[
          entry('a', 0),
          entry('b', 0),
        ], sensitivity: -3).single.length,
        2,
      );
    });

    test('неизвестное соотношение сторон (0) не мешает кластеризации', () {
      final clusters = DHash.clusterEntries(<DHashEntry>[
        entry('a', 0, aspect: 0),
        entry('b', 0, aspect: 1.5),
      ]);
      expect(clusters.single.map((e) => e.path), <String>['a', 'b']);
    });
  });

  group('DuplicateFinder', () {
    test('entryFromImage и findSimilarGroups', () {
      final imageA = _horizontalGradient(
        width: 90,
        height: 45,
        ascending: true,
      );
      final imageB = _horizontalGradient(
        width: 180,
        height: 90,
        ascending: true,
      );
      final imageC = _checkerboard9x8();
      final a = DuplicateFinder.entryFromImage(path: 'a.png', image: imageA);
      final b = DuplicateFinder.entryFromImage(path: 'b.png', image: imageB);
      expect(a.hash, b.hash);
      expect(a.aspectRatio, closeTo(2.0, 0.0001));
      expect(b.aspectRatio, closeTo(2.0, 0.0001));

      final finder = DuplicateFinder();
      final groups = finder.findSimilarGroups(<DHashEntry>[
        a,
        b,
        DuplicateFinder.entryFromImage(path: 'c.png', image: imageC),
      ]);
      expect(groups.length, 1);
      expect(groups.single.map((e) => e.path), <String>['a.png', 'b.png']);
    });

    test('aspectRatioOf возвращает 0 для некорректных размеров', () {
      expect(DuplicateFinder.aspectRatioOf(1600, 900), closeTo(1.7778, 0.001));
      expect(DuplicateFinder.aspectRatioOf(0, 900), 0);
      expect(DuplicateFinder.aspectRatioOf(1600, 0), 0);
    });
  });
}
