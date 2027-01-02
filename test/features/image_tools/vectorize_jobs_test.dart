import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:omniforge/core/image/svg_vectorizer.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/python/python_sidecar.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/image_tools/vectorize_jobs.dart';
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

List<String> _outputs(Job job) {
  final decoded = jsonDecode(job.outputJson!) as Map<String, dynamic>;
  final outputs = decoded['outputs'];
  if (outputs is! List) return const <String>[];
  return outputs.map((item) => '$item').toList(growable: false);
}

Map<String, Object?> _metrics(Job job) {
  final decoded = jsonDecode(job.outputJson!) as Map<String, dynamic>;
  final metrics = decoded['metrics'];
  if (metrics is! Map) return const <String, Object?>{};
  return Map<String, Object?>.from(metrics);
}

Future<Job> _awaitFinished(AppDatabase database, String jobId) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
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
  late JobQueueService queue;
  late SvgVectorizer vectorizer;
  var idCounter = 0;

  Future<File> makeImage(String name, {List<int>? bytes}) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes ?? _shapePng());
    return file;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'vec_job_${idCounter++}'),
    );
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp(
      'omniforge_vectorize_jobs_',
    );
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    vectorizer = SvgVectorizer();
    registerVectorizeJobHandlers(queue, vectorizer: vectorizer);
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  group('image.vectorize', () {
    test('векторизация PNG → SVG с метриками и уникальным именем', () async {
      final probeDir = Directory(p.join(sandbox.path, 'probe'))
        ..createSync(recursive: true);
      if (!await vectorizer.isAvailable(workDir: probeDir)) {
        markTestSkipped('Движок векторизации (OpenCV/NumPy) недоступен');
        return;
      }
      final source = await makeImage('scheme.png');
      final sourceBytes = await source.readAsBytes();

      final firstId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
        'colors': 4,
        'tolerance': 1.0,
      });
      final first = await _awaitFinished(database, firstId);
      expect(first.status, JobStatus.done, reason: first.error);
      final firstOutputs = _outputs(first);
      expect(firstOutputs, hasLength(1));
      expect(p.basename(firstOutputs.single), 'scheme.svg');
      final firstFile = File(firstOutputs.single);
      expect(firstFile.existsSync(), isTrue);
      expect(await source.readAsBytes(), sourceBytes);
      expect(first.bytesIn, sourceBytes.length);
      expect(first.bytesOut, await firstFile.length());
      final svg = await firstFile.readAsString(encoding: utf8);
      expect(svg, startsWith('<svg'));
      expect(svg, contains('<path'));
      expect(svg, contains('fill-rule="evenodd"'));
      final fills = RegExp(r'fill="(#[0-9a-fA-F]{6})"')
          .allMatches(svg)
          .map((match) => match.group(1)!)
          .toSet();
      expect(fills.length, lessThanOrEqualTo(4));
      final metrics = _metrics(first);
      expect(metrics['colors'], 4);
      expect(metrics['used_colors'], lessThanOrEqualTo(4));
      expect(metrics['tolerance'], 1.0);
      expect(metrics['width'], 80);
      expect(metrics['height'], 80);
      expect(metrics['paths'], greaterThanOrEqualTo(1));
      expect(metrics['bytes_in'], sourceBytes.length);
      expect(metrics['bytes_out'], await firstFile.length());
      expect(metrics['engine'], 'cv2-contours');
      expect(metrics['transparent_background'], isFalse);
      expect(tempManager.rootDir.listSync(), isEmpty);

      final secondId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
        'colors': 4,
        'tolerance': 1.0,
        'transparentBackground': true,
      });
      final second = await _awaitFinished(database, secondId);
      expect(second.status, JobStatus.done, reason: second.error);
      final secondOutput = _outputs(second).single;
      expect(p.basename(secondOutput), 'scheme_2.svg');
      final secondSvg = await File(secondOutput).readAsString(encoding: utf8);
      expect(secondSvg, startsWith('<svg'));
      expect(secondSvg, isNot(contains('<rect')));
      expect(_metrics(second)['transparent_background'], isTrue);
      expect(tempManager.rootDir.listSync(), isEmpty);
    });

    test('валидация параметров и недоступный движок', () async {
      final badExt = await makeImage('bad.gif', bytes: <int>[1, 2, 3]);
      final badExtId = await enqueue('image.vectorize', <String, Object?>{
        'source': badExt.path,
      });
      final badExtJob = await _awaitFinished(database, badExtId);
      expect(badExtJob.status, JobStatus.failed);
      expect(badExtJob.error, contains('не поддерживается'));

      final missingId = await enqueue('image.vectorize', <String, Object?>{
        'source': p.join(inputDir.path, 'missing.png'),
      });
      final missingJob = await _awaitFinished(database, missingId);
      expect(missingJob.status, JobStatus.failed);
      expect(missingJob.error, contains('не найден'));

      final source = await makeImage('bad_params.png');
      final colorsId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
        'colors': 1,
      });
      final colorsJob = await _awaitFinished(database, colorsId);
      expect(colorsJob.status, JobStatus.failed);
      expect(colorsJob.error, contains('от 2 до 32'));

      final toleranceId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
        'tolerance': 12,
      });
      final toleranceJob = await _awaitFinished(database, toleranceId);
      expect(toleranceJob.status, JobStatus.failed);
      expect(toleranceJob.error, contains('от 0 до 10'));

      final badToleranceId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
        'tolerance': 'abc',
      });
      final badToleranceJob = await _awaitFinished(database, badToleranceId);
      expect(badToleranceJob.status, JobStatus.failed);
      expect(badToleranceJob.error, contains('Некорректное числовое значение'));

      registerVectorizeJobHandlers(
        queue,
        vectorizer: SvgVectorizer(
          sidecar: PythonSidecar(
            executableOverride: 'omniforge-missing-interpreter-xyz',
          ),
        ),
      );
      final unavailableId = await enqueue('image.vectorize', <String, Object?>{
        'source': source.path,
      });
      final unavailableJob = await _awaitFinished(database, unavailableId);
      expect(unavailableJob.status, JobStatus.failed);
      expect(unavailableJob.error, contains('недоступна'));
      expect(tempManager.rootDir.listSync(), isEmpty);
    });
  });
}
