import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/pipeline/pipeline_executor.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/engines/task_pipeline.dart';
import 'package:path/path.dart' as p;

import '../support/fake_pdf_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory inputDir;
  late Directory outputDir;
  late Directory workRoot;
  late TempFileManager tempManager;
  late AppDatabase database;
  late JobQueueService queue;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_pipeline_exec_');
    inputDir = Directory(p.join(sandbox.path, 'input'))
      ..createSync(recursive: true);
    outputDir = Directory(p.join(sandbox.path, 'out'))
      ..createSync(recursive: true);
    workRoot = Directory(p.join(sandbox.path, 'work'))
      ..createSync(recursive: true);
    tempManager = TempFileManager(Directory(p.join(sandbox.path, 'temp')));
    database = AppDatabase.memory();
    queue = JobQueueService(
      database: database,
      tempFileManager: tempManager,
      maxConcurrent: 2,
    );
  });

  tearDown(() async {
    queue.dispose();
    await database.close();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  Future<File> writeInput(String name, String content) async {
    final file = File(p.join(inputDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
    return file;
  }

  List<FileSystemEntity> tempEntries() {
    final root = tempManager.rootDir;
    return root.existsSync()
        ? root.listSync(followLinks: false)
        : const <FileSystemEntity>[];
  }

  void expectWorkspaceCleaned() {
    expect(workRoot.existsSync() ? workRoot.listSync() : const [], isEmpty);
    expect(tempEntries(), isEmpty);
  }

  void registerTransformHandler() {
    queue.registerHandler('image.stripMetadata', (context) async {
      final sourcePath = context.sourcePath!;
      final source = File(sourcePath);
      final outDir = context.stringOption('outputDir')!;
      final tag = context.stringOption('tag') ?? 'x';
      final failOn = context.stringOption('failOn');
      if (failOn != null && p.basename(sourcePath).contains(failOn)) {
        throw EngineException('Сбой на ${p.basename(sourcePath)}');
      }
      final content = await source.readAsString();
      final base = p.basenameWithoutExtension(sourcePath);
      final target = File(p.join(outDir, '$base.$tag.txt'));
      await target.parent.create(recursive: true);
      await target.writeAsString('$content|$tag', flush: true);
      context.log('info', 'test.transform: $tag');
      context.progress(0.5, stage: 'Тест $tag');
      return JobOutcome(
        outputs: <String>[target.path],
        bytesIn: await source.length(),
        bytesOut: await target.length(),
      );
    });
  }

  void registerSidecarHandler() {
    queue.registerHandler('convert.file', (context) async {
      final sourcePath = context.sourcePath!;
      final outDir = context.stringOption('outputDir')!;
      final base = p.basename(sourcePath);
      final pdfOut = File(
        p.join(outDir, '${p.basenameWithoutExtension(base)}_searchable.pdf'),
      );
      await pdfOut.writeAsString('PDF:$base', flush: true);
      final sidecar = File(p.join(outDir, '$base.omniforge.json'));
      final payload = <String, Object?>{
        r'$schema': 'https://omniforge.local/schemas/metadata-v1.json',
        'schema_version': '1.0',
        'job_id': context.jobId,
        'pipeline_used': 'standard',
        'source': <String, Object?>{'original_filename': base},
        'output': <String, Object?>{
          'filename': p.basename(pdfOut.path),
          'path': p.normalize(pdfOut.absolute.path),
        },
        'ocr': <String, Object?>{
          'engine': 'fake_ocr',
          'languages': <String>['ru'],
        },
        'extracted_entities': <String, Object?>{
          'detected_category': 'contract',
          'dates_found': <Object?>[
            <String, Object?>{
              'date_iso': '2026-12-27',
              'type': 'document_date',
            },
          ],
          'bank_details': <String, Object?>{
            'inn': <String>['7707083893'],
            'ogrn': <String>[],
            'kpp': <String>['770701001'],
            'bik': <String>[],
            'snils': <String>[],
            'accounts': <Object?>[],
          },
          'organizations': <Object?>[
            <String, Object?>{'name': 'ООО «Тест»'},
          ],
          'persons': <Object?>[],
          'document_numbers': <Object?>[],
          'amounts': <Object?>[],
          'entities': <Object?>[
            <String, Object?>{'type': 'inn', 'value': '7707083893'},
          ],
        },
      };
      await sidecar.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      return JobOutcome(
        outputs: <String>[pdfOut.path, sidecar.path],
        bytesIn: await File(sourcePath).length(),
        bytesOut: await pdfOut.length() + await sidecar.length(),
      );
    });
  }

  void registerPairHandler() {
    queue.registerHandler('pdf.compress', (context) async {
      final outDir = context.stringOption('outputDir')!;
      final first = File(p.join(outDir, 'first.txt'));
      final second = File(p.join(outDir, 'second.txt'));
      await first.parent.create(recursive: true);
      await first.writeAsString('first', flush: true);
      await second.writeAsString('second', flush: true);
      return JobOutcome(
        outputs: <String>[first.path, second.path],
        bytesOut: await first.length() + await second.length(),
      );
    });
  }

  void registerCancelHandler() {
    queue.registerHandler('media.extractAudio', (context) async {
      context.cancel.cancel('Отмена в тесте');
      context.cancel.throwIfCancelled();
      return const JobOutcome();
    });
  }

  PipelineNode node(
    String id,
    String type,
    String operation, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) {
    return PipelineNode(
      id: id,
      type: type,
      operation: operation,
      params: params,
    );
  }

  test(
    'линейная цепочка: трансформации, сохранение, прогресс, логи, зачистка',
    () async {
      registerTransformHandler();
      final source = await writeInput('doc.txt', 'привет');
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('t1', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'a',
          }),
          node('t2', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'b',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 't1'),
          PipelineEdge(from: 't1', to: 't2'),
          PipelineEdge(from: 't2', to: 'out'),
        ],
      );
      final progress = <(double, String?)>[];
      final logs = <(String, String)>[];
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
        variables: const <String, Object?>{'start': '1'},
        pipelineId: 'pipe-linear',
        onProgress: (fraction, {stage}) => progress.add((fraction, stage)),
        onLog: (level, message) => logs.add((level, message)),
      );
      expect(result.processedInputs, <String>[source.path]);
      expect(result.failedInputs, isEmpty);
      expect(result.skippedInputs, isEmpty);
      expect(result.errors, isEmpty);
      expect(result.outputs, hasLength(1));
      final finalFile = File(result.outputs.single);
      expect(p.basename(finalFile.path), 'doc.a.b.txt');
      expect(finalFile.parent.path, outputDir.path);
      expect(await finalFile.readAsString(), 'привет|a|b');
      expect(result.variables['start'], '1');
      expect(result.intermediateOutputs, hasLength(2));
      for (final path in result.intermediateOutputs) {
        expect(
          File(path).existsSync(),
          isFalse,
          reason: 'промежуточный не зачищен',
        );
        expect(p.isWithin(outputDir.path, path), isFalse);
      }
      expect(outputDir.listSync().map((e) => p.basename(e.path)), <String>[
        'doc.a.b.txt',
      ]);
      expect(await source.readAsString(), 'привет');
      expectWorkspaceCleaned();
      expect(progress, isNotEmpty);
      expect(progress.last.$1, 1.0);
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i].$1, greaterThanOrEqualTo(progress[i - 1].$1));
      }
      expect(progress.every((item) => item.$1 >= 0 && item.$1 <= 1), isTrue);
      expect(
        logs.any(
          (item) => item.$1 == 'info' && item.$2.contains('test.transform'),
        ),
        isTrue,
      );
      expect(result.durationMs, greaterThanOrEqualTo(0));
    },
  );

  test(
    'ветвление condition.fileSize: true и false для разных файлов',
    () async {
      registerTransformHandler();
      final big = await writeInput('big.txt', '0123456789');
      final small = await writeInput('small.txt', 'abc');
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('cond', 'condition', 'condition.fileSize', <String, Object?>{
            'operator': 'gt',
            'bytes': 5,
          }),
          node('big', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'big',
          }),
          node('small', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'small',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'cond'),
          PipelineEdge(from: 'cond', to: 'big', condition: 'true'),
          PipelineEdge(from: 'big', to: 'out'),
          PipelineEdge(from: 'cond', to: 'small', condition: 'false'),
          PipelineEdge(from: 'small', to: 'out'),
        ],
      );
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[big.path, small.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(result.processedInputs, <String>[big.path, small.path]);
      expect(result.failedInputs, isEmpty);
      expect(result.outputs, hasLength(2));
      final names = outputDir.listSync().map((e) => p.basename(e.path)).toSet();
      expect(names, <String>{'big.big.txt', 'small.small.txt'});
      expect(
        await File(p.join(outputDir.path, 'big.big.txt')).readAsString(),
        '0123456789|big',
      );
      expect(
        await File(p.join(outputDir.path, 'small.small.txt')).readAsString(),
        'abc|small',
      );
      expectWorkspaceCleaned();
    },
  );

  test('условия extensionIn, nameMatches и variableEquals', () async {
    registerTransformHandler();
    PipelineGraph branchGraph(String operation, Map<String, Object?> params) =>
        PipelineGraph(
          nodes: <PipelineNode>[
            node('in', 'input', 'input.files'),
            node('cond', 'condition', operation, params),
            node('yes', 'transform', 'image.stripMetadata', <String, Object?>{
              'tag': 'yes',
            }),
            node('no', 'transform', 'image.stripMetadata', <String, Object?>{
              'tag': 'no',
            }),
            node('out', 'output', 'output.save'),
          ],
          edges: const <PipelineEdge>[
            PipelineEdge(from: 'in', to: 'cond'),
            PipelineEdge(from: 'cond', to: 'yes', condition: 'true'),
            PipelineEdge(from: 'yes', to: 'out'),
            PipelineEdge(from: 'cond', to: 'no', condition: 'false'),
            PipelineEdge(from: 'no', to: 'out'),
          ],
        );

    // extensionIn
    final pdf = await writeInput('a.pdf', 'A');
    final bin = await writeInput('b.bin', 'B');
    final outExt = Directory(p.join(sandbox.path, 'out_ext'))..createSync();
    final extResult = await const PipelineExecutor().execute(
      graph: branchGraph('condition.extensionIn', <String, Object?>{
        'extensions': 'pdf, docx',
      }),
      inputs: <String>[pdf.path, bin.path],
      outputDir: outExt.path,
      workRoot: workRoot,
      queue: queue,
    );
    expect(extResult.processedInputs, hasLength(2));
    expect(outExt.listSync().map((e) => p.basename(e.path)).toSet(), <String>{
      'a.yes.txt',
      'b.no.txt',
    });

    // nameMatches
    final report = await writeInput('report_1.txt', 'R');
    final other = await writeInput('other.txt', 'O');
    final outName = Directory(p.join(sandbox.path, 'out_name'))..createSync();
    final nameResult = await const PipelineExecutor().execute(
      graph: branchGraph('condition.nameMatches', <String, Object?>{
        'pattern': '^report_',
      }),
      inputs: <String>[report.path, other.path],
      outputDir: outName.path,
      workRoot: workRoot,
      queue: queue,
    );
    expect(nameResult.processedInputs, hasLength(2));
    expect(outName.listSync().map((e) => p.basename(e.path)).toSet(), <String>{
      'report_1.yes.txt',
      'other.no.txt',
    });

    // variableEquals
    final varInput = await writeInput('v.txt', 'V');
    final graphVar = branchGraph('condition.variableEquals', <String, Object?>{
      'variable': 'doc_type',
      'value': 'contract',
    });
    final outVar1 = Directory(p.join(sandbox.path, 'out_var1'))..createSync();
    final varResult1 = await const PipelineExecutor().execute(
      graph: graphVar,
      inputs: <String>[varInput.path],
      outputDir: outVar1.path,
      workRoot: workRoot,
      queue: queue,
      variables: const <String, Object?>{'doc_type': 'contract'},
    );
    expect(varResult1.outputs, hasLength(1));
    expect(outVar1.listSync().map((e) => p.basename(e.path)), <String>[
      'v.yes.txt',
    ]);
    final outVar2 = Directory(p.join(sandbox.path, 'out_var2'))..createSync();
    final varResult2 = await const PipelineExecutor().execute(
      graph: graphVar,
      inputs: <String>[varInput.path],
      outputDir: outVar2.path,
      workRoot: workRoot,
      queue: queue,
      variables: const <String, Object?>{'doc_type': 'invoice'},
    );
    expect(varResult2.outputs, hasLength(1));
    expect(outVar2.listSync().map((e) => p.basename(e.path)), <String>[
      'v.no.txt',
    ]);
    expectWorkspaceCleaned();
  });

  test(
    'condition.hasTextLayer использует PdfEngine и его отсутствие даёт false',
    () async {
      registerTransformHandler();
      final fakePdf = FakePdfEngine();
      PipelineGraph graph() => PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('cond', 'condition', 'condition.hasTextLayer', <String, Object?>{
            'minChars': 5,
          }),
          node('text', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'text',
          }),
          node('scan', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'scan',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'cond'),
          PipelineEdge(from: 'cond', to: 'text', condition: 'true'),
          PipelineEdge(from: 'text', to: 'out'),
          PipelineEdge(from: 'cond', to: 'scan', condition: 'false'),
          PipelineEdge(from: 'scan', to: 'out'),
        ],
      );

      final digital = await writeInput('digital.pdf', 'PDFDATA');
      final out1 = Directory(p.join(sandbox.path, 'out_text'))..createSync();
      final result1 = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[digital.path],
        outputDir: out1.path,
        workRoot: workRoot,
        queue: queue,
        pdfEngine: fakePdf,
      );
      expect(result1.processedInputs, hasLength(1));
      expect(out1.listSync().map((e) => p.basename(e.path)), <String>[
        'digital.text.txt',
      ]);
      expect(
        fakePdf.calls.any((call) => call['operation'] == 'extractStructured'),
        isTrue,
      );

      fakePdf.structuredLines = const <PdfTextLine>[];
      final scanned = await writeInput('scanned.pdf', 'SCAN');
      final out2 = Directory(p.join(sandbox.path, 'out_scan'))..createSync();
      final result2 = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[scanned.path],
        outputDir: out2.path,
        workRoot: workRoot,
        queue: queue,
        pdfEngine: fakePdf,
      );
      expect(result2.processedInputs, hasLength(1));
      expect(out2.listSync().map((e) => p.basename(e.path)), <String>[
        'scanned.scan.txt',
      ]);

      final out3 = Directory(p.join(sandbox.path, 'out_noengine'))
        ..createSync();
      final result3 = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[scanned.path],
        outputDir: out3.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(result3.processedInputs, hasLength(1));
      expect(out3.listSync().map((e) => p.basename(e.path)), <String>[
        'scanned.scan.txt',
      ]);
      expectWorkspaceCleaned();
    },
  );

  test(
    'изоляция ошибок: сбой одного из двух входов не прерывает второй',
    () async {
      registerTransformHandler();
      final good = await writeInput('good.txt', 'g');
      final bad = await writeInput('bad.txt', 'b');
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('t', 'transform', 'image.stripMetadata', <String, Object?>{
            'tag': 'ok',
            'failOn': 'bad',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 't'),
          PipelineEdge(from: 't', to: 'out'),
        ],
      );
      final logs = <(String, String)>[];
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[good.path, bad.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
        onLog: (level, message) => logs.add((level, message)),
      );
      expect(result.processedInputs, <String>[good.path]);
      expect(result.failedInputs, <String>[bad.path]);
      expect(result.errors, hasLength(1));
      expect(result.errors.single.inputPath, bad.path);
      expect(result.errors.single.nodeId, 't');
      expect(result.errors.single.message, contains('Сбой на bad.txt'));
      expect(result.outputs, hasLength(1));
      expect(outputDir.listSync().map((e) => p.basename(e.path)), <String>[
        'good.ok.txt',
      ]);
      expect(
        await File(p.join(outputDir.path, 'good.ok.txt')).readAsString(),
        'g|ok',
      );
      expect(
        logs.any((item) => item.$1 == 'error' && item.$2.contains('bad.txt')),
        isTrue,
      );
      expectWorkspaceCleaned();
    },
  );

  test('одиночный вход с ошибкой — исключение EngineException', () async {
    registerTransformHandler();
    final bad = await writeInput('bad.txt', 'b');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('t', 'transform', 'image.stripMetadata', <String, Object?>{
          'tag': 'ok',
          'failOn': 'bad',
        }),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 't'),
        PipelineEdge(from: 't', to: 'out'),
      ],
    );
    await expectLater(
      const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[bad.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      ),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('Сбой на bad.txt'),
        ),
      ),
    );
    expect(outputDir.listSync(), isEmpty);
    expectWorkspaceCleaned();

    final missing = p.join(inputDir.path, 'nope.txt');
    await expectLater(
      const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[missing],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      ),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('не найден'),
        ),
      ),
    );
    expectWorkspaceCleaned();
  });

  test(
    'фильтр расширений входного узла пропускает неподходящие файлы',
    () async {
      final txt = await writeInput('a.txt', 'A');
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files', <String, Object?>{
            'extensions': 'pdf, png',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[PipelineEdge(from: 'in', to: 'out')],
      );
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[txt.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(result.processedInputs, isEmpty);
      expect(result.skippedInputs, <String>[txt.path]);
      expect(result.failedInputs, isEmpty);
      expect(result.outputs, isEmpty);
      expect(outputDir.listSync(), isEmpty);
      expectWorkspaceCleaned();
    },
  );

  test(
    'output.save: уникальные имена без перезаписи и защита исходников',
    () async {
      final source = await writeInput('a.txt', 'new');
      await File(p.join(outputDir.path, 'a.txt')).writeAsString('old');
      PipelineGraph graph() => PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[PipelineEdge(from: 'in', to: 'out')],
      );
      final first = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(p.basename(first.outputs.single), 'a_2.txt');
      expect(await File(p.join(outputDir.path, 'a.txt')).readAsString(), 'old');
      expect(await File(first.outputs.single).readAsString(), 'new');

      final second = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(p.basename(second.outputs.single), 'a_3.txt');
      expect(
        await File(p.join(outputDir.path, 'a_2.txt')).readAsString(),
        'new',
      );

      // outputDir совпадает с каталогом входа — исходник не перезаписывается.
      final inPlace = await const PipelineExecutor().execute(
        graph: graph(),
        inputs: <String>[source.path],
        outputDir: inputDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(p.basename(inPlace.outputs.single), 'a_2.txt');
      expect(await source.readAsString(), 'new');
      expectWorkspaceCleaned();
    },
  );

  test(
    'output.save: шаблон имени {date}, {counter:03d} и подкаталог',
    () async {
      final source = await writeInput('doc.txt', 'x');
      final dated = await const PipelineExecutor().execute(
        graph: PipelineGraph(
          nodes: <PipelineNode>[
            node('in', 'input', 'input.files'),
            node('out', 'output', 'output.save', <String, Object?>{
              'nameTemplate': '{orig_name}_{date}',
              'subdir': 'nested/dir',
            }),
          ],
          edges: const <PipelineEdge>[PipelineEdge(from: 'in', to: 'out')],
        ),
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
        now: DateTime(2026, 12, 27),
      );
      expect(p.basename(dated.outputs.single), 'doc_2026-12-27.txt');
      expect(
        dated.outputs.single,
        p.join(outputDir.path, 'nested', 'dir', 'doc_2026-12-27.txt'),
      );
      expect(await File(dated.outputs.single).readAsString(), 'x');

      registerPairHandler();
      final book = await writeInput('book.txt', 'B');
      final outCounter = Directory(p.join(sandbox.path, 'out_counter'))
        ..createSync();
      final counted = await const PipelineExecutor().execute(
        graph: PipelineGraph(
          nodes: <PipelineNode>[
            node('in', 'input', 'input.files'),
            node('pair', 'transform', 'pdf.compress', <String, Object?>{
              'preset': 'office',
            }),
            node('out', 'output', 'output.save', <String, Object?>{
              'nameTemplate': '{orig_name}_{counter:03d}',
            }),
          ],
          edges: const <PipelineEdge>[
            PipelineEdge(from: 'in', to: 'pair'),
            PipelineEdge(from: 'pair', to: 'out'),
          ],
        ),
        inputs: <String>[book.path],
        outputDir: outCounter.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(
        counted.outputs.map((path) => p.basename(path)).toList()..sort(),
        <String>['first_001.txt', 'second_002.txt'],
      );
      expectWorkspaceCleaned();
    },
  );

  test('output.save: переменные из .omniforge.json, переименование и правка sidecar', () async {
    registerSidecarHandler();
    final source = await writeInput('dogovor.pdf', 'pdf');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('ocr', 'transform', 'convert.file', <String, Object?>{
          'targetFormat': 'yaml',
        }),
        node('out', 'output', 'output.save', <String, Object?>{
          'nameTemplate': '{orig_name}_{doc_type}_{inn}_{counter:03d}',
        }),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'ocr'),
        PipelineEdge(from: 'ocr', to: 'out'),
      ],
    );
    final result = await const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
      pipelineId: 'p-ocr',
    );
    expect(result.processedInputs, <String>[source.path]);
    expect(result.errors, isEmpty);
    expect(result.outputs, hasLength(2));
    const pdfName = 'dogovor_searchable_contract_7707083893_001.pdf';
    const sidecarName = '$pdfName.omniforge.json';
    expect(
      outputDir.listSync().map((e) => p.basename(e.path)).toSet(),
      <String>{pdfName, sidecarName},
    );
    final finalPdf = File(p.join(outputDir.path, pdfName));
    expect(await finalPdf.readAsString(), 'PDF:dogovor.pdf');
    final sidecarJson = jsonDecode(
      await File(p.join(outputDir.path, sidecarName)).readAsString(),
    ) as Map<String, Object?>;
    final outputSection = sidecarJson['output']! as Map<String, Object?>;
    expect(outputSection['filename'], pdfName);
    expect(outputSection['path'], p.normalize(finalPdf.absolute.path));
    expect(sidecarJson['pipeline_used'], 'p-ocr');
    final entities = sidecarJson['extracted_entities']! as Map<String, Object?>;
    expect(entities['detected_category'], 'contract');
    final sourceSection = sidecarJson['source']! as Map<String, Object?>;
    expect(sourceSection['original_filename'], 'dogovor.pdf');

    expect(result.variables['doc_type'], 'contract');
    expect(result.variables['doc_date'], '2026-12-27');
    expect(result.variables['doc_year'], '2026');
    expect(result.variables['inn'], '7707083893');
    expect(result.variables['kpp'], '770701001');
    expect(result.variables['org'], 'ООО «Тест»');
    expectWorkspaceCleaned();
  });

  test(
    'output.manifest: .omniforge.json из текста файла и реквизитов',
    () async {
      final source = await writeInput(
        'contract.txt',
        'Договор поставки № 148/24 от 27.12.2026\n'
            'ИНН 7707083893, КПП 770701001\n'
            'Сумма 12 500,00 руб., НДС 20%',
      );
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('manifest', 'output', 'output.manifest', <String, Object?>{
            'extractRequisites': true,
          }),
        ],
        edges: const <PipelineEdge>[PipelineEdge(from: 'in', to: 'manifest')],
      );
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
        pipelineId: 'p-manifest',
        jobId: 'job-42',
      );
      expect(result.processedInputs, <String>[source.path]);
      expect(result.outputs, hasLength(1));
      expect(p.basename(result.outputs.single), 'contract.txt.omniforge.json');
      final json = jsonDecode(
        await File(result.outputs.single).readAsString(),
      ) as Map<String, Object?>;
      expect(
        json[r'$schema'],
        'https://omniforge.local/schemas/metadata-v1.json',
      );
      expect(json['schema_version'], '1.0');
      expect(json['job_id'], 'job-42');
      expect(json['pipeline_used'], 'p-manifest');
      final sourceSection = json['source']! as Map<String, Object?>;
      expect(sourceSection['original_filename'], 'contract.txt');
      expect(json['output'], isNull);
      final entities = json['extracted_entities']! as Map<String, Object?>;
      expect(entities['detected_category'], 'contract');
      final bank = entities['bank_details']! as Map<String, Object?>;
      expect(bank['inn'], contains('7707083893'));
      expect(bank['kpp'], contains('770701001'));
      expect(entities['dates_found'], isNotEmpty);
      expect(entities['entities'], isNotEmpty);
      expectWorkspaceCleaned();
    },
  );

  test('output.manifest: использует данные существующего sidecar', () async {
    registerSidecarHandler();
    final source = await writeInput('act.pdf', 'pdf');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('ocr', 'transform', 'convert.file', <String, Object?>{
          'targetFormat': 'yaml',
        }),
        node('manifest', 'output', 'output.manifest'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'ocr'),
        PipelineEdge(from: 'ocr', to: 'manifest'),
      ],
    );
    final result = await const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
      pipelineId: 'p-sidecar',
    );
    expect(result.errors, isEmpty);
    expect(result.outputs, hasLength(2));
    final names = outputDir.listSync().map((e) => p.basename(e.path)).toSet();
    expect(
      names,
      containsAll(<String>[
        'act.pdf.omniforge.json',
        'act_searchable.pdf.omniforge.json',
      ]),
    );
    final pdfManifest = jsonDecode(
      await File(p.join(outputDir.path, 'act_searchable.pdf.omniforge.json'))
          .readAsString(),
    ) as Map<String, Object?>;
    expect(pdfManifest['pipeline_used'], 'p-sidecar');
    final entities = pdfManifest['extracted_entities']! as Map<String, Object?>;
    expect(entities['detected_category'], 'contract');
    expectWorkspaceCleaned();
  });

  test(
    'отмена пайплайна пробрасывает CancelledException и зачищает temp',
    () async {
      registerCancelHandler();
      final source = await writeInput('a.mp3', 'A');
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('audio', 'transform', 'media.extractAudio', <String, Object?>{
            'targetFormat': 'mp3',
          }),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'audio'),
          PipelineEdge(from: 'audio', to: 'out'),
        ],
      );
      await expectLater(
        const PipelineExecutor().execute(
          graph: graph,
          inputs: <String>[source.path],
          outputDir: outputDir.path,
          workRoot: workRoot,
          queue: queue,
          cancel: CancellationToken(),
        ),
        throwsA(
          isA<CancelledException>().having(
            (error) => error.message,
            'message',
            'Отмена в тесте',
          ),
        ),
      );
      expect(outputDir.listSync(), isEmpty);
      expectWorkspaceCleaned();
    },
  );

  test('значения по умолчанию из каталога передаются обработчику', () async {
    Map<String, Object?>? capturedInput;
    queue.registerHandler('archive.create', (context) async {
      capturedInput = Map<String, Object?>.of(context.input);
      final outDir = context.stringOption('outputDir')!;
      final target = File(p.join(outDir, 'out.zip'));
      await target.parent.create(recursive: true);
      await target.writeAsString('zip', flush: true);
      return JobOutcome(outputs: <String>[target.path]);
    });
    final source = await writeInput('doc.txt', 'x');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('arc', 'transform', 'archive.create'),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'arc'),
        PipelineEdge(from: 'arc', to: 'out'),
      ],
    );
    final result = await const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
    );
    expect(result.outputs, hasLength(1));
    expect(p.basename(result.outputs.single), 'out.zip');
    expect(capturedInput, isNotNull);
    expect(capturedInput!['format'], 'zip');
    expect(capturedInput!['compressionLevel'], 5);
    expect(capturedInput!['encryptHeaders'], false);
    expect(capturedInput!['inputs'], <String>[source.path]);
    expect(capturedInput!['source'], source.path);
    expect(capturedInput!.containsKey('volumeMb'), isFalse);
    expectWorkspaceCleaned();
  });

  test('пауза очереди приостанавливает конвейер между шагами', () async {
    var calls = 0;
    final firstDone = Completer<void>();
    queue.registerHandler('image.stripMetadata', (context) async {
      calls++;
      if (calls == 1) {
        queue.pause();
        firstDone.complete();
      }
      final source = File(context.sourcePath!);
      final outDir = context.stringOption('outputDir')!;
      final target = File(
        p.join(outDir, '${p.basenameWithoutExtension(source.path)}.$calls.txt'),
      );
      await target.parent.create(recursive: true);
      await target.writeAsString(await source.readAsString(), flush: true);
      return JobOutcome(outputs: <String>[target.path]);
    });
    final source = await writeInput('pause.txt', 'data');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('t1', 'transform', 'image.stripMetadata'),
        node('t2', 'transform', 'image.stripMetadata'),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 't1'),
        PipelineEdge(from: 't1', to: 't2'),
        PipelineEdge(from: 't2', to: 'out'),
      ],
    );
    final logs = <(String, String)>[];
    final future = const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
      onLog: (level, message) => logs.add((level, message)),
    );
    await firstDone.future;
    final pauseDeadline = DateTime.now().add(const Duration(seconds: 5));
    while (!logs.any((item) => item.$2.contains('Очередь на паузе'))) {
      if (DateTime.now().isAfter(pauseDeadline)) {
        fail('Конвейер не сообщил об ожидании на паузе очереди');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(queue.isPaused, isTrue);
    expect(calls, 1, reason: 'следующий шаг не должен начаться на паузе');
    queue.resume();
    final result = await future;
    expect(calls, 2);
    expect(result.outputs, hasLength(1));
    expect(logs.any((item) => item.$2.contains('Очередь на паузе')), isTrue);
    expect(logs.any((item) => item.$2.contains('Пауза очереди снята')), isTrue);
    expectWorkspaceCleaned();
  });

  test('отмена во время паузы очереди завершает конвейер', () async {
    var calls = 0;
    queue.registerHandler('image.stripMetadata', (context) async {
      calls++;
      return const JobOutcome();
    });
    final source = await writeInput('cancel.txt', 'data');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('t', 'transform', 'image.stripMetadata'),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 't'),
        PipelineEdge(from: 't', to: 'out'),
      ],
    );
    queue.pause();
    final token = CancellationToken();
    final future = const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
      cancel: token,
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(calls, 0);
    token.cancel('Остановлено на паузе');
    await expectLater(future, throwsA(isA<CancelledException>()));
    queue.resume();
    expect(calls, 0);
    expectWorkspaceCleaned();
  });

  test('некорректный граф отклоняется до выполнения', () async {
    final source = await writeInput('a.txt', 'A');
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('t', 'transform', 'no.such.operation'),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 't'),
        PipelineEdge(from: 't', to: 'out'),
      ],
    );
    await expectLater(
      const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      ),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('Некорректный граф пайплайна'),
        ),
      ),
    );
    expect(outputDir.listSync(), isEmpty);
  });

  test('fan-in: image.stitch, image.contactSheet, spreadsheet.merge и archive.create получают все входящие файлы', () async {
    registerPairHandler();
    final source = await writeInput('src.txt', 'src');
    for (final op in <String>[
      'image.stitch',
      'image.contactSheet',
      'spreadsheet.merge',
      'archive.create',
    ]) {
      final captured = <List<String>>[];
      queue.registerHandler(op, (context) async {
        final raw = context.input['inputs'];
        captured.add(
          raw is List
              ? raw.map((item) => '$item').toList(growable: false)
              : const <String>[],
        );
        final outDir = context.stringOption('outputDir')!;
        final target = File(p.join(outDir, 'combined.txt'));
        await target.parent.create(recursive: true);
        await target.writeAsString('combined:$op', flush: true);
        return JobOutcome(outputs: <String>[target.path]);
      });
      final outDir = Directory(
        p.join(sandbox.path, 'out_${op.replaceAll('.', '_')}'),
      )..createSync(recursive: true);
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('pair', 'transform', 'pdf.compress', <String, Object?>{
            'preset': 'office',
          }),
          node('fan', 'transform', op),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'pair'),
          PipelineEdge(from: 'pair', to: 'fan'),
          PipelineEdge(from: 'fan', to: 'out'),
        ],
      );
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[source.path],
        outputDir: outDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(result.errors, isEmpty, reason: op);
      expect(result.processedInputs, <String>[source.path], reason: op);
      expect(captured, hasLength(1), reason: '$op вызывается один раз');
      expect(captured.single, hasLength(2), reason: op);
      expect(captured.single.map((path) => p.basename(path)).toSet(), <String>{
        'first.txt',
        'second.txt',
      }, reason: op);
      expect(result.outputs, hasLength(1), reason: op);
      expect(
        await File(result.outputs.single).readAsString(),
        'combined:$op',
        reason: op,
      );
    }
    expectWorkspaceCleaned();
  });

  test('fan-in: явный параметр inputs имеет приоритет', () async {
    registerPairHandler();
    final source = await writeInput('src2.txt', 'src2');
    final captured = <List<String>>[];
    queue.registerHandler('image.stitch', (context) async {
      captured.add(
        (context.input['inputs']! as List)
            .map((item) => '$item')
            .toList(growable: false),
      );
      final outDir = context.stringOption('outputDir')!;
      final target = File(p.join(outDir, 'stitched.txt'));
      await target.parent.create(recursive: true);
      await target.writeAsString('stitched', flush: true);
      return JobOutcome(outputs: <String>[target.path]);
    });
    final graph = PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('pair', 'transform', 'pdf.compress', <String, Object?>{
          'preset': 'office',
        }),
        node('stitch', 'transform', 'image.stitch', <String, Object?>{
          'inputs': 'explicit-a.png\nexplicit-b.png',
        }),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'pair'),
        PipelineEdge(from: 'pair', to: 'stitch'),
        PipelineEdge(from: 'stitch', to: 'out'),
      ],
    );
    final result = await const PipelineExecutor().execute(
      graph: graph,
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
    );
    expect(result.errors, isEmpty);
    expect(captured, hasLength(1));
    expect(captured.single, <String>['explicit-a.png', 'explicit-b.png']);
    expect(result.outputs, hasLength(1));
    expectWorkspaceCleaned();
  });

  test('pdf.merge, pdf.diff и spreadsheet.diff берут входящие файлы при пустых параметрах', () async {
    registerPairHandler();
    final source = await writeInput('src3.txt', 'src3');
    for (final op in <String>['pdf.merge', 'pdf.diff', 'spreadsheet.diff']) {
      Map<String, Object?>? capturedInput;
      queue.registerHandler(op, (context) async {
        capturedInput = Map<String, Object?>.of(context.input);
        final outDir = context.stringOption('outputDir')!;
        final target = File(p.join(outDir, 'result.txt'));
        await target.parent.create(recursive: true);
        await target.writeAsString('ok', flush: true);
        return JobOutcome(outputs: <String>[target.path]);
      });
      final outDir = Directory(
        p.join(sandbox.path, 'out_${op.replaceAll('.', '_')}'),
      )..createSync(recursive: true);
      final graph = PipelineGraph(
        nodes: <PipelineNode>[
          node('in', 'input', 'input.files'),
          node('pair', 'transform', 'pdf.compress', <String, Object?>{
            'preset': 'office',
          }),
          node('op', 'transform', op),
          node('out', 'output', 'output.save'),
        ],
        edges: const <PipelineEdge>[
          PipelineEdge(from: 'in', to: 'pair'),
          PipelineEdge(from: 'pair', to: 'op'),
          PipelineEdge(from: 'op', to: 'out'),
        ],
      );
      final result = await const PipelineExecutor().execute(
        graph: graph,
        inputs: <String>[source.path],
        outputDir: outDir.path,
        workRoot: workRoot,
        queue: queue,
      );
      expect(result.errors, isEmpty, reason: op);
      expect(capturedInput, isNotNull, reason: op);
      if (op == 'spreadsheet.diff') {
        expect(
          p.basename(capturedInput!['left']! as String),
          'first.txt',
          reason: op,
        );
        expect(
          p.basename(capturedInput!['right']! as String),
          'second.txt',
          reason: op,
        );
      } else {
        final sources = (capturedInput!['sources']! as List).cast<String>();
        expect(sources, hasLength(2), reason: op);
        expect(sources.map((path) => p.basename(path)).toSet(), <String>{
          'first.txt',
          'second.txt',
        }, reason: op);
      }
      expect(result.outputs, hasLength(1), reason: op);
    }
    expectWorkspaceCleaned();
  });

  test('pdf.metadata readOnly допускает пустой список результатов', () async {
    queue.registerHandler(
      'pdf.metadata',
      (context) async => const JobOutcome(),
    );
    final source = await writeInput('meta.pdf', '%PDF-1.7');
    PipelineGraph graph({bool readOnly = true}) => PipelineGraph(
      nodes: <PipelineNode>[
        node('in', 'input', 'input.files'),
        node('meta', 'transform', 'pdf.metadata', <String, Object?>{
          if (readOnly) 'readOnly': true,
        }),
        node('out', 'output', 'output.save'),
      ],
      edges: const <PipelineEdge>[
        PipelineEdge(from: 'in', to: 'meta'),
        PipelineEdge(from: 'meta', to: 'out'),
      ],
    );
    final result = await const PipelineExecutor().execute(
      graph: graph(),
      inputs: <String>[source.path],
      outputDir: outputDir.path,
      workRoot: workRoot,
      queue: queue,
    );
    expect(result.processedInputs, <String>[source.path]);
    expect(result.failedInputs, isEmpty);
    expect(result.errors, isEmpty);
    expect(result.outputs, isEmpty);
    expect(outputDir.listSync(), isEmpty);
    expectWorkspaceCleaned();

    await expectLater(
      const PipelineExecutor().execute(
        graph: graph(readOnly: false),
        inputs: <String>[source.path],
        outputDir: outputDir.path,
        workRoot: workRoot,
        queue: queue,
      ),
      throwsA(
        isA<EngineException>().having(
          (error) => error.message,
          'message',
          contains('не вернула файлов результата'),
        ),
      ),
    );
    expectWorkspaceCleaned();
  });
}
