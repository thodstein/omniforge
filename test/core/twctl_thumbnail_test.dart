import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/thumbs/thumbnail_service.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/integration/cli/twctl.dart';
import 'package:path/path.dart' as p;

Uint8List _sampleImageBytes(int width, int height, {bool jpeg = false}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(30, 120, 200));
  img.fillRect(
    image,
    x1: width ~/ 4,
    y1: height ~/ 4,
    x2: width * 3 ~/ 4,
    y2: height * 3 ~/ 4,
    color: img.ColorRgb8(240, 200, 40),
  );
  return jpeg ? img.encodeJpg(image, quality: 92) : img.encodePng(image);
}

void main() {
  group('fitThumbnailDimensions', () {
    test('вписывает альбомные, портретные и квадратные изображения', () {
      expect(fitThumbnailDimensions(400, 200, 256), (width: 256, height: 128));
      expect(fitThumbnailDimensions(200, 400, 256), (width: 128, height: 256));
      expect(fitThumbnailDimensions(500, 500, 256), (width: 256, height: 256));
      expect(fitThumbnailDimensions(1, 1000, 256), (width: 1, height: 256));
    });

    test('не увеличивает маленькие изображения', () {
      expect(fitThumbnailDimensions(100, 80, 256), (width: 100, height: 80));
      expect(fitThumbnailDimensions(256, 128, 256), (width: 256, height: 128));
    });

    test('отклоняет некорректные размеры', () {
      expect(
        () => fitThumbnailDimensions(0, 10, 256),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => fitThumbnailDimensions(10, 10, 0),
        throwsA(isA<ThumbnailException>()),
      );
    });
  });

  group('normalizeThumbnailFormat / classifyThumbnailSource', () {
    test('принимает png/webp и отклоняет остальные', () {
      expect(normalizeThumbnailFormat(' PNG '), 'png');
      expect(normalizeThumbnailFormat('.webp'), 'webp');
      expect(
        () => normalizeThumbnailFormat('jpg'),
        throwsA(isA<ThumbnailException>()),
      );
    });

    test('классифицирует расширения источников', () {
      expect(classifyThumbnailSource('a/b/photo.JPG'), ThumbnailKind.image);
      expect(classifyThumbnailSource('doc.pdf'), ThumbnailKind.pdf);
      expect(classifyThumbnailSource('clip.mp4'), ThumbnailKind.video);
      expect(classifyThumbnailSource('report.docx'), ThumbnailKind.office);
      expect(classifyThumbnailSource('archive.bin'), ThumbnailKind.unknown);
      expect(classifyThumbnailSource('noext'), ThumbnailKind.unknown);
    });
  });

  group('encodeImageThumbnail / inspectImageBytes', () {
    test('PNG: уменьшает с сохранением пропорций', () {
      final source = _sampleImageBytes(500, 250);
      final thumbnail = encodeImageThumbnail(source, size: 128, format: 'png');
      expect(thumbnail.format, 'png');
      expect(thumbnail.width, 128);
      expect(thumbnail.height, 64);
      expect(thumbnail.sourceWidth, 500);
      expect(thumbnail.sourceHeight, 250);
      final decoded = img.decodeImage(thumbnail.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 128);
      expect(decoded.height, 64);
      expect(img.findFormatForData(thumbnail.bytes), img.ImageFormat.png);
    });

    test('WebP: кодирует в webp и вписывает портрет', () {
      final source = _sampleImageBytes(300, 600, jpeg: true);
      final thumbnail = encodeImageThumbnail(source, size: 200, format: 'webp');
      expect(thumbnail.format, 'webp');
      expect(thumbnail.width, 100);
      expect(thumbnail.height, 200);
      expect(img.findFormatForData(thumbnail.bytes), img.ImageFormat.webp);
      final decoded = img.decodeImage(thumbnail.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 100);
      expect(decoded.height, 200);
    });

    test('маленькое изображение не увеличивается', () {
      final source = _sampleImageBytes(80, 40);
      final thumbnail = encodeImageThumbnail(source, size: 256, format: 'png');
      expect(thumbnail.width, 80);
      expect(thumbnail.height, 40);
    });

    test('отклоняет недопустимый размер, формат и битые данные', () {
      final source = _sampleImageBytes(10, 10);
      expect(
        () => encodeImageThumbnail(source, size: 8, format: 'png'),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => encodeImageThumbnail(source, size: 2048, format: 'png'),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => encodeImageThumbnail(source, size: 64, format: 'gif'),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => encodeImageThumbnail(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          size: 64,
          format: 'png',
        ),
        throwsA(isA<ThumbnailException>()),
      );
    });

    test('inspectImageBytes возвращает формат и размеры', () {
      final pngInfo = inspectImageBytes(_sampleImageBytes(320, 200));
      expect(pngInfo.format, 'png');
      expect(pngInfo.width, 320);
      expect(pngInfo.height, 200);
      final jpgInfo = inspectImageBytes(_sampleImageBytes(120, 90, jpeg: true));
      expect(jpgInfo.format, 'jpg');
      expect(jpgInfo.width, 120);
      expect(jpgInfo.height, 90);
    });
  });

  group('parseFfprobeInfo / parseMutoolPageCount', () {
    test('разбирает JSON ffprobe', () {
      final info = parseFfprobeInfo(
        '{"streams":[{"width":1920,"height":1080}],"format":{"duration":"12.5"}}',
      );
      expect(info.width, 1920);
      expect(info.height, 1080);
      expect(info.durationSeconds, 12.5);
    });

    test('ffprobe: ошибки структуры и отсутствие видеодорожки', () {
      expect(
        () => parseFfprobeInfo('not json'),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => parseFfprobeInfo('{"streams":[]}'),
        throwsA(isA<ThumbnailException>()),
      );
      expect(
        () => parseFfprobeInfo('{"streams":[{"width":0}]}'),
        throwsA(isA<ThumbnailException>()),
      );
    });

    test('считает страницы из вывода mutool info', () {
      expect(parseMutoolPageCount('PDF-1.7\nPages: 6\n'), 6);
      expect(parseMutoolPageCount('нет страниц'), isNull);
    });
  });

  group('parseTwctlArgs', () {
    test('help/version', () {
      expect(parseTwctlArgs(<String>['--help']), isA<TwctlHelpCommand>());
      expect(parseTwctlArgs(<String>['-h']), isA<TwctlHelpCommand>());
      expect(parseTwctlArgs(<String>['--version']), isA<TwctlVersionCommand>());
      expect(parseTwctlArgs(<String>['version']), isA<TwctlVersionCommand>());
    });

    test('thumbs разбирает значения и формы =', () {
      final command = parseTwctlArgs(<String>[
        'thumbs',
        'a.png',
        'b.pdf',
        '--out',
        'out dir',
        '--size=128',
        '--format',
        'WEBP',
      ]) as TwctlThumbsCommand;
      expect(command.files, <String>['a.png', 'b.pdf']);
      expect(command.outDir, 'out dir');
      expect(command.size, 128);
      expect(command.format, 'webp');

      final defaults = parseTwctlArgs(<String>[
        'thumbs',
        '--out=out',
        '--',
        '--weird.png',
      ]) as TwctlThumbsCommand;
      expect(defaults.size, twctlDefaultThumbnailSize);
      expect(defaults.format, 'png');
      expect(defaults.files, <String>['--weird.png']);
    });

    test('info разбирает файлы', () {
      final command = parseTwctlArgs(<String>[
        'info',
        '--',
        'a.pdf',
        '-b.png',
      ]) as TwctlInfoCommand;
      expect(command.files, <String>['a.pdf', '-b.png']);
    });

    test('ошибки аргументов — FormatException', () {
      expect(() => parseTwctlArgs(<String>[]), throwsA(isA<FormatException>()));
      expect(
        () => parseTwctlArgs(<String>['unknown']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>['thumbs', 'a.png']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>['thumbs', '--out', 'out']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>['thumbs', 'a.png', '--out']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>[
          'thumbs',
          'a.png',
          '--out',
          'out',
          '--size',
          'abc',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>[
          'thumbs',
          'a.png',
          '--out',
          'out',
          '--size',
          '4',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>[
          'thumbs',
          'a.png',
          '--out',
          'out',
          '--format',
          'jpg',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>[
          'thumbs',
          'a.png',
          '--out',
          'out',
          '--bogus',
        ]),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>['info']),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseTwctlArgs(<String>['info', '--json', 'a.png']),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('runTwctl', () {
    late Directory sandbox;
    late SidecarPaths noEngines;

    setUp(() {
      sandbox = Directory.systemTemp.createTempSync('twctl_test_');
      final emptyEngines = Directory(p.join(sandbox.path, 'empty_engines'))
        ..createSync(recursive: true);
      final emptyModels = Directory(p.join(sandbox.path, 'empty_models'))
        ..createSync(recursive: true);
      noEngines = SidecarPaths(
        enginesDir: emptyEngines,
        modelsDir: emptyModels,
      );
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    Future<({int code, String out, String err})> run(
      List<String> args, {
      SidecarPaths? paths,
    }) async {
      final stdoutBuffer = StringBuffer();
      final stderrBuffer = StringBuffer();
      final code = await runTwctl(
        args,
        stdout: stdoutBuffer,
        stderr: stderrBuffer,
        sidecarPaths: paths ?? noEngines,
      );
      return (
        code: code,
        out: stdoutBuffer.toString(),
        err: stderrBuffer.toString(),
      );
    }

    test('--version и --help возвращают 0', () async {
      final version = await run(<String>['--version']);
      expect(version.code, TwctlExitCode.ok);
      expect(version.out, contains('twctl $twctlVersion'));
      final help = await run(<String>['--help']);
      expect(help.code, TwctlExitCode.ok);
      expect(help.out, contains('twctl thumbs'));
      expect(help.out, contains('--format'));
    });

    test('неверные аргументы возвращают код 2', () async {
      final result = await run(<String>['thumbs', 'file.png']);
      expect(result.code, TwctlExitCode.usage);
      expect(result.err, contains('--out'));
    });

    test('info изображения: формат, размер и размеры', () async {
      final file = File(p.join(sandbox.path, 'photo.png'));
      file.writeAsBytesSync(_sampleImageBytes(320, 200));
      final result = await run(<String>['info', file.path]);
      expect(result.code, TwctlExitCode.ok, reason: result.err);
      expect(result.out, contains('Файл: ${file.path}'));
      expect(result.out, contains('Тип: изображение (png)'));
      expect(result.out, contains('Размеры: 320×200'));
      expect(result.out, contains('Размер:'));
    });

    test(
      'info отсутствующего файла возвращает 1 и пишет понятную ошибку',
      () async {
        final missing = p.join(sandbox.path, 'nope.png');
        final result = await run(<String>['info', missing]);
        expect(result.code, TwctlExitCode.failure);
        expect(result.err, contains('nope.png'));
        expect(result.err, contains('не найден'));
      },
    );

    test('thumbs изображения в PNG и WebP', () async {
      final dir = Directory(p.join(sandbox.path, 'inputs'))..createSync();
      final png = File(p.join(dir.path, 'photo.png'))
        ..writeAsBytesSync(_sampleImageBytes(400, 200));
      final outDir = p.join(sandbox.path, 'thumbs_out');
      final pngResult = await run(<String>[
        'thumbs',
        png.path,
        '--out',
        outDir,
        '--size',
        '100',
      ]);
      expect(pngResult.code, TwctlExitCode.ok, reason: pngResult.err);
      expect(pngResult.out, contains('OK photo.png'));
      final pngThumb = File(p.join(outDir, 'photo.png'));
      expect(pngThumb.existsSync(), isTrue);
      final decodedPng = img.decodeImage(pngThumb.readAsBytesSync());
      expect(decodedPng, isNotNull);
      expect(decodedPng!.width, 100);
      expect(decodedPng.height, 50);

      final webpOut = p.join(sandbox.path, 'thumbs_webp');
      final webpResult = await run(<String>[
        'thumbs',
        png.path,
        '--out',
        webpOut,
        '--size',
        '64',
        '--format',
        'webp',
      ]);
      expect(webpResult.code, TwctlExitCode.ok, reason: webpResult.err);
      final webpThumb = File(p.join(webpOut, 'photo.webp'));
      expect(webpThumb.existsSync(), isTrue);
      expect(
        img.findFormatForData(webpThumb.readAsBytesSync()),
        img.ImageFormat.webp,
      );
    });

    test(
      'thumbs: одинаковые имена файлов не перезаписывают друг друга',
      () async {
        final dirA = Directory(p.join(sandbox.path, 'a'))..createSync();
        final dirB = Directory(p.join(sandbox.path, 'b'))..createSync();
        final first = File(p.join(dirA.path, 'same.png'))
          ..writeAsBytesSync(_sampleImageBytes(120, 80));
        final second = File(p.join(dirB.path, 'same.png'))
          ..writeAsBytesSync(_sampleImageBytes(80, 120));
        final outDir = p.join(sandbox.path, 'dupes_out');
        final result = await run(<String>[
          'thumbs',
          first.path,
          second.path,
          '--out',
          outDir,
          '--size',
          '64',
        ]);
        expect(result.code, TwctlExitCode.ok, reason: result.err);
        expect(File(p.join(outDir, 'same.png')).existsSync(), isTrue);
        expect(File(p.join(outDir, 'same-2.png')).existsSync(), isTrue);
      },
    );

    test('офисные документы пропускаются с сообщением', () async {
      final dir = Directory(p.join(sandbox.path, 'office'))..createSync();
      final docx = File(p.join(dir.path, 'report.docx'))
        ..writeAsStringSync('not a real docx');
      final image = File(p.join(dir.path, 'pic.png'))
        ..writeAsBytesSync(_sampleImageBytes(64, 64));
      final outDir = p.join(sandbox.path, 'office_out');
      final result = await run(<String>[
        'thumbs',
        image.path,
        docx.path,
        '--out',
        outDir,
      ]);
      expect(result.code, TwctlExitCode.ok, reason: result.err);
      expect(result.out, contains('ПРОПУСК report.docx'));
      expect(result.out, contains('создано 1, пропущено 1, ошибок 0'));

      final onlyDocx = await run(<String>[
        'thumbs',
        docx.path,
        '--out',
        p.join(sandbox.path, 'office_out2'),
      ]);
      expect(onlyDocx.code, TwctlExitCode.failure);
      expect(onlyDocx.out, contains('ПРОПУСК report.docx'));
      expect(onlyDocx.err, contains('Не удалось создать ни одной миниатюры'));
    });

    test('PDF без mutool выдаёт понятную ошибку и код 1', () async {
      final pdf = File(p.join(sandbox.path, 'doc.pdf'))
        ..writeAsBytesSync(<int>[0x25, 0x50, 0x44, 0x46]);
      final thumbs = await run(<String>[
        'thumbs',
        pdf.path,
        '--out',
        p.join(sandbox.path, 'pdf_out'),
      ]);
      expect(thumbs.code, TwctlExitCode.failure);
      expect(thumbs.err, contains('mutool.exe'));
      final info = await run(<String>['info', pdf.path]);
      expect(info.code, TwctlExitCode.failure);
      expect(info.err, contains('mutool.exe'));
    });

    test('офисный info показывает тип и примечание', () async {
      final docx = File(p.join(sandbox.path, 'report.docx'))
        ..writeAsStringSync('docx');
      final result = await run(<String>['info', docx.path]);
      expect(result.code, TwctlExitCode.ok, reason: result.err);
      expect(result.out, contains('Тип: документ (docx)'));
      expect(result.out, contains('не поддерживается'));
    });
  });
}
