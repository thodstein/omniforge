import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/structured_data.dart';
import 'package:omniforge/core/data/text_encoding.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/task_pipeline.dart';
import 'package:omniforge/features/pipelines/pipeline_jobs.dart';
import 'package:path/path.dart' as p;

import '../../support/fake_pdf_engine.dart';
import '../convert/convert_job_harness.dart';

Map<String, Object?> _result(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String, Object?>{};
  final decoded = jsonDecode(raw);
  return decoded is Map
      ? decoded.map((key, value) => MapEntry('$key', value))
      : const <String, Object?>{};
}

List<String> _outputs(Job job) {
  final raw = _result(job)['outputs'];
  if (raw is! List) return const <String>[];
  return raw.map((item) => '$item').toList(growable: false);
}

Map<String, Object?> _metrics(Job job) {
  final raw = _result(job)['metrics'];
  if (raw is! Map) return const <String, Object?>{};
  return raw.map((key, value) => MapEntry('$key', value));
}

PipelineGraph _simpleGraph(
  String operation, [
  Map<String, Object?> params = const <String, Object?>{},
]) {
  return PipelineGraph(
    nodes: <PipelineNode>[
      const PipelineNode(id: 'in', type: 'input', operation: 'input.files'),
      PipelineNode(
        id: 'op',
        type: 'transform',
        operation: operation,
        params: params,
      ),
      const PipelineNode(id: 'out', type: 'output', operation: 'output.save'),
    ],
    edges: const <PipelineEdge>[
      PipelineEdge(from: 'in', to: 'op'),
      PipelineEdge(from: 'op', to: 'out'),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ConvertJobHarness h;
  late FakePdfEngine fakePdf;
  var counter = 0;

  setUp(() async {
    h = await ConvertJobHarness.create();
    fakePdf = FakePdfEngine();
    registerPipelineJobHandlers(h.queue, pdfEngine: fakePdf);
    h.queue.registerHandler('image.stripMetadata', (context) async {
      final source = File(context.sourcePath!);
      final outDir = context.stringOption('outputDir')!;
      final tag = context.stringOption('tag') ?? 'x';
      final target = File(
        p.join(outDir, '${p.basename(source.path)}.$tag.txt'),
      );
      await target.parent.create(recursive: true);
      await target.writeAsString(
        '$tag:${await source.readAsString()}',
        flush: true,
      );
      return JobOutcome(
        outputs: <String>[target.path],
        bytesIn: await source.length(),
        bytesOut: await target.length(),
      );
    });
  });

  tearDown(() async {
    await h.dispose();
  });

  Future<String> enqueuePipeline(
    Map<String, Object?> input, {
    String? pipelineId,
  }) {
    return h.queue.enqueue(
      JobRequest(
        kind: 'pipeline.run',
        input: input,
        pipelineId: pipelineId,
        id: 'pipejob_${counter++}',
      ),
    );
  }

  Future<Job> waitFinished(
    String jobId, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final job = await h.database.jobById(jobId);
      if (job != null && JobStatus.finished.contains(job.status)) return job;
      if (DateTime.now().isAfter(deadline)) {
        fail('Задание $jobId не завершилось вовремя (${job?.status})');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<Job> runPipeline(
    Map<String, Object?> input, {
    String? pipelineId,
    bool expectDone = true,
  }) async {
    final id = await enqueuePipeline(input, pipelineId: pipelineId);
    final job = await waitFinished(id);
    if (expectDone) {
      expect(job.status, JobStatus.done, reason: job.error);
    }
    return job;
  }

  Directory makeOutDir(String name) {
    return Directory(p.join(h.sandbox.path, name))..createSync(recursive: true);
  }

  test('pipeline.run по pipelineId из БД: JSON → YAML, метрики и pipelineId задания', () async {
    final source = await h.writeText(
      'data.json',
      '{"name":"Иван","items":[1,2],"active":true}',
    );
    final graph = _simpleGraph('convert.file', const <String, Object?>{
      'targetFormat': 'yaml',
    });
    await h.database.savePipeline(
      id: 'p-json-yaml',
      name: 'JSON в YAML',
      description: 'Конвертация данных',
      graphJson: graph.encode(),
      isFavorite: true,
    );
    final outDir = makeOutDir('out_json_yaml');
    final job = await runPipeline(<String, Object?>{
      'pipelineId': 'p-json-yaml',
      'inputs': <String>[source.path],
      'outputDir': outDir.path,
    }, pipelineId: 'p-json-yaml');
    expect(job.pipelineId, 'p-json-yaml');
    final outputs = _outputs(job);
    expect(outputs, hasLength(1));
    expect(p.basename(outputs.single), 'data.yaml');
    expect(File(outputs.single).parent.path, outDir.path);
    final yamlText = await File(outputs.single).readAsString();
    final decoded = StructuredDataCodec.decode(
      utf8.encode(yamlText),
      StructuredFormat.yaml,
    );
    expect(decoded, <String, Object?>{
      'name': 'Иван',
      'items': <Object?>[1, 2],
      'active': true,
    });
    expect(
      await source.readAsString(),
      '{"name":"Иван","items":[1,2],"active":true}',
    );
    final metrics = _metrics(job);
    expect(metrics['processed_inputs'], 1);
    expect(metrics['failed_inputs'], 0);
    expect(metrics['nodes'], 3);
    expect(metrics['outputs_count'], 1);
    expect(metrics['duration_ms'], isA<int>());
    expect(job.bytesIn, await source.length());
    expect(job.bytesOut, await File(outputs.single).length());
    final logs = await h.logsOf(job.id);
    expect(
      logs.any((log) => log.message.contains('Пайплайн p-json-yaml')),
      isTrue,
    );
    expect(
      logs.any((log) => log.message.contains('Пайплайн завершён')),
      isTrue,
    );
    expect((await h.database.pipelineById('p-json-yaml'))!.isFavorite, isTrue);
    h.expectTempCleaned();
  });

  test(
    'pipeline.run со встроенным графом: text.encoding CP1251 + CRLF',
    () async {
      final source = await h.writeText('note.txt', 'Привет\nмир');
      final graph = PipelineGraph(
        nodes: const <PipelineNode>[
          PipelineNode(id: 'in', type: 'input', operation: 'input.files'),
          PipelineNode(
            id: 'enc',
            type: 'transform',
            operation: 'text.encoding',
            params: <String, Object?>{
              'targetEncoding': 'windows-1251',
              'lineEnding': 'crlf',
            },
          ),
          PipelineNode(id: 'out', type: 'output', operation: 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'enc'),
          PipelineEdge(from: 'enc', to: 'out'),
        ],
      );
      final outDir = makeOutDir('out_text_encoding');
      final job = await runPipeline(<String, Object?>{
        'graph': graph.toJson(),
        'inputs': <String>[source.path],
        'outputDir': outDir.path,
      });
      final outputs = _outputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'note_cp1251.txt');
      final decoded = decodeBytes(await File(outputs.single).readAsBytes());
      expect(decoded.encoding, TextEncodingKind.windows1251);
      expect(decoded.text, 'Привет\r\nмир');
      final metrics = _metrics(job);
      expect(metrics['processed_inputs'], 1);
      expect(metrics['failed_inputs'], 0);
      expect(metrics['outputs_count'], 1);
      h.expectTempCleaned();
    },
  );

  test(
    'pipeline.run: один сбойный файл пакета не прерывает остальные',
    () async {
      final good = await h.writeText('good.json', '{"ok":true}');
      final bad = await h.writeText('bad.json', '{not json');
      final graph = _simpleGraph('convert.file', const <String, Object?>{
        'targetFormat': 'yaml',
      });
      final outDir = makeOutDir('out_batch_partial');
      final job = await runPipeline(<String, Object?>{
        'graph': graph.toJson(),
        'inputs': <String>[good.path, bad.path],
        'outputDir': outDir.path,
      });
      expect(job.pipelineId, isNull);
      final outputs = _outputs(job);
      expect(outputs, hasLength(1));
      expect(p.basename(outputs.single), 'good.yaml');
      expect(outDir.listSync().map((e) => p.basename(e.path)), <String>[
        'good.yaml',
      ]);
      final metrics = _metrics(job);
      expect(metrics['processed_inputs'], 1);
      expect(metrics['failed_inputs'], 1);
      expect(metrics['outputs_count'], 1);
      expect(metrics['errors_count'], 1);
      final logs = await h.logsOf(job.id);
      expect(
        logs.any(
          (log) => log.level == 'error' && log.message.contains('bad.json'),
        ),
        isTrue,
      );
      h.expectTempCleaned();

      // Если не обработан ни один файл — задание завершается ошибкой.
      final bad2 = await h.writeText('bad2.json', '[broken');
      final failedJob = await runPipeline(<String, Object?>{
        'graph': graph.toJson(),
        'inputs': <String>[bad.path, bad2.path],
        'outputDir': outDir.path,
      }, expectDone: false);
      expect(failedJob.status, JobStatus.failed);
      expect(failedJob.error ?? '', contains('не обработал ни одного файла'));
      h.expectTempCleaned();
    },
  );

  test('pipeline.run: ошибки валидации и отсутствующие параметры', () async {
    final source = await h.writeText('note.txt', 'текст');
    final outDir = makeOutDir('out_errors');
    final validGraph = _simpleGraph('text.encoding', const <String, Object?>{
      'targetEncoding': 'utf-8',
    });

    final noGraph = await runPipeline(<String, Object?>{
      'inputs': <String>[source.path],
      'outputDir': outDir.path,
    }, expectDone: false);
    expect(noGraph.status, JobStatus.failed);
    expect(noGraph.error ?? '', contains('Не указан пайплайн'));

    final noOutput = await runPipeline(<String, Object?>{
      'graph': validGraph.toJson(),
      'inputs': <String>[source.path],
    }, expectDone: false);
    expect(noOutput.status, JobStatus.failed);
    expect(noOutput.error ?? '', contains('Не указан каталог результатов'));

    final noInputs = await runPipeline(<String, Object?>{
      'graph': validGraph.toJson(),
      'outputDir': outDir.path,
    }, expectDone: false);
    expect(noInputs.status, JobStatus.failed);
    expect(noInputs.error ?? '', contains('Не переданы входные файлы'));

    final missingPipeline = await runPipeline(<String, Object?>{
      'pipelineId': 'nope',
      'inputs': <String>[source.path],
      'outputDir': outDir.path,
    }, expectDone: false);
    expect(missingPipeline.status, JobStatus.failed);
    expect(missingPipeline.error ?? '', contains('не найден'));

    final invalidGraph = PipelineGraph(
      nodes: const <PipelineNode>[
        PipelineNode(id: 'in', type: 'input', operation: 'input.files'),
        PipelineNode(id: 'bad', type: 'transform', operation: 'no.such.op'),
        PipelineNode(id: 'out', type: 'output', operation: 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'bad'),
        PipelineEdge(from: 'bad', to: 'out'),
      ],
    );
    final invalid = await runPipeline(<String, Object?>{
      'graph': invalidGraph.toJson(),
      'inputs': <String>[source.path],
      'outputDir': outDir.path,
    }, expectDone: false);
    expect(invalid.status, JobStatus.failed);
    expect(invalid.error ?? '', contains('Некорректный граф пайплайна'));
    expect(outDir.listSync(), isEmpty);
    h.expectTempCleaned();
  });

  test(
    'pipeline.run: condition.hasTextLayer использует переданный PdfEngine',
    () async {
      final pdf = await h.writeText('doc.pdf', 'PDFDATA');
      final graph = PipelineGraph(
        nodes: const <PipelineNode>[
          PipelineNode(
            id: 'in',
            type: 'input',
            operation: 'input.files',
            params: <String, Object?>{'extensions': 'pdf'},
          ),
          PipelineNode(
            id: 'check',
            type: 'condition',
            operation: 'condition.hasTextLayer',
            params: <String, Object?>{'minChars': 5},
          ),
          PipelineNode(
            id: 'text',
            type: 'transform',
            operation: 'image.stripMetadata',
            params: <String, Object?>{'tag': 'text'},
          ),
          PipelineNode(
            id: 'scan',
            type: 'transform',
            operation: 'image.stripMetadata',
            params: <String, Object?>{'tag': 'scan'},
          ),
          PipelineNode(id: 'out', type: 'output', operation: 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'check'),
          PipelineEdge(from: 'check', to: 'text', condition: 'true'),
          PipelineEdge(from: 'text', to: 'out'),
          PipelineEdge(from: 'check', to: 'scan', condition: 'false'),
          PipelineEdge(from: 'scan', to: 'out'),
        ],
      );
      final out1 = makeOutDir('out_pdf_text');
      final job1 = await runPipeline(<String, Object?>{
        'graph': graph.toJson(),
        'inputs': <String>[pdf.path],
        'outputDir': out1.path,
      });
      expect(_outputs(job1), hasLength(1));
      expect(out1.listSync().map((e) => p.basename(e.path)), <String>[
        'doc.pdf.text.txt',
      ]);
      expect(
        await File(p.join(out1.path, 'doc.pdf.text.txt')).readAsString(),
        'text:PDFDATA',
      );
      expect(
        fakePdf.calls.any((call) => call['operation'] == 'extractStructured'),
        isTrue,
      );

      fakePdf.structuredLines = const <PdfTextLine>[];
      final out2 = makeOutDir('out_pdf_scan');
      final job2 = await runPipeline(<String, Object?>{
        'graph': graph.toJson(),
        'inputs': <String>[pdf.path],
        'outputDir': out2.path,
      });
      expect(_outputs(job2), hasLength(1));
      expect(out2.listSync().map((e) => p.basename(e.path)), <String>[
        'doc.pdf.scan.txt',
      ]);
      h.expectTempCleaned();
    },
  );
}
