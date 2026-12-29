import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/ocr/xlsx_writer.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/spreadsheet/xlsx_table.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/convert/convert_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_stage5_engines.dart';
import 'convert_job_harness.dart' show jobMetrics, jobOutputs;

class _TestEnv {
  _TestEnv._({
    required this.sandbox,
    required this.inputDir,
    required this.tempManager,
    required this.database,
    required this.queue,
  });

  final Directory sandbox;
  final Directory inputDir;
  final TempFileManager tempManager;
  final AppDatabase database;
  final JobQueueService queue;

  int _counter = 0;

  static Future<_TestEnv> create(CpuExecutor cpuExecutor) async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_sheet_pool_',
    );
    try {
      final inputDir = Directory(p.join(sandbox.path, 'input'));
      await inputDir.create(recursive: true);
      final tempManager = TempFileManager(
        Directory(p.join(sandbox.path, 'temp')),
      );
      final database = AppDatabase.memory();
      final libreOffice = FakeDocumentConvertEngine(id: 'libreoffice');
      final pandoc = FakeDocumentConvertEngine(
        id: 'pandoc',
        targetFormats: const <String>['md', 'html', 'txt', 'docx'],
      );
      final djvuLibre = FakeDocumentConvertEngine(
        id: 'djvulibre',
        targetFormats: const <String>['pdf', 'tiff'],
      );
      final media = FakeMediaEngine();
      final archive = FakeArchiveEngine();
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
        cpuExecutor: cpuExecutor,
      );
      registerStage5JobHandlers(
        queue,
        libreOffice: libreOffice,
        pandoc: pandoc,
        djvuLibre: djvuLibre,
        mediaEngine: media,
        archiveEngine: archive,
        whisperEngine: whisper,
      );
      return _TestEnv._(
        sandbox: sandbox,
        inputDir: inputDir,
        tempManager: tempManager,
        database: database,
        queue: queue,
      );
    } on Object {
      await sandbox.delete(recursive: true);
      rethrow;
    }
  }

  Future<File> writeFile(String relative, List<int> bytes) async {
    final file = File(p.join(inputDir.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<Job> runJob(String kind, Map<String, Object?> input) async {
    final id = 'pooljob_${_counter++}';
    await queue.enqueue(JobRequest(kind: kind, input: input, id: id));
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      final job = await database.jobById(id);
      if (job != null && JobStatus.finished.contains(job.status)) return job;
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $id не завершилось вовремя (${job?.status})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> dispose() async {
    queue.dispose();
    await database.close();
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  }
}

String _workbookFingerprint(Uint8List bytes) {
  final workbook = XlsxWorkbook.readBytes(bytes);
  return jsonEncode(<Object?>[
    for (final sheet in workbook.sheets)
      <String, Object?>{'name': sheet.name, 'rows': sheet.rows},
  ]);
}

Future<({File left, File right, File extra})> _writeWorkbookInputs(
  _TestEnv env,
) async {
  final left = await env.writeFile(
    'left.xlsx',
    XlsxWriter.write(
      sheets: <XlsxSheet>[
        XlsxSheet(
          name: 'Данные',
          rows: <List<Object?>>[
            <Object?>['A', 'B'],
            <Object?>['x', 1],
            <Object?>['z', 'старое'],
          ],
        ),
      ],
    ),
  );
  final right = await env.writeFile(
    'right.xlsx',
    XlsxWriter.write(
      sheets: <XlsxSheet>[
        XlsxSheet(
          name: 'Данные',
          rows: <List<Object?>>[
            <Object?>['A', 'B'],
            <Object?>['x', 2],
            <Object?>['z', 'новое'],
          ],
        ),
      ],
    ),
  );
  final extra = await env.writeFile(
    'extra.xlsx',
    XlsxWriter.write(
      sheets: <XlsxSheet>[
        XlsxSheet(
          name: 'Данные',
          rows: <List<Object?>>[
            <Object?>['A', 'B'],
            <Object?>['y', 3],
          ],
        ),
      ],
    ),
  );
  return (left: left, right: right, extra: extra);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'spreadsheet.diff и merge совпадают для InlineCpuExecutor и IsolatePool',
    () async {
      late Map<String, Object?> inlineDiffMetrics;
      late String inlineDiffCsv;
      late String inlineDiffBook;
      late Map<String, Object?> inlineMergeMetrics;
      late String inlineMergeBook;
      final inlineEnv = await _TestEnv.create(const InlineCpuExecutor());
      try {
        final inputs = await _writeWorkbookInputs(inlineEnv);
        final diff = await inlineEnv.runJob('spreadsheet.diff', {
          'left': inputs.left.path,
          'right': inputs.right.path,
        });
        expect(diff.status, JobStatus.done, reason: diff.error);
        inlineDiffMetrics = jobMetrics(diff);
        final diffOutputs = jobOutputs(diff);
        expect(diffOutputs, hasLength(2));
        inlineDiffCsv = await File(diffOutputs[1]).readAsString();
        inlineDiffBook = _workbookFingerprint(
          await File(diffOutputs[0]).readAsBytes(),
        );
        final merge = await inlineEnv.runJob('spreadsheet.merge', {
          'inputs': <String>[inputs.extra.path, inputs.right.path],
          'base': inputs.left.path,
        });
        expect(merge.status, JobStatus.done, reason: merge.error);
        inlineMergeMetrics = jobMetrics(merge);
        inlineMergeBook = _workbookFingerprint(
          await File(jobOutputs(merge).single).readAsBytes(),
        );
      } finally {
        await inlineEnv.dispose();
      }

      final pool = IsolatePool(maxWorkers: 2);
      final poolEnv = await _TestEnv.create(pool);
      addTearDown(poolEnv.dispose);
      final poolInputs = await _writeWorkbookInputs(poolEnv);
      final poolDiff = await poolEnv.runJob('spreadsheet.diff', {
        'left': poolInputs.left.path,
        'right': poolInputs.right.path,
      });
      expect(poolDiff.status, JobStatus.done, reason: poolDiff.error);
      expect(jobMetrics(poolDiff), inlineDiffMetrics);
      expect(jobMetrics(poolDiff)['total_changes'], 2);
      final poolDiffOutputs = jobOutputs(poolDiff);
      expect(poolDiffOutputs, hasLength(2));
      expect(await File(poolDiffOutputs[1]).readAsString(), inlineDiffCsv);
      expect(
        _workbookFingerprint(await File(poolDiffOutputs[0]).readAsBytes()),
        inlineDiffBook,
      );
      expect(pool.workerCount, greaterThanOrEqualTo(1));

      final poolMerge = await poolEnv.runJob('spreadsheet.merge', {
        'inputs': <String>[poolInputs.extra.path, poolInputs.right.path],
        'base': poolInputs.left.path,
      });
      expect(poolMerge.status, JobStatus.done, reason: poolMerge.error);
      expect(jobMetrics(poolMerge), inlineMergeMetrics);
      expect(
        _workbookFingerprint(
          await File(jobOutputs(poolMerge).single).readAsBytes(),
        ),
        inlineMergeBook,
      );
      expect(poolEnv.tempManager.rootDir.listSync(), isEmpty);
    },
  );

  test('CSV→XLSX и ошибки XLSX проходят через реальный пул изолятов', () async {
    final pool = IsolatePool(maxWorkers: 2);
    final env = await _TestEnv.create(pool);
    addTearDown(env.dispose);
    final leftCsv = await env.writeFile(
      'left.csv',
      utf8.encode('A,B\nx,1\nz,старое\n'),
    );
    final rightCsv = await env.writeFile(
      'right.csv',
      utf8.encode('A,B\nx,2\nz,новое\n'),
    );
    final diff = await env.runJob('spreadsheet.diff', {
      'left': leftCsv.path,
      'right': rightCsv.path,
    });
    expect(diff.status, JobStatus.done, reason: diff.error);
    expect(jobMetrics(diff)['total_changes'], 2);
    final csvOutput = jobOutputs(diff)[1];
    final csv = utf8.decode((await File(csvOutput).readAsBytes()).sublist(3));
    expect(csv, contains('Sheet1'));
    expect(csv, contains('изменено'));

    final bad = await env.writeFile('bad.xlsx', utf8.encode('не xlsx'));
    final failed = await env.runJob('spreadsheet.diff', {
      'left': bad.path,
      'right': rightCsv.path,
    });
    expect(failed.status, JobStatus.failed);
    expect(failed.error ?? '', contains('XLSX'));
    expect(env.tempManager.rootDir.existsSync(), isTrue);
    expect(env.tempManager.rootDir.listSync(), isEmpty);
  });
}
