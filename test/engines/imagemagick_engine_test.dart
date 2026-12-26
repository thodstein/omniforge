import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/image/jpeg_exif_editor.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/image/imagemagick_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  final paths = SidecarPaths.locate();
  final magick = File(paths.executablePath('magick.exe'));
  final available = Platform.isWindows && magick.existsSync();

  group('ImageMagickEngine (реальный magick.exe)', () {
    late Directory sandbox;
    late ImageMagickEngine engine;
    const runner = ProcessRunner();

    Future<void> runMagick(List<String> args) async {
      final result = await runner.run(
        ProcessRequest(executable: magick.path, arguments: args),
      );
      expect(
        result.success,
        isTrue,
        reason: 'magick ${args.join(' ')}\n${result.stderr}',
      );
    }

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_im_test_');
      engine = ImageMagickEngine(paths: paths);
    });

    tearDown(() async {
      await engine.dispose();
      if (await sandbox.exists()) await sandbox.delete(recursive: true);
    });

    test('probe определяет ImageMagick 7', () async {
      final health = await engine.probe();
      expect(health.available, isTrue, reason: health.message);
      expect(health.version, matches(RegExp(r'^7\.')));
      expect(health.path, magick.path);
      expect(await engine.probe(), isA<EngineHealth>());
    }, skip: available ? false : 'ImageMagick не установлен');

    test('identify и конвертация в 50+ форматов (представительный набор 8 форматов)', () async {
      final source = File(p.join(sandbox.path, 'source.png'));
      await runMagick(<String>[
        '-size',
        '320x200',
        'gradient:#123456-#fedcba',
        source.path,
      ]);
      final info = await engine.identify(source);
      expect(info.format, 'PNG');
      expect(info.width, 320);
      expect(info.height, 200);
      expect(info.colorspace, isNotEmpty);

      for (final format in <String>[
        'jpg',
        'png',
        'webp',
        'avif',
        'tiff',
        'bmp',
        'gif',
        'jxl',
      ]) {
        final target = File(p.join(sandbox.path, 'out_$format.$format'));
        await engine.convert(
          source,
          target,
          maxWidth: 160,
          quality: 80,
          stripMetadata: true,
        );
        expect(await target.exists(), isTrue, reason: format);
        final converted = await engine.identify(target);
        expect(converted.width, lessThanOrEqualTo(160), reason: format);
        expect(converted.height, lessThanOrEqualTo(100), reason: format);
        expect(converted.hasGps, isFalse, reason: format);
        for (final key in converted.metadata.keys) {
          final lower = key.toLowerCase();
          expect(
            lower.startsWith('exif:') ||
                lower.startsWith('iptc:') ||
                lower == 'comment' ||
                (lower == 'profiles' &&
                    converted.metadata[key]!.toLowerCase().contains('exif')),
            isFalse,
            reason: '$format оставил метаданные $key',
          );
        }
      }
    }, skip: available ? false : 'ImageMagick не установлен');

    test('resize: fit, fill, pad, проценты, Lanczos; crop и rotate', () async {
      final source = File(p.join(sandbox.path, 'source.png'));
      await runMagick(<String>[
        '-size',
        '640x480',
        'gradient:#000000-#ffffff',
        source.path,
      ]);

      final fit = File(p.join(sandbox.path, 'fit.png'));
      await engine.resize(source, fit, width: 200, height: 100);
      final fitInfo = await engine.identify(fit);
      expect(fitInfo.width, 133);
      expect(fitInfo.height, 100);

      final fill = File(p.join(sandbox.path, 'fill.png'));
      await engine.resize(source, fill, width: 200, height: 100, mode: 'fill');
      final fillInfo = await engine.identify(fill);
      expect(fillInfo.width, 200);
      expect(fillInfo.height, 100);

      final pad = File(p.join(sandbox.path, 'pad.png'));
      await engine.resize(source, pad, width: 300, height: 300, mode: 'pad');
      final padInfo = await engine.identify(pad);
      expect(padInfo.width, 300);
      expect(padInfo.height, 300);

      final small = File(p.join(sandbox.path, 'small_fit.png'));
      await engine.resize(source, small, width: 100, height: 100);
      final smallInfo = await engine.identify(small);
      expect(smallInfo.width, lessThanOrEqualTo(100));
      final enlarged = File(p.join(sandbox.path, 'enlarged.png'));
      await engine.resize(
        small,
        enlarged,
        width: 200,
        height: 200,
        allowEnlarge: true,
      );
      final enlargedInfo = await engine.identify(enlarged);
      expect(enlargedInfo.width, greaterThan(smallInfo.width));

      final percent = File(p.join(sandbox.path, 'percent.png'));
      await engine.resize(source, percent, percent: 25);
      final percentInfo = await engine.identify(percent);
      expect(percentInfo.width, 160);
      expect(percentInfo.height, 120);

      final crop = File(p.join(sandbox.path, 'crop.png'));
      await engine.crop(source, crop, width: 100, height: 80, x: 10, y: 20);
      final cropInfo = await engine.identify(crop);
      expect(cropInfo.width, 100);
      expect(cropInfo.height, 80);

      final rotated = File(p.join(sandbox.path, 'rotated.png'));
      await engine.rotate(source, rotated, degrees: 90);
      final rotatedInfo = await engine.identify(rotated);
      expect(rotatedInfo.width, 480);
      expect(rotatedInfo.height, 640);

      await expectLater(
        engine.resize(source, fit, width: 100, mode: 'unsupported'),
        throwsA(isA<EngineException>()),
      );
      await expectLater(
        engine.resize(source, fit, width: 100, mode: 'pad'),
        throwsA(isA<EngineException>()),
      );
    }, skip: available ? false : 'ImageMagick не установлен');

    test(
      'сжатие до строгого лимита JPEG/WebP и ошибка недостижимого лимита',
      () async {
        final source = File(p.join(sandbox.path, 'noise.jpg'));
        await runMagick(<String>[
          '-size',
          '900x700',
          'plasma:fractal',
          '-quality',
          '98',
          source.path,
        ]);
        final original = await source.length();
        expect(original, greaterThan(100 * 1024));

        final jpegTarget = File(p.join(sandbox.path, 'jpeg_limit.jpg'));
        final jpeg = await engine.compressToSize(
          source,
          jpegTarget,
          maxBytes: 150 * 1024,
          format: 'jpg',
          onProgress: (fraction, stage) {
            expect(fraction, inInclusiveRange(0.0, 1.0));
            expect(stage, isNotEmpty);
          },
        );
        expect(jpeg.outputBytes, lessThanOrEqualTo(150 * 1024));
        expect(jpeg.outputBytes, greaterThan(10 * 1024));
        expect(await jpegTarget.length(), jpeg.outputBytes);
        expect(jpeg.width, lessThanOrEqualTo(900));
        expect(jpeg.quality, inInclusiveRange(1, 100));
        final jpegInfo = await engine.identify(jpegTarget);
        expect(jpegInfo.format, 'JPEG');
        expect(await source.length(), original);

        final webpTarget = File(p.join(sandbox.path, 'webp_limit.webp'));
        final webp = await engine.compressToSize(
          source,
          webpTarget,
          maxBytes: 80 * 1024,
          format: 'webp',
        );
        expect(webp.outputBytes, lessThanOrEqualTo(80 * 1024));
        expect(await webpTarget.length(), lessThanOrEqualTo(80 * 1024));
        expect((await engine.identify(webpTarget)).format, 'WEBP');

        final impossible = File(p.join(sandbox.path, 'impossible.jpg'));
        await expectLater(
          engine.compressToSize(
            source,
            impossible,
            maxBytes: 512,
            format: 'jpg',
          ),
          throwsA(isA<EngineException>()),
        );
        expect(await impossible.exists(), isFalse);
        final leftovers = sandbox
            .listSync()
            .map((entity) => p.basename(entity.path))
            .where((name) => name.contains('.try_') || name.contains('.best_'));
        expect(leftovers, isEmpty);
      },
      skip: available ? false : 'ImageMagick не установлен',
    );

    test('stitch, contactSheet, deskew и binarize', () async {
      final a = File(p.join(sandbox.path, 'a.png'));
      final b = File(p.join(sandbox.path, 'b.png'));
      await runMagick(<String>['-size', '120x80', 'xc:#3366cc', a.path]);
      await runMagick(<String>['-size', '100x60', 'xc:#cc6633', b.path]);

      final vertical = File(p.join(sandbox.path, 'v.png'));
      await engine.stitch(<File>[a, b], vertical);
      final verticalInfo = await engine.identify(vertical);
      expect(verticalInfo.width, 120);
      expect(verticalInfo.height, 140);

      final horizontal = File(p.join(sandbox.path, 'h.png'));
      await engine.stitch(<File>[a, b], horizontal, horizontal: true);
      final horizontalInfo = await engine.identify(horizontal);
      expect(horizontalInfo.width, 220);
      expect(horizontalInfo.height, 80);

      final sheet = File(p.join(sandbox.path, 'sheet.png'));
      await engine.contactSheet(<File>[a, b], sheet, columns: 2, tileSize: 100);
      final sheetInfo = await engine.identify(sheet);
      expect(sheetInfo.width, greaterThan(200));
      expect(sheetInfo.height, lessThan(300));

      final textImage = File(p.join(sandbox.path, 'text.png'));
      final font = File(r'C:\Windows\Fonts\arial.ttf');
      final fontArgs = font.existsSync()
          ? <String>['-font', font.path]
          : const <String>[];
      await runMagick(<String>[
        '-size',
        '600x400',
        'xc:white',
        ...fontArgs,
        '-fill',
        'black',
        '-pointsize',
        '28',
        '-annotate',
        '+80+120',
        'OmniForge scan line one',
        '-annotate',
        '+80+180',
        'OmniForge scan line two',
        textImage.path,
      ]);
      final deskewed = File(p.join(sandbox.path, 'deskewed.png'));
      await engine.deskew(textImage, deskewed);
      expect(await deskewed.exists(), isTrue);
      expect((await engine.identify(deskewed)).format, 'PNG');

      final bw = File(p.join(sandbox.path, 'bw.png'));
      await engine.binarize(textImage, bw);
      final bwInfo = await engine.identify(bw);
      expect(bwInfo.format, 'PNG');
      expect(bwInfo.colorspace.toLowerCase(), contains('gray'));
    }, skip: available ? false : 'ImageMagick не установлен');

    test(
      'метаданные: чтение EXIF/GPS, редактирование, полное удаление',
      () async {
        final fixture = File(p.join('test', 'fixtures', 'exif_rich.jpg'));
        final source = File(p.join(sandbox.path, 'rich.jpg'));
        await fixture.copy(source.path);

        final before = await engine.identify(source);
        expect(before.hasGps, isTrue);
        expect(before.metadata['exif:Artist'], 'Malik Mukhametzyanov');
        expect(
          before.hasGps
              ? before.metadata.keys.any((k) => k.contains('GPSLatitude'))
              : false,
          isTrue,
        );

        final edited = File(p.join(sandbox.path, 'edited.jpg'));
        await engine.updateMetadata(
          source,
          edited,
          request: const ExifEditRequest(
            imageDescription: 'Новое описание',
            artist: 'Иван Иванов',
            copyright: '',
            software: 'OmniForge',
            dateTime: '2026:12:26 10:30:00',
            latitude: 55.7558,
            longitude: 37.6173,
          ),
        );
        final editedInfo = await engine.identify(edited);
        expect(editedInfo.format, 'JPEG');
        expect(editedInfo.width, before.width);
        expect(editedInfo.height, before.height);
        expect(editedInfo.hasGps, isTrue);
        expect(editedInfo.metadata['exif:Artist'], 'Иван Иванов');
        expect(editedInfo.metadata['exif:ImageDescription'], 'Новое описание');
        expect(editedInfo.metadata['exif:Software'], 'OmniForge');
        expect(editedInfo.metadata['exif:DateTime'], '2026:12:26 10:30:00');
        expect(editedInfo.metadata.containsKey('exif:Copyright'), isFalse);
        final gps = parseExifGpsFromMetadata(editedInfo.metadata);
        expect(gps.latitude, closeTo(55.7558, 1e-3));
        expect(gps.longitude, closeTo(37.6173, 1e-3));

        final noGps = File(p.join(sandbox.path, 'no_gps.jpg'));
        await engine.updateMetadata(
          edited,
          noGps,
          request: const ExifEditRequest(removeGps: true),
        );
        final noGpsInfo = await engine.identify(noGps);
        expect(noGpsInfo.hasGps, isFalse);
        expect(noGpsInfo.metadata['exif:Artist'], 'Иван Иванов');

        final clean = File(p.join(sandbox.path, 'clean.jpg'));
        await engine.stripMetadata(source, clean);
        final cleanInfo = await engine.identify(clean);
        expect(cleanInfo.metadata, isEmpty);
        expect(cleanInfo.hasGps, isFalse);
        expect(cleanInfo.format, 'JPEG');
        expect(cleanInfo.width, before.width);
      },
      skip: available ? false : 'ImageMagick не установлен',
    );
  });
}
