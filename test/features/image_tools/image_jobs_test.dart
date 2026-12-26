import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/process_runner.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/image/imagemagick_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/image_tools/image_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_image_engine.dart';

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

    test('валидация параметров: качество и целевой размер', () async {
      final source = await makeImage('pic.png');
      final badQuality = await enqueue('image.convert', <String, Object?>{
        'source': source.path,
        'quality': 150,
      });
      final badJob = await _awaitFinished(database, badQuality);
      expect(badJob.status, JobStatus.failed);
      expect(badJob.error, contains('Качество должно быть'));

      final noSize = await enqueue('image.toSize', <String, Object?>{
        'source': source.path,
      });
      final noSizeJob = await _awaitFinished(database, noSize);
      expect(noSizeJob.status, JobStatus.failed);
      expect(noSizeJob.error, contains('maxBytes'));
    });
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
}
