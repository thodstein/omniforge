import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/pipeline/pipeline_executor.dart';
import '../../core/pipeline/pipeline_validator.dart';
import '../../engines/pdf/pdf_engine.dart';
import '../../engines/task_pipeline.dart';

/// Регистрирует обработчик задания `pipeline.run` в общей очереди.
///
/// Вход задания:
/// * `pipelineId` — идентификатор сохранённого пайплайна в БД (имеет
///   приоритет над `graph`);
/// * `graph` — встроенный граф (`Map` JSON или JSON-строка) для запуска без
///   сохранения;
/// * `inputs` (или `inputPaths`/`source`) — список входных файлов;
/// * `outputDir` — обязательный каталог результатов;
/// * `variables` — стартовые переменные пайплайна (Map);
/// * `baseDir` — необязательная база для относительных путей входов;
/// * `stopOnError` — остановить пакет после первой ошибки (по умолчанию нет).
///
/// Каждый вход прогоняется независимо через [PipelineExecutor]; ошибка одного
/// файла пакета не прерывает остальные. Если не обработан ни один файл и есть
/// ошибки — задание завершается ошибкой [EngineException]. Прогресс и журнал
/// транслируются в очередь; в `metrics` попадают `processed_inputs`,
/// `failed_inputs`, `skipped_inputs`, `nodes`, `duration_ms`, `outputs_count`,
/// `errors_count`.
void registerPipelineJobHandlers(
  JobQueueService queue, {
  PdfEngine? pdfEngine,
}) {
  queue.registerHandler(
    'pipeline.run',
    (context) => _pipelineRun(context, queue, pdfEngine),
  );
}

Future<JobOutcome> _pipelineRun(
  JobRunContext context,
  JobQueueService queue,
  PdfEngine? pdfEngine,
) async {
  context.cancel.throwIfCancelled();
  final pipelineIdRaw = context.stringOption('pipelineId');
  PipelineGraph? graph;
  String? pipelineId;
  if (pipelineIdRaw != null) {
    pipelineId = pipelineIdRaw;
    final row = await context.database.pipelineById(pipelineId);
    if (row == null) {
      throw EngineException('Пайплайн «$pipelineId» не найден.');
    }
    try {
      graph = PipelineGraph.decode(row.graphJson);
    } on FormatException catch (error) {
      throw EngineException(
        'Не удалось разобрать граф пайплайна «$pipelineId»: ${error.message}',
        cause: error,
      );
    }
  } else {
    final rawGraph = context.input['graph'];
    if (rawGraph is Map) {
      graph = PipelineGraph.fromJson(
        rawGraph.map((key, value) => MapEntry('$key', value)),
      );
    } else if (rawGraph is String && rawGraph.trim().isNotEmpty) {
      try {
        graph = PipelineGraph.decode(rawGraph.trim());
      } on FormatException catch (error) {
        throw EngineException(
          'Не удалось разобрать JSON графа пайплайна: ${error.message}',
          cause: error,
        );
      }
    }
  }
  if (graph == null) {
    throw const EngineException(
      'Не указан пайплайн (pipelineId) или граф (graph).',
    );
  }
  final validationErrors = PipelineValidator.validate(graph);
  if (validationErrors.isNotEmpty) {
    throw EngineException(
      'Некорректный граф пайплайна: ${validationErrors.join(' ')}',
    );
  }
  final inputs = _readInputs(context);
  if (inputs.isEmpty) {
    throw const EngineException(
      'Не переданы входные файлы для пайплайна (inputs/source).',
    );
  }
  final outputDirRaw = context.stringOption('outputDir');
  if (outputDirRaw == null) {
    throw const EngineException('Не указан каталог результатов (outputDir).');
  }
  final baseDir = context.stringOption('baseDir');
  final outputDirectory = Directory(p.normalize(p.absolute(outputDirRaw)));
  try {
    await outputDirectory.create(recursive: true);
  } on FileSystemException catch (error) {
    throw EngineException(
      'Не удалось создать каталог результатов «$outputDirRaw»: '
      '${error.message}',
      cause: error,
    );
  }
  final workRoot = Directory(
    context.workspace.resolveInside(context.workspace.workDir, 'pipeline_run'),
  );
  await workRoot.create(recursive: true);
  context.log(
    'info',
    'Пайплайн ${pipelineId ?? '(встроенный граф)'}: входов '
        '${inputs.length}, узлов ${graph.nodes.length}',
  );
  final result = await PipelineExecutor().execute(
    graph: graph,
    inputs: inputs,
    outputDir: outputDirectory.path,
    baseDir: baseDir,
    workRoot: workRoot,
    queue: queue,
    cancel: context.cancel,
    pdfEngine: pdfEngine,
    variables: _readVariables(context),
    pipelineId: pipelineId,
    jobId: context.jobId,
    stopOnError: context.boolOption('stopOnError'),
    onProgress: (fraction, {stage}) =>
        context.progress(fraction, stage: stage ?? 'Пайплайн'),
    onLog: context.log,
  );
  if (result.processedInputs.isEmpty && result.errors.isNotEmpty) {
    final summary = result.errors
        .take(3)
        .map((error) => error.message)
        .join('; ');
    throw EngineException('Пайплайн не обработал ни одного файла: $summary');
  }
  if (result.processedInputs.isEmpty &&
      result.skippedInputs.isNotEmpty &&
      result.errors.isEmpty) {
    throw const EngineException(
      'Ни один входной файл не подошёл под фильтр входного узла.',
    );
  }
  var bytesIn = 0;
  for (final raw in inputs) {
    final resolved = baseDir != null && !p.isAbsolute(raw)
        ? p.normalize(p.join(p.absolute(baseDir), raw))
        : p.normalize(p.absolute(raw));
    final file = File(resolved);
    if (await file.exists()) bytesIn += await file.length();
  }
  var bytesOut = 0;
  for (final path in result.outputs) {
    final file = File(path);
    if (await file.exists()) bytesOut += await file.length();
  }
  context.log(
    'info',
    'Пайплайн завершён: обработано ${result.processedInputs.length}, '
        'ошибок ${result.failedInputs.length}, выходов ${result.outputs.length}',
  );
  return JobOutcome(
    outputs: result.outputs,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    metrics: <String, Object?>{
      'processed_inputs': result.processedInputs.length,
      'failed_inputs': result.failedInputs.length,
      'skipped_inputs': result.skippedInputs.length,
      'nodes': graph.nodes.length,
      'duration_ms': result.durationMs,
      'outputs_count': result.outputs.length,
      'errors_count': result.errors.length,
    },
  );
}

List<String> _readInputs(JobRunContext context) {
  final raw = context.input['inputs'] ?? context.input['inputPaths'];
  final result = <String>[];
  if (raw is List) {
    for (final item in raw) {
      final value = item == null ? '' : '$item'.trim();
      if (value.isNotEmpty) result.add(value);
    }
  } else if (raw is String && raw.trim().isNotEmpty) {
    result.add(raw.trim());
  }
  if (result.isEmpty) {
    final source = context.sourcePath;
    if (source != null) result.add(source);
  }
  return result;
}

Map<String, Object?> _readVariables(JobRunContext context) {
  final raw = context.input['variables'];
  if (raw is! Map) return const <String, Object?>{};
  return <String, Object?>{
    for (final entry in raw.entries) '${entry.key}': entry.value,
  };
}
