import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/image/android_image_codec_engine.dart';
import 'package:omniforge/engines/image/imagemagick_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/image_tools/image_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_image_engine.dart';

/// Исполнитель, который отменяет токен сразу после фоновой задачи
/// (проверяет, что обработчик не коммитит результат после отмены).
class _CancelAfterExecutor implements CpuExecutor {
  _CancelAfterExecutor(this.token);

  final CancellationToken token;
  static const InlineCpuExecutor _delegate = InlineCpuExecutor();

  @override
  Future<R> run<R>(
    String task,
    Object? args, {
    CancellationToken? cancel,
  }) async {
    final result = await _delegate.run<R>(task, args);
    token.cancel('Отмена после обработки');
    return result;
  }

  @override
  void dispose() {}
}

List<int> _rgbAt(img.Image image, int x, int y) {
  final pixel = image.getPixel(x, y);
  return <int>[pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt()];
}

img.Image _quadrantPixels() {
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

img.Image _gradientPixels(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, x * 10, y * 20, 128);
    }
  }
  return image;
}

/// JPEG 4×2 (слева красный, справа синий) с EXIF Orientation=6: после
/// применения ориентации кадр прямой 2×4 (сверху красный, снизу синий).
List<int> _exifOrientedJpeg() {
  final image = img.Image(width: 4, height: 2, numChannels: 3);
  for (var y = 0; y < 2; y++) {
    for (var x = 0; x < 4; x++) {
      if (x < 2) {
        image.setPixelRgb(x, y, 255, 0, 0);
      } else {
        image.setPixelRgb(x, y, 0, 0, 255);
      }
    }
  }
  image.exif.imageIfd.orientation = 6;
  return img.encodeJpg(image, quality: 100);
}

Map<String, Object?> _metricsOf(Job job) {
  final decoded = jsonDecode(job.outputJson!) as Map<String, dynamic>;
  return (decoded['metrics'] as Map<String, dynamic>).cast<String, Object?>();
}

