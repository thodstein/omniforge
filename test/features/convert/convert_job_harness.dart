import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/media/media_engine.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/convert/convert_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_image_engine.dart';
import '../../support/fake_stage5_engines.dart';

/// Фейковый медиа-движок с поддержкой дополнительных опций `convert.file`
/// (`frameRate`/`sampleRate`) через [MediaConvertTuningSupport].
class HarnessMediaEngine extends FakeMediaEngine
    implements MediaConvertTuningSupport {
  @override
  Future<File> convertWithTuning(
    File source,
    File target, {
    String? videoCodec,
    String? audioCodec,
    int? crf,
    String? preset,
    int? audioBitrateKbps,
    int? width,
    int? height,
    bool copyVideo = false,
    bool copyAudio = false,
    Duration? start,
    Duration? duration,
    bool fastStart = true,
    double? frameRate,
    int? sampleRate,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final result = await convert(
      source,
      target,
      videoCodec: videoCodec,
      audioCodec: audioCodec,
      crf: crf,
      preset: preset,
      audioBitrateKbps: audioBitrateKbps,
      width: width,
      height: height,
      copyVideo: copyVideo,
      copyAudio: copyAudio,
      start: start,
      duration: duration,
      fastStart: fastStart,
      cancel: cancel,
      onProgress: onProgress,
    );
    final call = calls.lastWhere((entry) => entry['operation'] == 'convert');
    call['frameRate'] = frameRate;
    call['sampleRate'] = sampleRate;
    return result;
  }
}

Map<String, Object?> jobResult(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String, Object?>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry('$key', value));
    }
  } on FormatException {
    return const <String, Object?>{};
  }
  return const <String, Object?>{};
}

List<String> jobOutputs(Job job) {
  final raw = jobResult(job)['outputs'];
  if (raw is! List) return const <String>[];
  return raw.map((item) => '$item').toList(growable: false);
}

Map<String, Object?> jobMetrics(Job job) {
  final raw = jobResult(job)['metrics'];
  if (raw is! Map) return const <String, Object?>{};
  return raw.map((key, value) => MapEntry('$key', value));
}

class ConvertJobHarness {
  ConvertJobHarness._({
    required this.sandbox,
    required this.inputDir,
    required this.tempManager,
    required this.database,
    required this.queue,
    required this.libreOffice,
    required this.pandoc,
    required this.djvuLibre,
    required this.media,
    required this.archive,
    required this.whisper,
    required this.image,
  });

  final Directory sandbox;
  final Directory inputDir;
  final TempFileManager tempManager;
  final AppDatabase database;
  final JobQueueService queue;
  final FakeDocumentConvertEngine libreOffice;
  final FakeDocumentConvertEngine pandoc;
  final FakeDocumentConvertEngine djvuLibre;
  final FakeMediaEngine media;
  final FakeArchiveEngine archive;
  final FakeWhisperEngine whisper;
  final FakeImageEngine image;

  int _counter = 0;

  static Future<ConvertJobHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_stage5_jobs_',
    );
    final inputDir = Directory(p.join(sandbox.path, 'input'));
    await inputDir.create(recursive: true);
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final database = AppDatabase.memory();
    final libreOffice = FakeDocumentConvertEngine(id: 'libreoffice');
    final pandoc = FakeDocumentConvertEngine(
      id: 'pandoc',
      targetFormats: const <String>[
        'md',
        'html',
        'docx',
        'odt',
        'rtf',
        'epub',
        'fb2',
        'tex',
        'rst',
        'org',
        'mediawiki',
        'opml',
        'docbook',
        'json',
        'txt',
      ],
    );
    final djvuLibre = FakeDocumentConvertEngine(
      id: 'djvulibre',
      targetFormats: const <String>['pdf', 'tiff'],
    );
    final media = HarnessMediaEngine();
    final archive = FakeArchiveEngine();
    final image = FakeImageEngine();
    final enginesDir = Directory(p.join(sandbox.path, 'engines'))
      ..createSync(recursive: true);
    final modelsDir = Directory(p.join(sandbox.path, 'models'))
      ..createSync(recursive: true);
    final whisper = FakeWhisperEngine(
      paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
    );
    final queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
    registerStage5JobHandlers(
      queue,
      libreOffice: libreOffice,
      pandoc: pandoc,
      djvuLibre: djvuLibre,
      mediaEngine: media,
      archiveEngine: archive,
      whisperEngine: whisper,
      imageEngine: image,
    );
    return ConvertJobHarness._(
      sandbox: sandbox,
      inputDir: inputDir,
      tempManager: tempManager,
      database: database,
      queue: queue,
      libreOffice: libreOffice,
      pandoc: pandoc,
      djvuLibre: djvuLibre,
      media: media,
      archive: archive,
      whisper: whisper,
      image: image,
    );
  }

  Future<File> writeFile(String relative, List<int> bytes) async {
    final file = File(p.join(inputDir.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<File> writeText(String relative, String text) =>
      writeFile(relative, utf8.encode(text));

  Future<File> copyFixture(String relative, {String? name}) async {
    final target = File(p.join(inputDir.path, name ?? p.basename(relative)));
    await File(relative).copy(target.path);
    return target;
  }

  Future<String> enqueue(String kind, Map<String, Object?> input) {
    return queue.enqueue(
      JobRequest(kind: kind, input: input, id: 'stage5job_${_counter++}'),
    );
  }

  Future<Job> waitFinished(
    String jobId, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final job = await database.jobById(jobId);
      if (job != null && JobStatus.finished.contains(job.status)) return job;
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $jobId не завершилось вовремя (${job?.status})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<Job> runJob(
    String kind,
    Map<String, Object?> input, {
    bool expectDone = true,
  }) async {
    final id = await enqueue(kind, input);
    final job = await waitFinished(id);
    if (expectDone) {
      expect(job.status, JobStatus.done, reason: job.error);
    }
    return job;
  }

  Future<List<JobLog>> logsOf(String jobId) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return database.jobLogsFor(jobId);
  }

  void expectTempCleaned() {
    final entries = tempManager.rootDir.existsSync()
        ? tempManager.rootDir.listSync()
        : const <FileSystemEntity>[];
    expect(entries, isEmpty, reason: 'Временный каталог задания не очищен');
  }

  Future<void> dispose() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  }
}
