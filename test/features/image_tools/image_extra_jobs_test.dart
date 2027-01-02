import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/image/imagemagick_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/image_tools/image_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_image_engine.dart';

img.Image _solid(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

img.Image _topBottom(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (y < height / 2) {
        image.setPixelRgb(x, y, 220, 30, 40);
      } else {
        image.setPixelRgb(x, y, 20, 30, 220);
      }
    }
  }
  return image;
}

img.Image _leftRight(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x < width / 2) {
        image.setPixelRgb(x, y, 220, 30, 40);
      } else {
        image.setPixelRgb(x, y, 20, 30, 220);
      }
    }
  }
  return image;
}

List<int> _rgb(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

/// JPEG 4×2 (слева красный, справа синий) с EXIF Orientation=6: после
/// применения ориентации кадр прямой 2×4 (сверху красный, снизу синий).
List<int> _exifOrientedJpeg() {
  final image = _leftRight(4, 2);
  image.exif.imageIfd.orientation = 6;
  return img.encodeJpg(image, quality: 100);
}

String _buildCube({
  required List<double> Function(double r, double g, double b) value,
  String? title,
}) {
  final buffer = StringBuffer();
  if (title != null) buffer.writeln('TITLE "$title"');
  buffer.writeln('LUT_3D_SIZE 2');
  for (var b = 0; b < 2; b++) {
    for (var g = 0; g < 2; g++) {
      for (var r = 0; r < 2; r++) {
        final v = value(r.toDouble(), g.toDouble(), b.toDouble());
        buffer.writeln('${v[0]} ${v[1]} ${v[2]}');
      }
    }
  }
  return buffer.toString();
}

Map<String, Object?> _metricsOf(Job job) {
  final decoded = jsonDecode(job.outputJson!) as Map<String, dynamic>;
  return (decoded['metrics'] as Map<String, dynamic>).cast<String, Object?>();
}

Future<Job> _awaitFinished(AppDatabase database, String jobId) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (true) {
    final job = await database.jobById(jobId);
    if (job != null && JobStatus.finished.contains(job.status)) {
      return job;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Задание $jobId не завершилось вовремя (${job?.status})');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;
  late Directory inputDir;
  late TempFileManager tempManager;
  late AppDatabase database;
  late FakeImageEngine engine;
  late JobQueueService queue;
  var idCounter = 0;

  Future<File> makeImage(
    String name, {
    List<int> bytes = const <int>[1, 2, 3],
  }) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return file;
  }

  Future<File> writeText(String name, String content) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
    return file;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'job_${idCounter++}'),
    );
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_image_extra_');
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    engine = FakeImageEngine();
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerImageJobHandlers(queue, engine);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('image.watermark (чистый Dart)', () {
    test('ASCII-текст: позиция center, цвет, метрики', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(40, 20, 0, 0, 0)),
      );
      final id = await enqueue('image.watermark', <String, Object?>{
        'source': source.path,
        'text': 'HELLO',
        'position': 'center',
        'opacity': 100,
        'fontSize': 16,
        'color': '#FF0000',
        'margin': 0,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'photo_watermark.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 40);
      expect(decoded.height, 20);
      var redPixels = 0;
      for (var y = 0; y < decoded.height; y++) {
        for (var x = 0; x < decoded.width; x++) {
          final rgb = _rgb(decoded, x, y);
          if (rgb[0] > 150 && rgb[1] < 80 && rgb[2] < 80) redPixels++;
        }
      }
      expect(redPixels, greaterThan(10));
      expect(_rgb(decoded, 0, 0), <int>[0, 0, 0]);
      expect(_rgb(decoded, 39, 19), <int>[0, 0, 0]);
      final metrics = _metricsOf(job);
      expect(metrics['position'], 'center');
      expect(metrics['opacity'], 100);
      expect(metrics['scale'], 25);
      expect(metrics['rotation'], 0);
      expect(metrics['font_size'], 16);
      expect(metrics['margin'], 0);
      expect(metrics['color'], '#FF0000');
      expect(metrics['has_text'], isTrue);
      expect(metrics['has_image'], isFalse);
      expect(metrics['width'], 40);
      expect(metrics['height'], 20);
      expect(metrics['format'], 'png');
      expect(metrics['extension'], 'png');
      expect(metrics['quality'], isNull);
      expect(job.bytesIn, await source.length());
      expect(job.bytesOut, await File(output).length());
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('изображение-знак: масштаб 50%, прозрачность 50%, topLeft', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(20, 20, 0, 0, 0)),
      );
      final watermark = await makeImage(
        'wm.png',
        bytes: img.encodePng(_solid(4, 4, 255, 255, 255)),
      );
      final id = await enqueue('image.watermark', <String, Object?>{
        'source': source.path,
        'watermarkImage': watermark.path,
        'position': 'topLeft',
        'opacity': 50,
        'scale': 50,
        'margin': 2,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      final inside = _rgb(decoded, 2, 2);
      expect(inside[0], closeTo(127, 2));
      expect(_rgb(decoded, 11, 11), inside);
      expect(_rgb(decoded, 12, 12), <int>[0, 0, 0]);
      expect(_rgb(decoded, 1, 1), <int>[0, 0, 0]);
      final metrics = _metricsOf(job);
      expect(metrics['position'], 'topLeft');
      expect(metrics['scale'], 50);
      expect(metrics['opacity'], 50);
      expect(metrics['has_text'], isFalse);
      expect(metrics['has_image'], isTrue);
      expect(metrics['font_size'], isNull);
    });

    test('плитка и одновременный текст + изображение', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(20, 20, 0, 0, 0)),
      );
      final watermark = await makeImage(
        'wm.png',
        bytes: img.encodePng(_solid(4, 4, 255, 255, 255)),
      );
      final tileId = await enqueue('image.watermark', <String, Object?>{
        'source': source.path,
        'watermarkImage': watermark.path,
        'position': 'tile',
        'opacity': 100,
        'scale': 25,
        'margin': 5,
        'format': 'png',
      });
      final tileJob = await _awaitFinished(database, tileId);
      expect(tileJob.status, JobStatus.done, reason: tileJob.error);
      final tileOutput = outputsFromJobOutput(tileJob.outputJson).single;
      final tiled = img.decodeImage(await File(tileOutput).readAsBytes())!;
      // Слой 5×5, шаг 5+5=10.
      expect(_rgb(tiled, 0, 0), <int>[255, 255, 255]);
      expect(_rgb(tiled, 4, 4), <int>[255, 255, 255]);
      expect(_rgb(tiled, 5, 5), <int>[0, 0, 0]);
      expect(_rgb(tiled, 10, 10), <int>[255, 255, 255]);
      expect(_rgb(tiled, 15, 15), <int>[0, 0, 0]);
      expect(_metricsOf(tileJob)['position'], 'tile');

      final bothId = await enqueue('image.watermark', <String, Object?>{
        'source': source.path,
        'text': 'A',
        'watermarkImage': watermark.path,
        'position': 'bottomRight',
        'opacity': 100,
        'scale': 50,
        'fontSize': 8,
        'margin': 0,
        'format': 'png',
      });
      final bothJob = await _awaitFinished(database, bothId);
      expect(bothJob.status, JobStatus.done, reason: bothJob.error);
      final bothMetrics = _metricsOf(bothJob);
      expect(bothMetrics['has_text'], isTrue);
      expect(bothMetrics['has_image'], isTrue);
      expect(bothMetrics['font_size'], 8);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('кириллица без ImageMagick — понятная ошибка', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(20, 20, 0, 0, 0)),
      );
      final id = await enqueue('image.watermark', <String, Object?>{
        'source': source.path,
        'text': 'Привет',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.failed);
      expect(job.error, contains('кириллиц'));
      expect(job.error, contains('ImageMagick'));
      expect(inputDir.listSync(), hasLength(1));
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(10, 10, 0, 0, 0)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3]);
      await makeImage('wm.png', bytes: img.encodePng(_solid(2, 2, 255, 0, 0)));
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'Укажите текст'),
        (
          <String, Object?>{
            'source': source.path,
            'text': 'A',
            'position': 'diagonal',
          },
          'позиция',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'opacity': 101},
          'Прозрачность',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'scale': 0},
          'Масштаб',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'text': 'A',
            'rotation': 181,
          },
          'Поворот',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'text': 'A',
            'fontSize': 600,
          },
          'Размер шрифта',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'fontSize': 4},
          '8–512',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'margin': 600},
          'Отступ',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'color': 'red'},
          '#RRGGBB',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'watermarkImage': p.join(inputDir.path, 'missing.png'),
          },
          'не найден',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'watermarkImage': broken.path,
            'text': 'A',
          },
          'декодировать',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'text': 'A',
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{'source': source.path, 'text': 'A', 'quality': 0},
          'Качество',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'text': 'A',
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.watermark', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toSet(),
        <String>{'photo.png', 'broken.png', 'wm.png'},
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.collage', () {
    test('contain: сетка, фон, имена и метрики', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_topBottom(20, 10)),
      );
      final b = await makeImage(
        'b.png',
        bytes: img.encodePng(_solid(10, 10, 255, 255, 255)),
      );
      final id = await enqueue('image.collage', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'columns': 2,
        'spacing': 0,
        'cellSize': 64,
        'background': '#00FF00',
        'fit': 'contain',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'a_collage.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 128);
      expect(decoded.height, 64);
      // Ячейка 1: a 2:1 вписан 64×32 по центру (y 16..47).
      expect(_rgb(decoded, 10, 8), <int>[0, 255, 0]);
      expect(_rgb(decoded, 10, 20)[0], greaterThan(150));
      expect(_rgb(decoded, 10, 44)[2], greaterThan(150));
      expect(_rgb(decoded, 10, 56), <int>[0, 255, 0]);
      // Ячейка 2: белый квадрат заполняет ячейку.
      expect(_rgb(decoded, 100, 10), <int>[255, 255, 255]);
      final metrics = _metricsOf(job);
      expect(metrics['inputs'], 2);
      expect(metrics['columns'], 2);
      expect(metrics['rows'], 1);
      expect(metrics['tile_w'], 64);
      expect(metrics['tile_h'], 64);
      expect(metrics['width'], 128);
      expect(metrics['height'], 64);
      expect(metrics['spacing'], 0);
      expect(metrics['cell_size'], 64);
      expect(metrics['fit'], 'contain');
      expect(metrics['background'], '#00FF00');
      expect(metrics['format'], 'png');
      expect(metrics['quality'], 90);
      expect(job.bytesIn, (await a.length()) + (await b.length()));
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('cover + jpg по умолчанию и отдельный outputDir', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_topBottom(20, 10)),
      );
      final b = await makeImage(
        'b.png',
        bytes: img.encodePng(_solid(10, 10, 255, 255, 255)),
      );
      final outputDir = p.join(sandbox.path, 'out_collage');
      final id = await enqueue('image.collage', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'columns': 1,
        'spacing': 0,
        'cellSize': 64,
        'fit': 'cover',
        'outputDir': outputDir,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'a_collage.jpg');
      expect(p.dirname(output), Directory(outputDir).absolute.path);
      final bytes = await File(output).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final decoded = img.decodeImage(bytes)!;
      expect(decoded.width, 64);
      expect(decoded.height, 128);
      expect(_rgb(decoded, 10, 5)[0], greaterThan(150));
      expect(_rgb(decoded, 10, 60)[2], greaterThan(150));
      expect(_rgb(decoded, 10, 70)[0], greaterThan(150));
      final metrics = _metricsOf(job);
      expect(metrics['fit'], 'cover');
      expect(metrics['rows'], 2);
      expect(metrics['format'], 'jpg');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_solid(8, 8, 10, 20, 30)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3]);
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': a.path}, 'inputs'),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'columns': 13,
          },
          '1–12',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'spacing': 300,
          },
          '0–256',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'cellSize': 32,
          },
          '64–4096',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'background': 'green',
          },
          '#RRGGBB',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'fit': 'stretch',
          },
          'cover, contain',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
            'quality': 101,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'inputs': <String>[broken.path],
          },
          'декодировать',
        ),
        (
          <String, Object?>{
            'inputs': <String>[p.join(inputDir.path, 'missing.png')],
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.collage', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.compare', () {
    test('sideBySide через source+compareWith: нулевые различия', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final b = await makeImage(
        'b.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final id = await enqueue('image.compare', <String, Object?>{
        'source': a.path,
        'compareWith': b.path,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'a_compare.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 8);
      expect(decoded.height, 2);
      expect(_rgb(decoded, 0, 0), <int>[220, 30, 40]);
      expect(_rgb(decoded, 4, 0), <int>[220, 30, 40]);
      expect(_rgb(decoded, 6, 0), <int>[20, 30, 220]);
      final metrics = _metricsOf(job);
      expect(metrics['mode'], 'sideBySide');
      expect(metrics['width'], 4);
      expect(metrics['height'], 2);
      expect(metrics['different_pixels'], 0);
      expect(metrics['different_percent'], 0);
      expect(metrics['mean_abs_diff'], 0);
      expect(metrics['max_abs_diff'], 0);
      expect(metrics['tolerance'], 0);
      expect(job.bytesIn, (await a.length()) + (await b.length()));
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('difference через inputs: усиление и точные метрики', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final modified = _leftRight(4, 2)..setPixelRgb(0, 0, 220, 50, 40);
      final b = await makeImage('b.png', bytes: img.encodePng(modified));
      final id = await enqueue('image.compare', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'mode': 'difference',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'a_diff.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 4);
      expect(decoded.height, 2);
      expect(_rgb(decoded, 0, 0), <int>[0, 80, 0]);
      expect(_rgb(decoded, 1, 0), <int>[0, 0, 0]);
      expect(_rgb(decoded, 3, 1), <int>[0, 0, 0]);
      final metrics = _metricsOf(job);
      expect(metrics['mode'], 'difference');
      expect(metrics['different_pixels'], 1);
      expect(metrics['different_percent'], closeTo(12.5, 1e-9));
      expect(metrics['mean_abs_diff'], closeTo(2.5, 1e-9));
      expect(metrics['max_abs_diff'], 20);
      expect(metrics['output_width'], 4);
      expect(metrics['output_height'], 2);
    });

    test('blend и tolerance', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final modified = _leftRight(4, 2)..setPixelRgb(0, 0, 220, 50, 40);
      final b = await makeImage('b.png', bytes: img.encodePng(modified));
      final outputDir = p.join(sandbox.path, 'out_compare');
      final id = await enqueue('image.compare', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'mode': 'blend',
        'outputDir': outputDir,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'a_compare.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 4);
      expect(decoded.height, 2);
      expect(_rgb(decoded, 0, 0), <int>[220, 40, 40]);
      expect(_rgb(decoded, 1, 0), <int>[220, 30, 40]);
      final metrics = _metricsOf(job);
      expect(metrics['mode'], 'blend');
      expect(metrics['different_pixels'], 1);
      expect(metrics['max_abs_diff'], 20);

      final tolerantId = await enqueue('image.compare', <String, Object?>{
        'inputs': <String>[a.path, b.path],
        'mode': 'difference',
        'tolerance': 20,
        'outputDir': outputDir,
      });
      final tolerantJob = await _awaitFinished(database, tolerantId);
      expect(tolerantJob.status, JobStatus.done, reason: tolerantJob.error);
      expect(_metricsOf(tolerantJob)['different_pixels'], 0);
    });

    test('разные размеры: центральный кроп до min размеров', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final small = await makeImage(
        'small.png',
        bytes: img.encodePng(_solid(2, 2, 220, 30, 40)),
      );
      final outputDir = p.join(sandbox.path, 'out_mismatch');
      final id = await enqueue('image.compare', <String, Object?>{
        'inputs': <String>[a.path, small.path],
        'outputDir': outputDir,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 4);
      expect(decoded.height, 2);
      // Левый кроп a (x=1,2), справа small.
      expect(_rgb(decoded, 0, 0), <int>[220, 30, 40]);
      expect(_rgb(decoded, 1, 0), <int>[20, 30, 220]);
      expect(_rgb(decoded, 2, 0), <int>[220, 30, 40]);
      final metrics = _metricsOf(job);
      expect(metrics['width'], 2);
      expect(metrics['height'], 2);
      expect(metrics['source_width_a'], 4);
      expect(metrics['source_height_a'], 2);
      expect(metrics['source_width_b'], 2);
      expect(metrics['source_height_b'], 2);
      // Колонка x=2 (синий) против красного: dr=200, db=180 → d=200.
      expect(metrics['different_pixels'], 2);
      expect(metrics['different_percent'], closeTo(50, 1e-9));
      expect(metrics['mean_abs_diff'], closeTo(100, 1e-9));
      expect(metrics['max_abs_diff'], 200);
    });

    test('валидация параметров', () async {
      final a = await makeImage(
        'a.png',
        bytes: img.encodePng(_leftRight(4, 2)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3]);
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{}, 'Не указан первый файл'),
        (<String, Object?>{'source': a.path}, 'compareWith'),
        (
          <String, Object?>{
            'inputs': <String>[a.path],
          },
          'ровно 2',
        ),
        (
          <String, Object?>{
            'inputs': <String>[a.path, a.path, a.path],
          },
          'ровно 2',
        ),
        (
          <String, Object?>{
            'source': a.path,
            'compareWith': a.path,
            'mode': 'melt',
          },
          'режим',
        ),
        (
          <String, Object?>{
            'source': a.path,
            'compareWith': a.path,
            'tolerance': 300,
          },
          '0–255',
        ),
        (
          <String, Object?>{
            'source': a.path,
            'compareWith': p.join(inputDir.path, 'missing.png'),
          },
          'не найден',
        ),
        (
          <String, Object?>{'source': broken.path, 'compareWith': a.path},
          'декодировать',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.compare', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.curves', () {
    test('канал r + точки: инверсия только красного', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(4, 4, 100, 150, 200)),
      );
      final id = await enqueue('image.curves', <String, Object?>{
        'source': source.path,
        'channel': 'r',
        'points': '0:1,1:0',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'photo_curves.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      final expectedR = ((1 - 100 / 255) * 255).round();
      expect(_rgb(decoded, 0, 0), <int>[expectedR, 150, 200]);
      final metrics = _metricsOf(job);
      expect(metrics['channel'], 'r');
      expect(metrics['points'], '0:1,1:0');
      expect(metrics['points_count'], 2);
      expect(metrics['black'], 0);
      expect(metrics['white'], 1);
      expect(metrics['gamma'], 1);
      expect(metrics['width'], 4);
      expect(metrics['height'], 4);
      expect(metrics['format'], 'png');
      expect(metrics['extension'], 'png');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('уровни black/white/gamma ко всем каналам', () async {
      final source = await makeImage(
        'levels.png',
        bytes: img.encodePng(_solid(2, 2, 51, 128, 204)),
      );
      final id = await enqueue('image.curves', <String, Object?>{
        'source': source.path,
        'channel': 'all',
        'black': 0.2,
        'white': 0.8,
        'gamma': 1,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'levels_curves.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      final mid = ((128 / 255 - 0.2) / 0.6 * 255).round();
      expect(_rgb(decoded, 0, 0), <int>[0, mid, 255]);
      expect(_metricsOf(job)['channel'], 'rgb');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('keep для JPEG сохраняет расширение и формат', () async {
      final source = await makeImage(
        'keep.jpg',
        bytes: img.encodeJpg(_solid(8, 8, 120, 120, 120), quality: 95),
      );
      final id = await enqueue('image.curves', <String, Object?>{
        'source': source.path,
        'points': '0:1,1:0',
        'format': 'keep',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'keep_curves.jpg');
      final bytes = await File(output).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(_metricsOf(job)['format'], 'jpg');
      expect(_metricsOf(job)['extension'], 'jpg');
    });

    test('валидация параметров', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_solid(8, 8, 100, 100, 100)),
      );
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'Не заданы параметры'),
        (
          <String, Object?>{'source': source.path, 'points': '0:0'},
          'от 2 до 17',
        ),
        (
          <String, Object?>{'source': source.path, 'points': '0.5:0.2,0.5:0.3'},
          'возрастать',
        ),
        (
          <String, Object?>{'source': source.path, 'points': '0:0,1.5:1'},
          '0…1',
        ),
        (
          <String, Object?>{'source': source.path, 'points': '0:0,1:abc'},
          'числом',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'channel': 'alpha',
            'points': '0:0,1:1',
          },
          'rgb, r, g, b',
        ),
        (
          <String, Object?>{'source': source.path, 'black': 0.8, 'white': 0.2},
          'меньше белой',
        ),
        (<String, Object?>{'source': source.path, 'gamma': 0.01}, 'Гамма'),
        (<String, Object?>{'source': source.path, 'gamma': 9}, 'Гамма'),
        (
          <String, Object?>{
            'source': source.path,
            'points': '0:1,1:0',
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'points': '0:1,1:0',
            'quality': 0,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'points': '0:1,1:0',
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.curves', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.lut', () {
    test('identity LUT 2×2: пиксели не меняются', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(4, 4, 100, 150, 200)),
      );
      final cube = await writeText(
        'identity.cube',
        _buildCube(title: 'Identity', value: (r, g, b) => <double>[r, g, b]),
      );
      final id = await enqueue('image.lut', <String, Object?>{
        'source': source.path,
        'lutPath': cube.path,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'photo_lut.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(_rgb(decoded, 0, 0), <int>[100, 150, 200]);
      final metrics = _metricsOf(job);
      expect(metrics['lut_size'], 2);
      expect(metrics['intensity'], 100);
      expect(metrics['title'], 'Identity');
      expect(metrics['width'], 4);
      expect(metrics['height'], 4);
      expect(metrics['format'], 'png');
      expect(metrics['extension'], 'png');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('инверсия с интенсивностью 50% и keep для JPEG', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(4, 4, 100, 150, 200)),
      );
      final invert = await writeText(
        'invert.cube',
        _buildCube(
          title: 'Invert',
          value: (r, g, b) => <double>[1 - r, 1 - g, 1 - b],
        ),
      );
      final id = await enqueue('image.lut', <String, Object?>{
        'source': source.path,
        'lutPath': invert.path,
        'intensity': 50,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'photo_lut.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      final pixel = _rgb(decoded, 0, 0);
      expect(pixel[0], closeTo(127.5, 1));
      expect(pixel[1], closeTo(127.5, 1));
      expect(pixel[2], closeTo(127.5, 1));
      final metrics = _metricsOf(job);
      expect(metrics['intensity'], 50);
      expect(metrics['title'], 'Invert');

      final jpegSource = await makeImage(
        'keep.jpg',
        bytes: img.encodeJpg(_solid(8, 8, 90, 120, 150), quality: 95),
      );
      final keepId = await enqueue('image.lut', <String, Object?>{
        'source': jpegSource.path,
        'lutPath': invert.path,
        'format': 'keep',
      });
      final keepJob = await _awaitFinished(database, keepId);
      expect(keepJob.status, JobStatus.done, reason: keepJob.error);
      final keepOutput = outputsFromJobOutput(keepJob.outputJson).single;
      expect(p.basename(keepOutput), 'keep_lut.jpg');
      final bytes = await File(keepOutput).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(_metricsOf(keepJob)['format'], 'jpg');
      expect(_metricsOf(keepJob)['extension'], 'jpg');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('ошибки: параметры, файл LUT и битый .cube', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_solid(4, 4, 100, 100, 100)),
      );
      final badCube = await writeText('bad.cube', 'LUT_3D_SIZE 1\n0 0 0\n');
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'lutPath'),
        (
          <String, Object?>{
            'source': source.path,
            'lutPath': p.join(inputDir.path, 'missing.cube'),
          },
          'не найден',
        ),
        (
          <String, Object?>{'source': source.path, 'lutPath': inputDir.path},
          'каталог',
        ),
        (
          <String, Object?>{'source': source.path, 'lutPath': badCube.path},
          '2–65',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'lutPath': badCube.path,
            'intensity': 150,
          },
          'Интенсивность',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'lutPath': badCube.path,
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'lutPath': badCube.path,
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.lut', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.filter', () {
    test('warm: суффикс, цвет, метрики; strength 0 и 50', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(4, 4, 128, 128, 128)),
      );
      final fullId = await enqueue('image.filter', <String, Object?>{
        'source': source.path,
        'preset': 'warm',
        'format': 'png',
      });
      final fullJob = await _awaitFinished(database, fullId);
      expect(fullJob.status, JobStatus.done, reason: fullJob.error);
      final fullOutput = outputsFromJobOutput(fullJob.outputJson).single;
      expect(p.basename(fullOutput), 'photo_warm.png');
      final fullDecoded = img.decodeImage(
        await File(fullOutput).readAsBytes(),
      )!;
      final fullPixel = _rgb(fullDecoded, 0, 0);
      expect(fullPixel[0], greaterThan(fullPixel[2]));
      final metrics = _metricsOf(fullJob);
      expect(metrics['preset'], 'warm');
      expect(metrics['preset_title'], 'Тёплый');
      expect(metrics['strength'], 100);
      expect(metrics['width'], 4);
      expect(metrics['height'], 4);
      expect(metrics['format'], 'png');
      expect(metrics['extension'], 'png');
      expect(metrics['quality'], isNull);

      final zeroId = await enqueue('image.filter', <String, Object?>{
        'source': source.path,
        'preset': 'cool',
        'strength': 0,
        'format': 'png',
      });
      final zeroJob = await _awaitFinished(database, zeroId);
      expect(zeroJob.status, JobStatus.done, reason: zeroJob.error);
      final zeroOutput = outputsFromJobOutput(zeroJob.outputJson).single;
      expect(p.basename(zeroOutput), 'photo_cool.png');
      final zeroDecoded = img.decodeImage(
        await File(zeroOutput).readAsBytes(),
      )!;
      expect(_rgb(zeroDecoded, 0, 0), <int>[128, 128, 128]);
      expect(_metricsOf(zeroJob)['strength'], 0);

      final halfId = await enqueue('image.filter', <String, Object?>{
        'source': source.path,
        'preset': 'warm',
        'strength': 50,
        'format': 'png',
      });
      final halfJob = await _awaitFinished(database, halfId);
      expect(halfJob.status, JobStatus.done, reason: halfJob.error);
      final halfOutput = outputsFromJobOutput(halfJob.outputJson).single;
      expect(p.basename(halfOutput), 'photo_warm_2.png');
      final halfDecoded = img.decodeImage(
        await File(halfOutput).readAsBytes(),
      )!;
      final halfPixel = _rgb(halfDecoded, 0, 0);
      for (var channel = 0; channel < 3; channel++) {
        expect(
          halfPixel[channel],
          closeTo((128 + fullPixel[channel]) / 2, 1),
          reason: 'канал $channel',
        );
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_solid(4, 4, 100, 100, 100)),
      );
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'preset'),
        (
          <String, Object?>{'source': source.path, 'preset': 'disco'},
          'Неизвестный фильтр',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'warm',
            'strength': 101,
          },
          '0–100',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'warm',
            'strength': -1,
          },
          '0–100',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'warm',
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'warm',
            'quality': 0,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'preset': 'warm',
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.filter', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.privacyRedact', () {
    test('EXIF Orientation=6: области применяются к прямому кадру', () async {
      final source = await makeImage(
        'oriented.jpg',
        bytes: _exifOrientedJpeg(),
      );
      final id = await enqueue('image.privacyRedact', <String, Object?>{
        'source': source.path,
        'regions': '0,0,1,0.5,solid,#00FF00',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'oriented_redacted.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 2);
      expect(decoded.height, 4);
      expect(_rgb(decoded, 0, 0), <int>[0, 255, 0]);
      expect(_rgb(decoded, 1, 1), <int>[0, 255, 0]);
      final bottomLeft = _rgb(decoded, 0, 2);
      expect(bottomLeft[2], greaterThan(180));
      expect(bottomLeft[0], lessThan(80));
      expect(_rgb(decoded, 1, 3)[2], greaterThan(180));
      final metrics = _metricsOf(job);
      expect(metrics['regions'], 1);
      expect(metrics['modes'], <Object?>['solid']);
      expect(metrics['width'], 2);
      expect(metrics['height'], 4);
      expect(metrics['format'], 'png');
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('pixelate PNG: блоки усреднены, метрики', () async {
      final image = img.Image(width: 20, height: 20, numChannels: 3);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          image.setPixelRgb(x, y, x * 12, y * 12, 0);
        }
      }
      final source = await makeImage(
        'gradient.png',
        bytes: img.encodePng(image),
      );
      final id = await enqueue('image.privacyRedact', <String, Object?>{
        'source': source.path,
        'regions': '0,0,1,1,pixelate,4',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'gradient_redacted.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(_rgb(decoded, 0, 0), <int>[18, 18, 0]);
      expect(_rgb(decoded, 3, 3), <int>[18, 18, 0]);
      expect(_rgb(decoded, 4, 0), <int>[66, 18, 0]);
      expect(_rgb(decoded, 7, 3), <int>[66, 18, 0]);
      final metrics = _metricsOf(job);
      expect(metrics['regions'], 1);
      expect(metrics['modes'], <Object?>['pixelate']);
      expect(metrics['mode_counts'], <String, Object?>{'pixelate': 1});
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('blur и JSON-области; JPEG keep сбрасывает EXIF', () async {
      final half = img.Image(width: 20, height: 20, numChannels: 3);
      for (var y = 0; y < 20; y++) {
        for (var x = 0; x < 20; x++) {
          if (x < 10) {
            half.setPixelRgb(x, y, 0, 0, 0);
          } else {
            half.setPixelRgb(x, y, 255, 255, 255);
          }
        }
      }
      final source = await makeImage('half.png', bytes: img.encodePng(half));
      final id = await enqueue('image.privacyRedact', <String, Object?>{
        'source': source.path,
        'regions': '[{"x":0.5,"y":0,"w":0.5,"h":1,"mode":"blur","strength":4}]',
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'half_redacted.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(_rgb(decoded, 0, 0), <int>[0, 0, 0]);
      final edge = _rgb(decoded, 10, 5);
      expect(edge[0], greaterThan(0));
      expect(edge[0], lessThan(255));
      final far = _rgb(decoded, 19, 5);
      expect(far[0], greaterThan(240));
      expect(far[0], greaterThan(edge[0]));
      expect(_metricsOf(job)['modes'], <Object?>['blur']);

      final sourceImage = _solid(8, 8, 50, 60, 70);
      sourceImage.exif.imageIfd.make = 'TestCam';
      final jpeg = await makeImage(
        'photo.jpg',
        bytes: img.encodeJpg(sourceImage, quality: 95),
      );
      final srcInfo = img.decodeJpg(await jpeg.readAsBytes())!;
      expect(srcInfo.exif.isEmpty, isFalse);
      final jpegId = await enqueue('image.privacyRedact', <String, Object?>{
        'source': jpeg.path,
        'regions': '0,0,0.5,0.5,blur,3',
        'format': 'keep',
      });
      final jpegJob = await _awaitFinished(database, jpegId);
      expect(jpegJob.status, JobStatus.done, reason: jpegJob.error);
      final jpegOutput = outputsFromJobOutput(jpegJob.outputJson).single;
      expect(p.basename(jpegOutput), 'photo_redacted.jpg');
      final jpegBytes = await File(jpegOutput).readAsBytes();
      expect(jpegBytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final redacted = img.decodeImage(jpegBytes)!;
      expect(redacted.width, 8);
      expect(redacted.exif.isEmpty, isTrue);
      final jpegMetrics = _metricsOf(jpegJob);
      expect(jpegMetrics['format'], 'jpg');
      expect(jpegMetrics['extension'], 'jpg');
      expect(jpegMetrics['quality'], isNull);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_solid(8, 8, 100, 100, 100)),
      );
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'regions'),
        (<String, Object?>{'source': source.path, 'regions': ''}, 'regions'),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '1.5,0,0.3,0.3,blur',
          },
          'Область приватности #1',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '0,0,0.3,0.3,glow',
          },
          'blur, pixelate, solid',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '0,0,0.3,0.3,blur,65',
          },
          '1–64',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '0,0,0.3,0.3,solid,zzz',
          },
          '#RRGGBB',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '0,0,0.5,0.5,blur',
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'regions': '0,0,0.5,0.5,blur',
            'quality': 0,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'regions': '0,0,0.5,0.5,blur',
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.privacyRedact', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.idPhoto', () {
    test('35x45 @300 DPI: размеры, JPEG по умолчанию, метрики', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_topBottom(600, 800)),
      );
      final id = await enqueue('image.idPhoto', <String, Object?>{
        'source': source.path,
        'preset': '35x45',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'photo_idphoto.jpg');
      final bytes = await File(output).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final decoded = img.decodeImage(bytes)!;
      expect(decoded.width, 413);
      expect(decoded.height, 531);
      expect(decoded.exif.isEmpty, isTrue);
      expect(_rgb(decoded, 200, 5)[0], greaterThan(150));
      expect(_rgb(decoded, 200, 525)[2], greaterThan(150));
      final metrics = _metricsOf(job);
      expect(metrics['preset'], '35x45');
      expect(metrics['preset_title'], contains('35×45'));
      expect(metrics['width'], 413);
      expect(metrics['height'], 531);
      expect(metrics['dpi'], 300);
      expect(metrics['offset_x'], 0);
      expect(metrics['offset_y'], 0);
      expect(metrics['crop_x'], 0);
      expect(metrics['crop_y'], 14);
      expect(metrics['crop_width'], 600);
      expect(metrics['crop_height'], 771);
      expect(metrics['source_width'], 600);
      expect(metrics['source_height'], 800);
      expect(metrics['format'], 'jpg');
      expect(metrics['quality'], 92);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('3x4 @150 DPI, offsetX 100, PNG', () async {
      final source = await makeImage(
        'wide.png',
        bytes: img.encodePng(_leftRight(800, 600)),
      );
      final id = await enqueue('image.idPhoto', <String, Object?>{
        'source': source.path,
        'preset': '3x4',
        'dpi': 150,
        'offsetX': 100,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'wide_idphoto.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 177);
      expect(decoded.height, 236);
      expect(_rgb(decoded, 170, 100)[2], greaterThan(150));
      expect(_rgb(decoded, 170, 100)[0], lessThan(80));
      final metrics = _metricsOf(job);
      expect(metrics['preset'], '3x4');
      expect(metrics['dpi'], 150);
      expect(metrics['offset_x'], 100);
      expect(metrics['offset_y'], 0);
      expect(metrics['crop_x'], 350);
      expect(metrics['crop_y'], 0);
      expect(metrics['crop_width'], 450);
      expect(metrics['crop_height'], 600);
      expect(metrics['format'], 'png');
      expect(metrics['quality'], 92);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('EXIF Orientation=6: кадр после ориентации', () async {
      final stored = _leftRight(236, 177);
      stored.exif.imageIfd.orientation = 6;
      final source = await makeImage(
        'oriented.jpg',
        bytes: img.encodeJpg(stored, quality: 95),
      );
      final id = await enqueue('image.idPhoto', <String, Object?>{
        'source': source.path,
        'preset': '3x4',
        'dpi': 150,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'oriented_idphoto.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(decoded.width, 177);
      expect(decoded.height, 236);
      expect(_rgb(decoded, 88, 5)[0], greaterThan(150));
      expect(_rgb(decoded, 88, 5)[2], lessThan(80));
      expect(_rgb(decoded, 88, 230)[2], greaterThan(150));
      final metrics = _metricsOf(job);
      expect(metrics['source_width'], 177);
      expect(metrics['source_height'], 236);
      expect(metrics['crop_width'], 177);
      expect(metrics['crop_height'], 236);
    });

    test('валидация параметров', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_solid(600, 800, 100, 120, 140)),
      );
      final small = await makeImage(
        'small.png',
        bytes: img.encodePng(_solid(100, 100, 100, 120, 140)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3]);
      final cases = <(Map<String, Object?>, String)>[
        (
          <String, Object?>{'source': source.path, 'preset': '1x1'},
          'Неизвестный пресет',
        ),
        (<String, Object?>{'source': source.path, 'dpi': 100}, '150–600'),
        (<String, Object?>{'source': source.path, 'dpi': 700}, '150–600'),
        (
          <String, Object?>{'source': source.path, 'offsetX': 150},
          'Сдвиг по X',
        ),
        (
          <String, Object?>{'source': source.path, 'offsetY': -150},
          'Сдвиг по Y',
        ),
        (
          <String, Object?>{'source': source.path, 'background': '#FFFFFF'},
          'background',
        ),
        (
          <String, Object?>{'source': source.path, 'format': 'bmp'},
          'не поддерживается',
        ),
        (<String, Object?>{'source': source.path, 'quality': 60}, '70–100'),
        (
          <String, Object?>{'source': small.path, 'preset': '35x45'},
          'слишком маленькое',
        ),
        (<String, Object?>{'source': broken.path}, 'декодировать'),
        (
          <String, Object?>{'source': p.join(inputDir.path, 'missing.png')},
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expected) = cases[i];
        final id = await enqueue('image.idPhoto', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expected), reason: 'случай $i');
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('отмена новых заданий', () {
    test(
      'предварительно отменённые filter/watermark не оставляют файлов',
      () async {
        final source = await makeImage(
          'pic.png',
          bytes: img.encodePng(_solid(8, 8, 100, 100, 100)),
        );
        final token = CancellationToken()..cancel('Тестовая отмена');
        await expectLater(
          queue.runInline('image.filter', <String, Object?>{
            'source': source.path,
            'preset': 'warm',
            'format': 'png',
          }, cancel: token),
          throwsA(isA<CancelledException>()),
        );
        await expectLater(
          queue.runInline('image.watermark', <String, Object?>{
            'source': source.path,
            'text': 'X',
            'format': 'png',
          }, cancel: token),
          throwsA(isA<CancelledException>()),
        );
        expect(
          inputDir.listSync().map((entity) => p.basename(entity.path)).toList(),
          <String>['pic.png'],
        );
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
    );
  });

  group('Реальный ImageMagick: кириллический водяной знак', () {
    final realPaths = SidecarPaths.locate();
    final hasMagick =
        Platform.isWindows &&
        File(realPaths.executablePath('magick.exe')).existsSync();

    test(
      'E2E: текст «Привет Мир» через ImageMagick, PNG-результат',
      () async {
        final realEngine = ImageMagickEngine(paths: realPaths);
        final realQueue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 1,
        );
        addTearDown(realQueue.dispose);
        registerImageJobHandlers(realQueue, realEngine);

        final gradient = img.Image(width: 240, height: 160, numChannels: 3);
        for (var y = 0; y < 160; y++) {
          for (var x = 0; x < 240; x++) {
            gradient.setPixelRgb(x, y, 20, 40 + (y * 60 ~/ 160), 90);
          }
        }
        final source = await makeImage(
          'gradient.png',
          bytes: img.encodePng(gradient),
        );
        final id = await realQueue.enqueue(
          JobRequest(
            kind: 'image.watermark',
            input: <String, Object?>{
              'source': source.path,
              'text': 'Привет Мир',
              'position': 'center',
              'opacity': 100,
              'fontSize': 28,
              'color': '#FF0000',
              'format': 'png',
            },
            id: 'real_watermark_cyrillic',
          ),
        );
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final output = outputsFromJobOutput(job.outputJson).single;
        expect(p.basename(output), 'gradient_watermark.png');
        final decoded = img.decodeImage(await File(output).readAsBytes())!;
        expect(decoded.width, 240);
        expect(decoded.height, 160);
        var redPixels = 0;
        for (var y = 0; y < decoded.height; y++) {
          for (var x = 0; x < decoded.width; x++) {
            final rgb = _rgb(decoded, x, y);
            if (rgb[0] > 170 && rgb[1] < 100 && rgb[2] < 100) redPixels++;
          }
        }
        expect(redPixels, greaterThan(100));
        final metrics = _metricsOf(job);
        expect(metrics['has_text'], isTrue);
        expect(metrics['font_size'], 28);
        expect(metrics['color'], '#FF0000');
        expect(metrics['position'], 'center');
        expect(await source.exists(), isTrue);
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
      skip: hasMagick
          ? false
          : 'ImageMagick не установлен (scripts/fetch_engines.ps1)',
    );
  });
}