Future<Job> _awaitFinished(AppDatabase database, String jobId) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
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

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'job_${idCounter++}'),
    );
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_image_jobs_');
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

  group('image.convert / image.toSize', () {
    test('конвертирует, сохраняет исходник и не перезаписывает существующий результат', () async {
      final source = await makeImage('photo.png', bytes: <int>[9, 8, 7]);
      final firstId = await enqueue('image.convert', <String, Object?>{
        'source': source.path,
        'format': 'jpeg',
        'width': 800,
        'height': 600,
        'quality': 85,
        'strip': true,
        'grayscale': true,
      });
      final first = await _awaitFinished(database, firstId);
      expect(first.status, JobStatus.done, reason: first.error);
      final outputs = outputsFromJobOutput(first.outputJson);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'photo_processed.jpg');
      expect(File(outputs.single).existsSync(), isTrue);
      expect(await source.readAsBytes(), <int>[9, 8, 7]);
      expect(first.bytesIn, 3);
      expect(first.bytesOut, await File(outputs.single).length());
      final call = engine.calls.lastWhere((c) => c['operation'] == 'convert');
      expect(call['maxWidth'], 800);
      expect(call['maxHeight'], 600);
      expect(call['quality'], 85);
      expect(call['strip'], isTrue);
      expect(call['grayscale'], isTrue);

      final secondId = await enqueue('image.convert', <String, Object?>{
        'source': source.path,
        'format': 'jpg',
      });
      final second = await _awaitFinished(database, secondId);
      expect(second.status, JobStatus.done, reason: second.error);
      final secondOutput = outputsFromJobOutput(second.outputJson).single;
      expect(p.basename(secondOutput), 'photo_processed_2.jpg');
      expect(File(outputs.single).existsSync(), isTrue);
      expect(File(secondOutput).existsSync(), isTrue);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('сжатие до целевого веса: успех и изоляция ошибки движка', () async {
      final source = await makeImage(
        'big.jpg',
        bytes: List<int>.filled(4096, 5),
      );
      final targetBytes = 500 * 1024;
      final okId = await enqueue('image.toSize', <String, Object?>{
        'source': source.path,
        'maxBytes': targetBytes,
        'format': 'webp',
      });
      final ok = await _awaitFinished(database, okId);
      expect(ok.status, JobStatus.done, reason: ok.error);
      final output = outputsFromJobOutput(ok.outputJson).single;
      expect(p.basename(output), 'big_compressed.webp');
      expect(await File(output).length(), lessThanOrEqualTo(targetBytes));
      expect(ok.bytesOut, await File(output).length());
      final call = engine.calls.lastWhere(
        (c) => c['operation'] == 'compressToSize',
      );
      expect(call['maxBytes'], targetBytes);
      expect(call['format'], 'webp');

      engine.failCompress = true;
      final failId = await enqueue('image.toSize', <String, Object?>{
        'source': source.path,
        'maxBytes': 500 * 1024,
      });
      final failed = await _awaitFinished(database, failId);
      expect(failed.status, JobStatus.failed);
      expect(failed.error, contains('Не удалось ужать'));
      expect(
        File(p.join(inputDir.path, 'big_compressed.jpg')).existsSync(),
        isFalse,
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test(
      'валидация параметров: качество, формат движка и целевой размер',
      () async {
        final source = await makeImage('pic.png');
        final badQuality = await enqueue('image.convert', <String, Object?>{
          'source': source.path,
          'quality': 150,
        });
        final badJob = await _awaitFinished(database, badQuality);
        expect(badJob.status, JobStatus.failed);
        expect(badJob.error, contains('Качество должно быть'));

        final callsBefore = engine.calls.length;
        final badFormat = await enqueue('image.convert', <String, Object?>{
          'source': source.path,
          'format': 'bmp',
        });
        final badFormatJob = await _awaitFinished(database, badFormat);
        expect(badFormatJob.status, JobStatus.failed);
        expect(badFormatJob.error, contains('не поддерживается'));
        expect(badFormatJob.error, contains('jpg, png, webp'));
        expect(engine.calls.length, callsBefore);
        expect(
          inputDir.listSync().map((entity) => p.basename(entity.path)).toList(),
          <String>['pic.png'],
        );

        final noSize = await enqueue('image.toSize', <String, Object?>{
          'source': source.path,
        });
        final noSizeJob = await _awaitFinished(database, noSize);
        expect(noSizeJob.status, JobStatus.failed);
        expect(noSizeJob.error, contains('maxBytes'));
      },
    );
  });

  group('удаление и редактирование метаданных', () {
    test(
      'stripMetadata: удаляет теги и подбирает кодируемый формат для GIF',
      () async {
        final gif = await makeImage('anim.gif');
        final id = await enqueue('image.stripMetadata', <String, Object?>{
          'source': gif.path,
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final output = outputsFromJobOutput(job.outputJson).single;
        expect(p.basename(output), 'anim_clean.png');
        expect(await gif.readAsBytes(), <int>[1, 2, 3]);
        final stripCall = engine.calls.lastWhere(
          (c) => c['operation'] == 'stripMetadata',
        );
        expect(stripCall['source'], gif.path);
      },
    );

    test(
      'updateMetadata: передаёт все поля, включая удаление тега пустой строкой',
      () async {
        final source = await makeImage(
          'rich.jpg',
          bytes: List<int>.filled(128, 1),
        );
        final id = await enqueue('image.updateMetadata', <String, Object?>{
          'source': source.path,
          'description': 'Описание',
          'artist': '',
          'software': 'OmniForge',
          'dateTime': '2026:12:26 10:00:00',
          'latitude': 55.7558,
          'longitude': 37.6173,
          'removeGps': false,
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final output = outputsFromJobOutput(job.outputJson).single;
        expect(p.basename(output), 'rich_meta.jpg');
        final call = engine.calls.lastWhere(
          (c) => c['operation'] == 'updateMetadata',
        );
        expect(call['description'], 'Описание');
        expect(call['artist'], '');
        expect(call['copyright'], isNull);
        expect(call['software'], 'OmniForge');
        expect(call['dateTime'], '2026:12:26 10:00:00');
        expect(call['latitude'], 55.7558);
        expect(call['longitude'], 37.6173);
        expect(call['removeGps'], isFalse);
      },
    );

    test('updateMetadata: не-JPEG отклоняется до вызова движка', () async {
      final png = await makeImage('pic.png');
      final before = engine.calls.length;
      final pngId = await enqueue('image.updateMetadata', <String, Object?>{
        'source': png.path,
        'description': 'Описание',
      });
      final pngJob = await _awaitFinished(database, pngId);
      expect(pngJob.status, JobStatus.failed);
      expect(pngJob.error, contains('только для JPEG'));
      expect(engine.calls.length, before);
      expect(tempManager.rootDir.listSync(), isEmpty);

      final jpeg = await makeImage('photo.jpeg');
      final jpegId = await enqueue('image.updateMetadata', <String, Object?>{
        'source': jpeg.path,
        'description': 'Описание',
      });
      final jpegJob = await _awaitFinished(database, jpegId);
      expect(jpegJob.status, JobStatus.done, reason: jpegJob.error);
      final call = engine.calls.lastWhere(
        (c) => c['operation'] == 'updateMetadata',
      );
      expect(call['description'], 'Описание');
    });

    test(
      'updateMetadata: удаление GPS и ошибки неполных/пустых изменений',
      () async {
        final source = await makeImage('photo.jpg');
        final removeId = await enqueue(
          'image.updateMetadata',
          <String, Object?>{'source': source.path, 'removeGps': true},
        );
        final removed = await _awaitFinished(database, removeId);
        expect(removed.status, JobStatus.done, reason: removed.error);
        final call = engine.calls.lastWhere(
          (c) => c['operation'] == 'updateMetadata',
        );
        expect(call['removeGps'], isTrue);
        expect(call['latitude'], isNull);

        final partialId = await enqueue(
          'image.updateMetadata',
          <String, Object?>{'source': source.path, 'latitude': 55.0},
        );
        final partial = await _awaitFinished(database, partialId);
        expect(partial.status, JobStatus.failed);
        expect(partial.error, contains('парой'));

        final emptyId = await enqueue('image.updateMetadata', <String, Object?>{
          'source': source.path,
        });
        final empty = await _awaitFinished(database, emptyId);
        expect(empty.status, JobStatus.failed);
        expect(empty.error, contains('Не заданы изменения'));
      },
    );
  });

  group('геометрия и предобработка', () {
    test('resize передаёт режим и процент', () async {
      final source = await makeImage('pic.png');
      final id = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'fill',
        'width': 200,
        'height': 100,
        'allowEnlarge': true,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      expect(
        p.basename(outputsFromJobOutput(job.outputJson).single),
        'pic_resized.png',
      );
      final call = engine.calls.lastWhere((c) => c['operation'] == 'resize');
      expect(call['mode'], 'fill');
      expect(call['width'], 200);
      expect(call['height'], 100);
      expect(call['allowEnlarge'], isTrue);

      final percentId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'percent': 150,
      });
      final percentJob = await _awaitFinished(database, percentId);
      expect(percentJob.status, JobStatus.done, reason: percentJob.error);
      final percentOutput = outputsFromJobOutput(percentJob.outputJson).single;
      expect(p.basename(percentOutput), 'pic_resized_2.png');
      expect(
        engine.calls.lastWhere((c) => c['operation'] == 'resize')['percent'],
        150,
      );

      final badId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'fill',
        'width': 200,
      });
      final bad = await _awaitFinished(database, badId);
      expect(bad.status, JobStatus.failed);
      expect(bad.error, contains('ширину, и высоту'));

      // longSide/shortSide: режим нормализуется, приоритет width, height как запасной.
      final longId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'longside',
        'width': 200,
        'height': 999,
      });
      final longJob = await _awaitFinished(database, longId);
      expect(longJob.status, JobStatus.done, reason: longJob.error);
      final longCall = engine.calls.lastWhere(
        (c) => c['operation'] == 'resize',
      );
      expect(longCall['mode'], 'longSide');
      expect(longCall['width'], 200);
      expect(longCall['height'], 999);
      expect(_metricsOf(longJob)['mode'], 'longSide');
      expect(
        p.basename(outputsFromJobOutput(longJob.outputJson).single),
        'pic_resized_3.png',
      );

      final shortId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'shortSide',
        'height': 150,
      });
      final shortJob = await _awaitFinished(database, shortId);
      expect(shortJob.status, JobStatus.done, reason: shortJob.error);
      final shortCall = engine.calls.lastWhere(
        (c) => c['operation'] == 'resize',
      );
      expect(shortCall['mode'], 'shortSide');
      expect(shortCall['width'], isNull);
      expect(shortCall['height'], 150);

      final sideNoSizeId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'longSide',
      });
      final sideNoSize = await _awaitFinished(database, sideNoSizeId);
      expect(sideNoSize.status, JobStatus.failed);
      expect(sideNoSize.error, contains('укажите ширину или высоту'));

      final sidePercentId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'shortSide',
        'width': 200,
        'percent': 50,
      });
      final sidePercent = await _awaitFinished(database, sidePercentId);
      expect(sidePercent.status, JobStatus.failed);
      expect(sidePercent.error, contains('процент'));

      final unknownId = await enqueue('image.resize', <String, Object?>{
        'source': source.path,
        'mode': 'zoom',
        'width': 200,
      });
      final unknown = await _awaitFinished(database, unknownId);
      expect(unknown.status, JobStatus.failed);
      expect(unknown.error, contains('режим'));
    });

    test('crop и rotate валидируют параметры и нормализуют угол', () async {
      final source = await makeImage('pic.png');
      final cropId = await enqueue('image.crop', <String, Object?>{
        'source': source.path,
        'width': 100,
        'height': 50,
        'x': 5,
        'y': 6,
      });
      final cropJob = await _awaitFinished(database, cropId);
      expect(cropJob.status, JobStatus.done, reason: cropJob.error);
      expect(
        p.basename(outputsFromJobOutput(cropJob.outputJson).single),
        'pic_cropped.png',
      );
      final cropCall = engine.calls.lastWhere((c) => c['operation'] == 'crop');
      expect(cropCall['width'], 100);
      expect(cropCall['height'], 50);
      expect(cropCall['x'], 5);
      expect(cropCall['y'], 6);

      final rotateId = await enqueue('image.rotate', <String, Object?>{
        'source': source.path,
        'degrees': -90,
      });
      final rotateJob = await _awaitFinished(database, rotateId);
      expect(rotateJob.status, JobStatus.done, reason: rotateJob.error);
      expect(
        p.basename(outputsFromJobOutput(rotateJob.outputJson).single),
        'pic_rotated_270.png',
      );
      expect(
        engine.calls.lastWhere((c) => c['operation'] == 'rotate')['degrees'],
        270,
      );

      final invalidCrop = await enqueue('image.crop', <String, Object?>{
        'source': source.path,
        'width': 0,
        'height': 10,
      });
      final invalidJob = await _awaitFinished(database, invalidCrop);
      expect(invalidJob.status, JobStatus.failed);
      expect(invalidJob.error, contains('больше нуля'));
    });

    test('preprocess: deskew + binarize и валидация пустых действий', () async {
      final source = await makeImage('scan.png');
      final id = await enqueue('image.preprocess', <String, Object?>{
        'source': source.path,
        'deskew': true,
        'binarize': true,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'scan_scan.png');
      final ops = engine.calls
          .where(
            (c) => c['operation'] == 'deskew' || c['operation'] == 'binarize',
          )
          .map((c) => c['operation'])
          .toList();
      expect(ops, <String>['deskew', 'binarize']);
      expect(engine.calls.last['target'], endsWith('preprocess_step2_bw.png'));

      final badId = await enqueue('image.preprocess', <String, Object?>{
        'source': source.path,
        'deskew': false,
        'binarize': false,
      });
      final bad = await _awaitFinished(database, badId);
      expect(bad.status, JobStatus.failed);
      expect(bad.error, contains('выберите'));
    });

    test('stitch и contactSheet работают с несколькими файлами', () async {
      final first = await makeImage('a.png');
      final second = await makeImage('b.png');
      final stitchId = await enqueue('image.stitch', <String, Object?>{
        'inputs': <String>[first.path, second.path],
        'horizontal': false,
      });
      final stitchJob = await _awaitFinished(database, stitchId);
      expect(stitchJob.status, JobStatus.done, reason: stitchJob.error);
      expect(
        p.basename(outputsFromJobOutput(stitchJob.outputJson).single),
        'a_stitched_v.png',
      );
      final stitchCall = engine.calls.lastWhere(
        (c) => c['operation'] == 'stitch',
      );
      expect((stitchCall['inputs'] as List).length, 2);
      expect(stitchCall['horizontal'], isFalse);

      final sheetId = await enqueue('image.contactSheet', <String, Object?>{
        'inputs': <String>[first.path, second.path],
        'columns': 3,
        'tileSize': 200,
      });
      final sheetJob = await _awaitFinished(database, sheetId);
      expect(sheetJob.status, JobStatus.done, reason: sheetJob.error);
      expect(
        p.basename(outputsFromJobOutput(sheetJob.outputJson).single),
        'a_sheet.png',
      );
      final sheetCall = engine.calls.lastWhere(
        (c) => c['operation'] == 'contactSheet',
      );
      expect(sheetCall['columns'], 3);
      expect(sheetCall['tileSize'], 200);

      final tooFewId = await enqueue('image.stitch', <String, Object?>{
        'inputs': <String>[first.path],
      });
      final tooFew = await _awaitFinished(database, tooFewId);
      expect(tooFew.status, JobStatus.failed);
      expect(tooFew.error, contains('не менее 2'));
    });
  });

  group('image.split', () {
    test(
      'режет 4×4 на 2×2: имена, квадранты, метрики, исходник не тронут',
      () async {
        final source = await makeImage(
          'sheet.png',
          bytes: img.encodePng(_quadrantPixels()),
        );
        final sourceBytes = await source.readAsBytes();
        final id = await enqueue('image.split', <String, Object?>{
          'source': source.path,
          'rows': 2,
          'columns': 2,
          'format': 'png',
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final outputs = outputsFromJobOutput(job.outputJson);
        expect(outputs.map((path) => p.basename(path)).toList(), <String>[
          'sheet_split_r1_c1.png',
          'sheet_split_r1_c2.png',
          'sheet_split_r2_c1.png',
          'sheet_split_r2_c2.png',
        ]);
        final expectedColors = <List<int>>[
          <int>[200, 30, 40],
          <int>[20, 180, 50],
          <int>[30, 50, 200],
          <int>[220, 220, 210],
        ];
        var totalOut = 0;
        for (var i = 0; i < outputs.length; i++) {
          final file = File(outputs[i]);
          expect(file.existsSync(), isTrue);
          totalOut += await file.length();
          final decoded = img.decodeImage(await file.readAsBytes())!;
          expect(decoded.width, 2);
          expect(decoded.height, 2);
          for (var y = 0; y < 2; y++) {
            for (var x = 0; x < 2; x++) {
              expect(_rgbAt(decoded, x, y), expectedColors[i]);
            }
          }
        }
        expect(await source.readAsBytes(), sourceBytes);
        expect(job.bytesIn, sourceBytes.length);
        expect(job.bytesOut, totalOut);
        final metrics = _metricsOf(job);
        expect(metrics['tiles'], 4);
        expect(metrics['rows'], 2);
        expect(metrics['columns'], 2);
        expect(metrics['format'], 'png');
        expect(metrics['extension'], 'png');
        expect(metrics['source_width'], 4);
        expect(metrics['source_height'], 4);
        expect(metrics['widths'], <int>[2, 2]);
        expect(metrics['heights'], <int>[2, 2]);
        expect(metrics['tile_sizes'], <String>['2x2', '2x2', '2x2', '2x2']);
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
    );

    test('повторный запуск не перезаписывает существующие фрагменты', () async {
      final source = await makeImage(
        'sheet.png',
        bytes: img.encodePng(_quadrantPixels()),
      );
      final firstId = await enqueue('image.split', <String, Object?>{
        'source': source.path,
        'rows': 2,
        'columns': 2,
        'format': 'png',
      });
      final first = await _awaitFinished(database, firstId);
      expect(first.status, JobStatus.done, reason: first.error);
      final firstOutputs = outputsFromJobOutput(first.outputJson);
      final firstBytes = <List<int>>[
        for (final path in firstOutputs) await File(path).readAsBytes(),
      ];

      final secondId = await enqueue('image.split', <String, Object?>{
        'source': source.path,
        'rows': 2,
        'columns': 2,
        'format': 'png',
      });
      final second = await _awaitFinished(database, secondId);
      expect(second.status, JobStatus.done, reason: second.error);
      final secondOutputs = outputsFromJobOutput(second.outputJson);
      expect(secondOutputs.map((path) => p.basename(path)).toList(), <String>[
        'sheet_split_r1_c1_2.png',
        'sheet_split_r1_c2_2.png',
        'sheet_split_r2_c1_2.png',
        'sheet_split_r2_c2_2.png',
      ]);
      for (var i = 0; i < firstOutputs.length; i++) {
        expect(await File(firstOutputs[i]).readAsBytes(), firstBytes[i]);
        expect(File(secondOutputs[i]).existsSync(), isTrue);
      }
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('нечётные размеры, проценты и outputDir', () async {
      final source = await makeImage(
        'odd.png',
        bytes: img.encodePng(_gradientPixels(10, 5)),
      );
      final outputDir = p.join(sandbox.path, 'out', 'split');
      final id = await enqueue('image.split', <String, Object?>{
        'source': source.path,
        'rows': 2,
        'columns': 3,
        'rowPercentages': <double>[40, 60],
        'columnPercentages': <double>[20, 30, 50],
        'format': 'png',
        'outputDir': outputDir,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final outputs = outputsFromJobOutput(job.outputJson);
      expect(outputs, hasLength(6));
      final expectedNames = <String>[
        'odd_split_r1_c1.png',
        'odd_split_r1_c2.png',
        'odd_split_r1_c3.png',
        'odd_split_r2_c1.png',
        'odd_split_r2_c2.png',
        'odd_split_r2_c3.png',
      ];
      final expectedSizes = <(int, int)>[
        (2, 2),
        (3, 2),
        (5, 2),
        (2, 3),
        (3, 3),
        (5, 3),
      ];
      for (var i = 0; i < outputs.length; i++) {
        expect(p.dirname(outputs[i]), Directory(outputDir).absolute.path);
        expect(p.basename(outputs[i]), expectedNames[i]);
        final decoded = img.decodeImage(await File(outputs[i]).readAsBytes())!;
        expect(decoded.width, expectedSizes[i].$1);
        expect(decoded.height, expectedSizes[i].$2);
      }
      final metrics = _metricsOf(job);
      expect(metrics['widths'], <int>[2, 3, 5]);
      expect(metrics['heights'], <int>[2, 3]);
      expect(metrics['tiles'], 6);
      // Исходник рядом с собой не создал лишних файлов.
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>['odd.png'],
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test(
      'EXIF Orientation=6: фрагменты прямые (2×4 → две части 2×2)',
      () async {
        final source = await makeImage(
          'oriented.jpg',
          bytes: _exifOrientedJpeg(),
        );
        final id = await enqueue('image.split', <String, Object?>{
          'source': source.path,
          'rows': 2,
          'columns': 1,
          'format': 'png',
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final outputs = outputsFromJobOutput(job.outputJson);
        expect(outputs.map((path) => p.basename(path)).toList(), <String>[
          'oriented_split_r1_c1.png',
          'oriented_split_r2_c1.png',
        ]);
        final top = img.decodeImage(await File(outputs[0]).readAsBytes())!;
        final bottom = img.decodeImage(await File(outputs[1]).readAsBytes())!;
        expect(top.width, 2);
        expect(top.height, 2);
        expect(bottom.width, 2);
        expect(bottom.height, 2);
        final topRgb = _rgbAt(top, 0, 0);
        final bottomRgb = _rgbAt(bottom, 0, 0);
        expect(topRgb[0], greaterThan(180));
        expect(topRgb[2], lessThan(80));
        expect(bottomRgb[2], greaterThan(180));
        expect(bottomRgb[0], lessThan(80));
        final metrics = _metricsOf(job);
        expect(metrics['source_width'], 2);
        expect(metrics['source_height'], 4);
        expect(metrics['tile_sizes'], <String>['2x2', '2x2']);
      },
    );

    test('jpg + quality: расширение и валидный JPEG', () async {
      final source = await makeImage(
        'photo.png',
        bytes: img.encodePng(_gradientPixels(16, 16)),
      );
      final id = await enqueue('image.split', <String, Object?>{
        'source': source.path,
        'rows': 2,
        'columns': 2,
        'format': 'jpg',
        'quality': 80,
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final outputs = outputsFromJobOutput(job.outputJson);
      expect(outputs, hasLength(4));
      expect(outputs.map((path) => p.basename(path)).toList(), <String>[
        'photo_split_r1_c1.jpg',
        'photo_split_r1_c2.jpg',
        'photo_split_r2_c1.jpg',
        'photo_split_r2_c2.jpg',
      ]);
      final bytes = await File(outputs.first).readAsBytes();
      expect(bytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      final decoded = img.decodeImage(bytes)!;
      expect(decoded.width, 8);
      expect(decoded.height, 8);
      final metrics = _metricsOf(job);
      expect(metrics['format'], 'jpg');
      expect(metrics['quality'], 80);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров и понятные ошибки', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_gradientPixels(8, 8)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3, 4]);
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path, 'columns': 2}, 'строк'),
        (
          <String, Object?>{'source': source.path, 'rows': 1, 'columns': 1},
          'одновременно',
        ),
        (
          <String, Object?>{'source': source.path, 'rows': 21, 'columns': 2},
          '1–20',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'rows': 2,
            'columns': 2,
            'rowPercentages': <double>[50],
          },
          'rowPercentages',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'rows': 2,
            'columns': 2,
            'columnPercentages': <double>[0, 100],
          },
          'положительными',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'rows': 2,
            'columns': 2,
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'rows': 2,
            'columns': 2,
            'quality': 150,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'rows': 2,
            'columns': 2,
          },
          'не найден',
        ),
        (
          <String, Object?>{'source': broken.path, 'rows': 2, 'columns': 2},
          'декодировать',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expectedMessage) = cases[i];
        final id = await enqueue('image.split', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expectedMessage), reason: 'случай $i');
      }
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toSet(),
        <String>{'pic.png', 'broken.png'},
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('отмена до обработки и после offload не оставляет файлов', () async {
      final source = await makeImage(
        'cancel.png',
        bytes: img.encodePng(_quadrantPixels()),
      );
      final preCancelled = CancellationToken()..cancel('Тестовая отмена');
      await expectLater(
        queue.runInline('image.split', <String, Object?>{
          'source': source.path,
          'rows': 2,
          'columns': 2,
          'format': 'png',
        }, cancel: preCancelled),
        throwsA(isA<CancelledException>()),
      );

      final token = CancellationToken();
      final cancelQueue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 1,
        cpuExecutor: _CancelAfterExecutor(token),
      );
      addTearDown(cancelQueue.dispose);
      registerImageJobHandlers(cancelQueue, engine);
      await expectLater(
        cancelQueue.runInline('image.split', <String, Object?>{
          'source': source.path,
          'rows': 2,
          'columns': 2,
          'format': 'png',
        }, cancel: token),
        throwsA(isA<CancelledException>()),
      );
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>['cancel.png'],
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('image.adjust', () {
    test(
      'invert: результат, уникальное имя, метрики, исходник не тронут',
      () async {
        final source = await makeImage(
          'photo.png',
          bytes: img.encodePng(_quadrantPixels()),
        );
        final sourceBytes = await source.readAsBytes();
        final id = await enqueue('image.adjust', <String, Object?>{
          'source': source.path,
          'preset': 'invert',
          'format': 'png',
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final outputs = outputsFromJobOutput(job.outputJson);
        expect(outputs, hasLength(1));
        expect(p.basename(outputs.single), 'photo_adjusted.png');
        final decoded = img.decodeImage(
          await File(outputs.single).readAsBytes(),
        )!;
        expect(decoded.width, 4);
        expect(decoded.height, 4);
        expect(_rgbAt(decoded, 0, 0), <int>[55, 225, 215]);
        expect(_rgbAt(decoded, 3, 0), <int>[235, 75, 205]);
        expect(await source.readAsBytes(), sourceBytes);
        expect(job.bytesIn, sourceBytes.length);
        expect(job.bytesOut, await File(outputs.single).length());
        final metrics = _metricsOf(job);
        expect(metrics['preset'], 'invert');
        expect(metrics['format'], 'png');
        expect(metrics['extension'], 'png');
        expect(metrics['width'], 4);
        expect(metrics['height'], 4);
        expect(metrics['brightness'], isNull);
        expect(tempManager.rootDir.listSync(), isEmpty);

        final secondId = await enqueue('image.adjust', <String, Object?>{
          'source': source.path,
          'preset': 'grayscale',
        });
        final second = await _awaitFinished(database, secondId);
        expect(second.status, JobStatus.done, reason: second.error);
        final secondOutput = outputsFromJobOutput(second.outputJson).single;
        expect(p.basename(secondOutput), 'photo_adjusted_2.png');
        final firstBytes = await File(outputs.single).readAsBytes();
        expect(img.decodeImage(firstBytes)!.getPixel(0, 0).r.toInt(), 55);
        final secondDecoded = img.decodeImage(
          await File(secondOutput).readAsBytes(),
        )!;
        final pixel = secondDecoded.getPixel(0, 0);
        expect(pixel.r, pixel.g);
        expect(pixel.g, pixel.b);
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
    );

    test(
      'EXIF Orientation=6: коррекция применяется к прямому кадру 2×4',
      () async {
        final source = await makeImage(
          'oriented.jpg',
          bytes: _exifOrientedJpeg(),
        );
        final id = await enqueue('image.adjust', <String, Object?>{
          'source': source.path,
          'preset': 'grayscale',
          'format': 'png',
        });
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final output = outputsFromJobOutput(job.outputJson).single;
        expect(p.basename(output), 'oriented_adjusted.png');
        final decoded = img.decodeImage(await File(output).readAsBytes())!;
        expect(decoded.width, 2);
        expect(decoded.height, 4);
        final top = _rgbAt(decoded, 0, 0);
        final bottom = _rgbAt(decoded, 0, 3);
        expect(top[0], greaterThan(bottom[0] + 20));
        expect(top[1], top[0]);
        expect(top[2], top[0]);
        final metrics = _metricsOf(job);
        expect(metrics['width'], 2);
        expect(metrics['height'], 4);
      },
    );

    test('ручные параметры, keep для JPEG и явный webp', () async {
      final source = await makeImage(
        'manual.png',
        bytes: img.encodePng(_gradientPixels(16, 16)),
      );
      final id = await enqueue('image.adjust', <String, Object?>{
        'source': source.path,
        'brightness': 25,
        'contrast': -10,
        'saturation': 0,
        'gamma': 0.8,
        'exposure': 0.5,
        'hue': 15,
        'format': 'png',
      });
      final job = await _awaitFinished(database, id);
      expect(job.status, JobStatus.done, reason: job.error);
      final output = outputsFromJobOutput(job.outputJson).single;
      expect(p.basename(output), 'manual_adjusted.png');
      final decoded = img.decodeImage(await File(output).readAsBytes())!;
      expect(_rgbAt(decoded, 5, 5), isNot(<int>[50, 100, 128]));
      final metrics = _metricsOf(job);
      expect(metrics['preset'], 'none');
      expect(metrics['brightness'], 25);
      expect(metrics['contrast'], -10);
      expect(metrics['saturation'], 0);
      expect(metrics['gamma'], 0.8);
      expect(metrics['exposure'], 0.5);
      expect(metrics['hue'], 15);
      expect(metrics['format'], 'png');

      final jpegSource = await makeImage(
        'photo.jpg',
        bytes: img.encodeJpg(_gradientPixels(16, 16), quality: 90),
      );
      final keepId = await enqueue('image.adjust', <String, Object?>{
        'source': jpegSource.path,
        'preset': 'grayscale',
        'format': 'keep',
      });
      final keepJob = await _awaitFinished(database, keepId);
      expect(keepJob.status, JobStatus.done, reason: keepJob.error);
      final keepOutput = outputsFromJobOutput(keepJob.outputJson).single;
      expect(p.basename(keepOutput), 'photo_adjusted.jpg');
      final keepBytes = await File(keepOutput).readAsBytes();
      expect(keepBytes.sublist(0, 3), <int>[0xFF, 0xD8, 0xFF]);
      expect(img.decodeImage(keepBytes)!.width, 16);
      final keepMetrics = _metricsOf(keepJob);
      expect(keepMetrics['format'], 'jpg');
      expect(keepMetrics['extension'], 'jpg');

      final webpId = await enqueue('image.adjust', <String, Object?>{
        'source': source.path,
        'preset': 'sepia',
        'format': 'webp',
        'quality': 75,
      });
      final webpJob = await _awaitFinished(database, webpId);
      expect(webpJob.status, JobStatus.done, reason: webpJob.error);
      final webpOutput = outputsFromJobOutput(webpJob.outputJson).single;
      expect(p.basename(webpOutput), 'manual_adjusted.webp');
      final webpBytes = await File(webpOutput).readAsBytes();
      expect(String.fromCharCodes(webpBytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(webpBytes.sublist(8, 12)), 'WEBP');
      expect(img.decodeImage(webpBytes)!.height, 16);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация пресета, диапазонов, формата и исходника', () async {
      final source = await makeImage(
        'pic.png',
        bytes: img.encodePng(_gradientPixels(8, 8)),
      );
      final broken = await makeImage('broken.png', bytes: <int>[1, 2, 3]);
      final psdNamed = await makeImage(
        'scan.psd',
        bytes: img.encodePng(_gradientPixels(4, 4)),
      );
      final cases = <(Map<String, Object?>, String)>[
        (<String, Object?>{'source': source.path}, 'Не заданы параметры'),
        (<String, Object?>{'source': source.path, 'preset': 'disco'}, 'пресет'),
        (
          <String, Object?>{'source': source.path, 'brightness': 150},
          'Яркость',
        ),
        (
          <String, Object?>{'source': source.path, 'contrast': 101},
          'Контрастность',
        ),
        (
          <String, Object?>{'source': source.path, 'saturation': -0.5},
          'Насыщенность',
        ),
        (<String, Object?>{'source': source.path, 'gamma': 0.01}, 'Гамма'),
        (<String, Object?>{'source': source.path, 'exposure': 3}, 'Экспозиция'),
        (<String, Object?>{'source': source.path, 'hue': 200}, 'Оттенок'),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'invert',
            'quality': 0,
          },
          'Качество',
        ),
        (
          <String, Object?>{
            'source': source.path,
            'preset': 'invert',
            'format': 'bmp',
          },
          'не поддерживается',
        ),
        (
          <String, Object?>{
            'source': psdNamed.path,
            'preset': 'invert',
            'format': 'keep',
          },
          'psd',
        ),
        (
          <String, Object?>{'source': broken.path, 'preset': 'invert'},
          'декодировать',
        ),
        (
          <String, Object?>{
            'source': p.join(inputDir.path, 'missing.png'),
            'preset': 'invert',
          },
          'не найден',
        ),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (input, expectedMessage) = cases[i];
        final id = await enqueue('image.adjust', input);
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.failed, reason: 'случай $i');
        expect(job.error, contains(expectedMessage), reason: 'случай $i');
      }
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toSet(),
        <String>{'pic.png', 'broken.png', 'scan.psd'},
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('отмена до обработки и после offload не оставляет файлов', () async {
      final source = await makeImage(
        'cancel.png',
        bytes: img.encodePng(_quadrantPixels()),
      );
      final preCancelled = CancellationToken()..cancel('Тестовая отмена');
      await expectLater(
        queue.runInline('image.adjust', <String, Object?>{
          'source': source.path,
          'preset': 'invert',
          'format': 'png',
        }, cancel: preCancelled),
        throwsA(isA<CancelledException>()),
      );

      final token = CancellationToken();
      final cancelQueue = JobQueueService(
        database: database,
        tempFileManager: tempManager,
        maxConcurrent: 1,
        cpuExecutor: _CancelAfterExecutor(token),
      );
      addTearDown(cancelQueue.dispose);
      registerImageJobHandlers(cancelQueue, engine);
      await expectLater(
        cancelQueue.runInline('image.adjust', <String, Object?>{
          'source': source.path,
          'preset': 'invert',
          'format': 'png',
        }, cancel: token),
        throwsA(isA<CancelledException>()),
      );
      expect(
        inputDir.listSync().map((entity) => p.basename(entity.path)).toList(),
        <String>['cancel.png'],
      );
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });

  group('Реальный ImageMagick (если установлен)', () {
    final realPaths = SidecarPaths.locate();
    final hasMagick =
        Platform.isWindows &&
        File(realPaths.executablePath('magick.exe')).existsSync();

    test(
      'E2E задания: генерация PNG → сжатие до 20 КБ → результат валиден и temp очищен',
      () async {
        final realEngine = ImageMagickEngine(paths: realPaths);
        final realQueue = JobQueueService(
          database: database,
          tempFileManager: tempManager,
          maxConcurrent: 1,
        );
        addTearDown(realQueue.dispose);
        registerImageJobHandlers(realQueue, realEngine);

        final source = await makeImage('gradient.png');
        final magickPath = realPaths.executablePath('magick.exe');
        final runner = const ProcessRunner();
        final generated = await runner.run(
          ProcessRequest(
            executable: magickPath,
            arguments: <String>[
              '-size',
              '640x480',
              'gradient:#1e3a8a-#fef3c7',
              '-quality',
              '95',
              source.path,
            ],
          ),
        );
        expect(generated.success, isTrue, reason: generated.stderr);

        final id = await realQueue.enqueue(
          JobRequest(
            kind: 'image.toSize',
            input: <String, Object?>{
              'source': source.path,
              'maxBytes': 20 * 1024,
              'format': 'jpg',
            },
            id: 'real_to_size',
          ),
        );
        final job = await _awaitFinished(database, id);
        expect(job.status, JobStatus.done, reason: job.error);
        final output = outputsFromJobOutput(job.outputJson).single;
        expect(p.basename(output), 'gradient_compressed.jpg');
        final length = await File(output).length();
        expect(length, lessThanOrEqualTo(20 * 1024));
        expect(length, greaterThan(1024));
        final resultInfo = await realEngine.identify(File(output));
        expect(resultInfo.format, 'JPEG');
        expect(await source.exists(), isTrue);
        expect(tempManager.rootDir.listSync(), isEmpty);
      },
      skip: hasMagick
          ? false
          : 'ImageMagick не установлен (scripts/fetch_engines.ps1)',
    );
  });

  group('AndroidImageCodecEngine: режимы longSide/shortSide', () {
    const channel = MethodChannel('test/image_tools_side');
    late Directory sideSandbox;
    late List<MethodCall> sideCalls;
    late AndroidImageCodecEngine androidEngine;

    setUp(() async {
      sideSandbox = await Directory.systemTemp.createTemp(
        'omniforge_android_side_',
      );
      sideCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            sideCalls.add(call);
            final args = (call.arguments as Map).cast<String, Object?>();
            switch (call.method) {
              case 'resize':
                return args['target'];
              case 'identify':
                return <String, Object?>{
                  'format': 'HEIC',
                  'width': 640,
                  'height': 480,
                  'depth': 8,
                  'colorspace': 'sRGB',
                  'metadata': <String, Object?>{'exif:Orientation': '6'},
                };
              default:
                return null;
            }
          });
      androidEngine = AndroidImageCodecEngine(
        channel: channel,
        isAndroidOverride: true,
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (await sideSandbox.exists()) {
        await sideSandbox.delete(recursive: true);
      }
    });

    Future<File> writePng(String name, int width, int height) async {
      final image = img.Image(width: width, height: height, numChannels: 3);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          image.setPixelRgb(x, y, 10, 20, 30);
        }
      }
      final file = File(p.join(sideSandbox.path, name));
      await file.writeAsBytes(img.encodePng(image), flush: true);
      return file;
    }

    test(
      'вычисляет точные размеры longSide/shortSide через package:image',
      () async {
        final source = await writePng('photo.png', 640, 480);
        final longTarget = File(p.join(sideSandbox.path, 'long.png'));
        await androidEngine.resize(
          source,
          longTarget,
          width: 320,
          mode: 'longSide',
        );
        var resizeArgs = (sideCalls.last.arguments as Map)
            .cast<String, Object?>();
        expect(sideCalls.last.method, 'resize');
        expect(resizeArgs['width'], 320);
        expect(resizeArgs['height'], 240);
        expect(resizeArgs['mode'], 'fill');
        expect(resizeArgs['allowEnlarge'], isTrue);
        expect(resizeArgs['percent'], isNull);

        final shortTarget = File(p.join(sideSandbox.path, 'short.png'));
        await androidEngine.resize(
          source,
          shortTarget,
          width: 160,
          mode: 'shortSide',
        );
        resizeArgs = (sideCalls.last.arguments as Map).cast<String, Object?>();
        expect(resizeArgs['width'], 213);
        expect(resizeArgs['height'], 160);
        expect(resizeArgs['mode'], 'fill');

        // Приоритет width и allowEnlarge=false (без увеличения).
        await androidEngine.resize(
          source,
          longTarget,
          width: 800,
          height: 100,
          mode: 'longSide',
        );
        resizeArgs = (sideCalls.last.arguments as Map).cast<String, Object?>();
        expect(resizeArgs['width'], 640);
        expect(resizeArgs['height'], 480);

        final before = sideCalls.length;
        await expectLater(
          androidEngine.resize(source, longTarget, mode: 'longSide'),
          throwsA(isA<EngineException>()),
        );
        await expectLater(
          androidEngine.resize(
            source,
            longTarget,
            width: 320,
            percent: 50,
            mode: 'longSide',
          ),
          throwsA(isA<EngineException>()),
        );
        expect(sideCalls.length, before);
      },
    );

    test('фолбэк на нативный identify с EXIF-ориентацией для HEIC', () async {
      final source = File(p.join(sideSandbox.path, 'photo.heic'));
      await source.writeAsBytes(const <int>[1, 2, 3, 4], flush: true);
      final target = File(p.join(sideSandbox.path, 'heic_long.png'));
      await androidEngine.resize(source, target, width: 240, mode: 'longSide');
      expect(sideCalls.map((call) => call.method).toList(), <String>[
        'identify',
        'resize',
      ]);
      final resizeArgs = (sideCalls.last.arguments as Map)
          .cast<String, Object?>();
      // Ориентация 6 поворачивает 640x480 в 480x640; длинная сторона 240.
      expect(resizeArgs['width'], 180);
      expect(resizeArgs['height'], 240);
      expect(resizeArgs['mode'], 'fill');
    });

    test('вне Android режимы longSide/shortSide отклоняются', () async {
      final source = await writePng('desktop.png', 100, 50);
      final desktopEngine = AndroidImageCodecEngine(
        channel: channel,
        isAndroidOverride: false,
      );
      await expectLater(
        desktopEngine.resize(
          source,
          File(p.join(sideSandbox.path, 'out.png')),
          width: 50,
          mode: 'longSide',
        ),
        throwsA(isA<EngineException>()),
      );
    });
  });
}
