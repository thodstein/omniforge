import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../engines/pdf/pdf_engine.dart';
import '../../engines/task_pipeline.dart';
import '../data/rename_template.dart';
import '../error/app_exception.dart';
import '../extract/metadata_writer.dart';
import '../extract/requisites_extractor.dart';
import '../jobs/job_queue.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../process/temp_file_manager.dart';
import 'pipeline_catalog.dart';
import 'pipeline_validator.dart';

/// Ошибка обработки одного входного файла пайплайна.
class PipelineFailure {
  const PipelineFailure({
    required this.inputPath,
    this.nodeId,
    required this.message,
    this.cause,
  });

  /// Исходный файл, на котором произошла ошибка.
  final String inputPath;

  /// Узел графа, если ошибка произошла при его выполнении.
  final String? nodeId;

  /// Русское сообщение об ошибке.
  final String message;

  /// Исходное исключение (для диагностики).
  final Object? cause;

  Map<String, Object?> toJson() => <String, Object?>{
    'input': inputPath,
    if (nodeId != null) 'node': nodeId,
    'message': message,
  };

  @override
  String toString() => nodeId == null ? message : '[$nodeId] $message';
}

/// Итог выполнения графа пайплайна.
class PipelineExecutionResult {
  const PipelineExecutionResult({
    this.outputs = const <String>[],
    this.intermediateOutputs = const <String>[],
    this.variables = const <String, Object?>{},
    this.outputsByInput = const <String, List<String>>{},
    this.processedInputs = const <String>[],
    this.failedInputs = const <String>[],
    this.skippedInputs = const <String>[],
    this.errors = const <PipelineFailure>[],
    this.durationMs = 0,
  });

  /// Итоговые файлы, сохранённые через output-узлы (включая манифесты).
  final List<String> outputs;

  /// Промежуточные файлы transform/intelligent-узлов (временные, будут
  /// зачищены вместе с workspace; полезны для диагностики/метрик).
  final List<String> intermediateOutputs;

  /// Переменные пайплайна: входные + извлечённые из sidecar (doc_type,
  /// doc_date, inn, org, fio и др.).
  final Map<String, Object?> variables;

  /// Итоговые файлы в разрезе входного файла.
  final Map<String, List<String>> outputsByInput;

  /// Успешно обработанные входные файлы.
  final List<String> processedInputs;

  /// Входные файлы, обработка которых завершилась ошибкой.
  final List<String> failedInputs;

  /// Входные файлы, отфильтрованные входным узлом (например, по расширению).
  final List<String> skippedInputs;

  /// Подробности ошибок по входным файлам.
  final List<PipelineFailure> errors;

  final int durationMs;

  bool get hasErrors => errors.isNotEmpty;
}

/// Исполнитель графа пайплайна поверх [JobQueueService.runInline].
///
/// Каждый входной файл прогоняется через граф независимо. Узлы
/// `transform`/`intelligent` вызывают зарегистрированные обработчики заданий
/// через inline-исполнение (без записи в `jobs`), во временные каталоги
/// `workRoot/pipeline_<run>/<вход>/<узел>/`. Узлы `output` переносят
/// результаты в `outputDir` через SHA-256 и [TempFileManager.commitFile].
/// Временный каталог прогона затирается в `finally`. Отмена
/// ([CancelledException]) пробрасывается наружу; ошибка одного из нескольких
/// входов не прерывает остальные, а при единственном входе выбрасывается
/// [EngineException] с исходной ошибкой.
class PipelineExecutor {
  const PipelineExecutor();

  Future<PipelineExecutionResult> execute({
    required PipelineGraph graph,
    required List<String> inputs,
    required String outputDir,
    required Directory workRoot,
    required JobQueueService queue,
    CancellationToken? cancel,
    PdfEngine? pdfEngine,
    Map<String, Object?> variables = const <String, Object?>{},
    String? baseDir,
    String? pipelineId,
    String? jobId,
    bool stopOnError = false,
    DateTime? now,
    void Function(double fraction, {String? stage})? onProgress,
    void Function(String level, String message)? onLog,
  }) async {
    final validationErrors = PipelineValidator.validate(graph);
    if (validationErrors.isNotEmpty) {
      throw EngineException(
        'Некорректный граф пайплайна: ${validationErrors.join(' ')}',
      );
    }
    final trimmedInputs = inputs
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
    if (trimmedInputs.isEmpty) {
      throw const EngineException('Не переданы входные файлы для пайплайна.');
    }
    final base = baseDir != null && baseDir.trim().isNotEmpty
        ? p.normalize(p.absolute(baseDir.trim()))
        : null;
    final resolvedInputs = <String>[
      for (final raw in trimmedInputs)
        base != null && !p.isAbsolute(raw)
            ? p.normalize(p.join(base, raw))
            : p.normalize(p.absolute(raw)),
    ];
    final outputRoot = Directory(p.normalize(p.absolute(outputDir)));
    final token = cancel ?? CancellationToken();
    final tempManager = queue.tempFileManager;
    final runId = queue.uuid.v4().replaceAll('-', '');
    final runRoot = Directory(
      p.join(workRoot.path, 'pipeline_${runId.substring(0, 12)}'),
    );
    final ordered = _topologicalOrder(graph);
    final nodesById = <String, PipelineNode>{
      for (final node in graph.nodes) node.id: node,
    };
    final incomingEdges = <String, List<PipelineEdge>>{};
    for (final edge in graph.edges) {
      incomingEdges.putIfAbsent(edge.to, () => <PipelineEdge>[]).add(edge);
    }
    final run = _PipelineRun(
      ordered: ordered,
      nodesById: nodesById,
      incomingEdges: incomingEdges,
      queue: queue,
      tempManager: tempManager,
      token: token,
      pdfEngine: pdfEngine,
      pipelineId: pipelineId,
      jobId: jobId,
      stopOnError: stopOnError,
      templateDate: now ?? DateTime.now(),
      inputs: resolvedInputs,
      outputRoot: outputRoot,
      runRoot: runRoot,
      globalVariables: Map<String, Object?>.of(variables),
      reportProgress: onProgress ?? (double fraction, {String? stage}) {},
      log: onLog ?? (String level, String message) {},
    );
    return run.run();
  }

  /// Топологический порядок узлов (алгоритм Кана). При цикле (граф не прошёл
  /// валидацию) выбрасывает [EngineException].
  static List<PipelineNode> _topologicalOrder(PipelineGraph graph) {
    final byId = <String, PipelineNode>{
      for (final node in graph.nodes) node.id: node,
    };
    final indegree = <String, int>{for (final id in byId.keys) id: 0};
    final adjacency = <String, List<String>>{};
    for (final edge in graph.edges) {
      if (!byId.containsKey(edge.from) || !byId.containsKey(edge.to)) continue;
      adjacency.putIfAbsent(edge.from, () => <String>[]).add(edge.to);
      indegree[edge.to] = (indegree[edge.to] ?? 0) + 1;
    }
    final queue = <String>[
      for (final node in graph.nodes)
        if ((indegree[node.id] ?? 0) == 0) node.id,
    ];
    final ordered = <PipelineNode>[];
    final visited = <String>{};
    while (queue.isNotEmpty) {
      final id = queue.removeAt(0);
      if (!visited.add(id)) continue;
      ordered.add(byId[id]!);
      for (final target in adjacency[id] ?? const <String>[]) {
        final remaining = (indegree[target] ?? 0) - 1;
        indegree[target] = remaining;
        if (remaining == 0) queue.add(target);
      }
    }
    if (ordered.length != byId.length) {
      throw const EngineException(
        'Граф пайплайна содержит цикл — выполнение невозможно.',
      );
    }
    return ordered;
  }
}

class _RunFile {
  _RunFile({
    required this.path,
    required this.inputPath,
    required Map<String, Object?> variables,
    this.extractedJson,
  }) : variables = Map<String, Object?>.of(variables);

  String path;
  final String inputPath;
  final Map<String, Object?> variables;
  Map<String, Object?>? extractedJson;
}

class _NodeFailure implements Exception {
  _NodeFailure(this.nodeId, this.message, {this.cause});

  final String nodeId;
  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

class _InputRunResult {
  const _InputRunResult({
    required this.entered,
    required this.outputs,
    required this.intermediateOutputs,
    required this.variables,
  });

  final bool entered;
  final List<String> outputs;
  final List<String> intermediateOutputs;
  final Map<String, Object?> variables;
}

class _SidecarData {
  const _SidecarData(this.json, this.variables);

  final Map<String, Object?> json;
  final Map<String, Object?> variables;
}

class _PipelineRun {
  _PipelineRun({
    required this.ordered,
    required this.nodesById,
    required this.incomingEdges,
    required this.queue,
    required this.tempManager,
    required this.token,
    required this.pdfEngine,
    required this.pipelineId,
    required this.jobId,
    required this.stopOnError,
    required this.templateDate,
    required this.inputs,
    required this.outputRoot,
    required this.runRoot,
    required this.globalVariables,
    required this.reportProgress,
    required this.log,
  });

  final List<PipelineNode> ordered;
  final Map<String, PipelineNode> nodesById;
  final Map<String, List<PipelineEdge>> incomingEdges;
  final JobQueueService queue;
  final TempFileManager tempManager;
  final CancellationToken token;
  final PdfEngine? pdfEngine;
  final String? pipelineId;
  final String? jobId;
  final bool stopOnError;
  final DateTime templateDate;
  final List<String> inputs;
  final Directory outputRoot;
  final Directory runRoot;
  final Map<String, Object?> globalVariables;
  final void Function(double fraction, {String? stage}) reportProgress;
  final void Function(String level, String message) log;

  final List<String> outputs = <String>[];
  final List<String> intermediateOutputs = <String>[];
  final Map<String, List<String>> outputsByInput = <String, List<String>>{};
  final List<String> processedInputs = <String>[];
  final List<String> failedInputs = <String>[];
  final List<String> skippedInputs = <String>[];
  final List<PipelineFailure> errors = <PipelineFailure>[];
  final Map<String, Object?> mergedVariables = <String, Object?>{};
  final Set<String> usedTargets = <String>{};
  final List<String> protectedInputs = <String>[];
  int stagedCounter = 0;

  Future<PipelineExecutionResult> run() async {
    final stopwatch = Stopwatch()..start();
    mergedVariables.addAll(globalVariables);
    protectedInputs.addAll(inputs);
    try {
      await runRoot.create(recursive: true);
      for (var index = 0; index < inputs.length; index++) {
        token.throwIfCancelled();
        final inputPath = inputs[index];
        try {
          await _checkInputFile(inputPath);
          final result = await _runInput(inputPath, index);
          if (!result.entered) {
            skippedInputs.add(inputPath);
            log('info', 'Пропущен входным фильтром: ${p.basename(inputPath)}');
            continue;
          }
          processedInputs.add(inputPath);
          outputsByInput[inputPath] = List<String>.unmodifiable(result.outputs);
          outputs.addAll(result.outputs);
          intermediateOutputs.addAll(result.intermediateOutputs);
          for (final entry in result.variables.entries) {
            mergedVariables[entry.key] = entry.value;
          }
          log(
            'info',
            'Файл обработан: ${p.basename(inputPath)} '
                '(выходов: ${result.outputs.length})',
          );
        } on CancelledException {
          rethrow;
        } on Object catch (error) {
          final failure = _failureFor(inputPath, error);
          failedInputs.add(inputPath);
          errors.add(failure);
          log(
            'error',
            'Ошибка обработки ${p.basename(inputPath)}: ${failure.message}',
          );
          AppLogger.warn(
            'pipeline',
            'Ошибка пайплайна для ${p.basename(inputPath)}: ${failure.message}',
          );
          if (stopOnError) break;
        }
      }
      if (inputs.length == 1 && errors.isNotEmpty) {
        final failure = errors.first;
        final cause = failure.cause;
        if (cause is EngineException) throw cause;
        throw EngineException(failure.message, cause: cause);
      }
      reportProgress(1.0, stage: 'Готово');
      return PipelineExecutionResult(
        outputs: List<String>.unmodifiable(outputs),
        intermediateOutputs: List<String>.unmodifiable(intermediateOutputs),
        variables: Map<String, Object?>.unmodifiable(mergedVariables),
        outputsByInput: Map<String, List<String>>.unmodifiable(outputsByInput),
        processedInputs: List<String>.unmodifiable(processedInputs),
        failedInputs: List<String>.unmodifiable(failedInputs),
        skippedInputs: List<String>.unmodifiable(skippedInputs),
        errors: List<PipelineFailure>.unmodifiable(errors),
        durationMs: stopwatch.elapsedMilliseconds,
      );
    } finally {
      await _cleanupRunRoot();
    }
  }

  Future<void> _checkInputFile(String inputPath) async {
    final type = await FileSystemEntity.type(inputPath, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw EngineException('Входной файл не найден: $inputPath');
    }
    if (type != FileSystemEntityType.file) {
      throw EngineException('Входной путь не является файлом: $inputPath');
    }
  }

  PipelineFailure _failureFor(String inputPath, Object error) {
    if (error is _NodeFailure) {
      return PipelineFailure(
        inputPath: inputPath,
        nodeId: error.nodeId,
        message: error.message,
        cause: error.cause,
      );
    }
    final message = error is AppException ? error.message : '$error';
    return PipelineFailure(
      inputPath: inputPath,
      message: message,
      cause: error,
    );
  }

  /// Пошаговая пауза: если очередь на паузе, конвейер ждёт между узлами
  /// (текущий запущенный процесс не прерывается), пока пауза не снята или
  /// задание не отменено.
  Future<void> _waitIfQueuePaused() async {
    if (!queue.isPaused) return;
    log('info', 'Очередь на паузе: ожидание перед следующим шагом конвейера.');
    final resumed = Completer<void>();
    void onQueueChanged() {
      if (!queue.isPaused && !resumed.isCompleted) {
        resumed.complete();
      }
    }

    queue.addListener(onQueueChanged);
    try {
      if (queue.isPaused) {
        await Future.any<void>(<Future<void>>[
          resumed.future,
          token.whenCancelled,
        ]);
      }
    } finally {
      queue.removeListener(onQueueChanged);
    }
    token.throwIfCancelled();
    if (!queue.isPaused) {
      log('info', 'Пауза очереди снята: конвейер продолжает выполнение.');
    }
  }

  Future<_InputRunResult> _runInput(String inputPath, int inputIndex) async {
    final nodeOutputs = <String, List<_RunFile>>{};
    final conditionTrue = <String, List<_RunFile>>{};
    final conditionFalse = <String, List<_RunFile>>{};
    final finalOutputs = <String>[];
    final intermediates = <String>[];
    final inputVariables = <String, Object?>{...globalVariables};
    var entered = false;
    final totalSteps = inputs.length * ordered.length;
    for (var nodeIndex = 0; nodeIndex < ordered.length; nodeIndex++) {
      token.throwIfCancelled();
      await _waitIfQueuePaused();
      token.throwIfCancelled();
      final node = ordered[nodeIndex];
      final spec = PipelineCatalog.operationById(node.operation);
      if (spec == null) {
        throw _NodeFailure(
          node.id,
          'Операция «${node.operation}» не найдена в каталоге.',
        );
      }
      final stepStart = totalSteps == 0
          ? 0.0
          : (inputIndex * ordered.length + nodeIndex) / totalSteps;
      final stepSpan = totalSteps == 0 ? 1.0 : 1.0 / totalSteps;
      void nodeProgress(double fraction, {String? stage, String? filePath}) {
        final within = fraction.isFinite
            ? fraction.clamp(0.0, 1.0).toDouble()
            : 0.0;
        reportProgress(
          (stepStart + stepSpan * within).clamp(0.0, 1.0).toDouble(),
          stage: stage ?? '${spec.title}: ${p.basename(filePath ?? inputPath)}',
        );
      }

      if (node.type == PipelineNodeTypes.input) {
        if (_matchesInputFilter(node, inputPath)) {
          entered = true;
          nodeOutputs[node.id] = <_RunFile>[
            _RunFile(
              path: inputPath,
              inputPath: inputPath,
              variables: globalVariables,
            ),
          ];
          nodeProgress(1.0, stage: '${spec.title}: ${p.basename(inputPath)}');
        } else {
          nodeOutputs[node.id] = const <_RunFile>[];
          nodeProgress(1.0, stage: '${spec.title}: фильтр');
        }
        continue;
      }

      final incoming = _gatherIncoming(
        node,
        nodeOutputs,
        conditionTrue,
        conditionFalse,
      );

      if (node.type == PipelineNodeTypes.condition) {
        final truthy = <_RunFile>[];
        final falsy = <_RunFile>[];
        if (incoming.isEmpty) {
          nodeProgress(1.0, stage: spec.title);
        }
        for (var i = 0; i < incoming.length; i++) {
          token.throwIfCancelled();
          final file = incoming[i];
          final bool result;
          try {
            result = await _evaluateCondition(node, file);
          } on CancelledException {
            rethrow;
          } on _NodeFailure {
            rethrow;
          } on Object catch (error) {
            throw _NodeFailure(node.id, _errorMessage(error), cause: error);
          }
          if (result) {
            truthy.add(file);
          } else {
            falsy.add(file);
          }
          log(
            'info',
            'Условие «${spec.title}» (${node.id}) для '
                '${p.basename(file.path)}: ${result ? 'да' : 'нет'}',
          );
          nodeProgress(
            (i + 1) / incoming.length,
            stage: '${spec.title}: ${p.basename(file.path)}',
          );
        }
        nodeOutputs[node.id] = incoming;
        conditionTrue[node.id] = truthy;
        conditionFalse[node.id] = falsy;
        continue;
      }

      if (node.type == PipelineNodeTypes.transform ||
          node.type == PipelineNodeTypes.intelligent) {
        final produced = <_RunFile>[];
        final nodeDir = Directory(
          p.join(runRoot.path, 'in_$inputIndex', _safeSegment(node.id)),
        );
        if (incoming.isNotEmpty) {
          await nodeDir.create(recursive: true);
        } else {
          nodeProgress(1.0, stage: spec.title);
        }

        Future<List<_RunFile>> acceptOutcome(
          JobOutcome outcome, {
          required _RunFile baseFile,
          required Map<String, Object?> jobInput,
        }) async {
          if (outcome.outputs.isEmpty) {
            if (_allowsEmptyOutputs(node, spec, jobInput)) {
              log(
                'info',
                'Узел «${node.id}» (${spec.title}): файлов результата нет '
                    '(допустимо).',
              );
              return const <_RunFile>[];
            }
            throw EngineException(
              'Операция «${spec.title}» не вернула файлов результата.',
            );
          }
          final producedFiles = <_RunFile>[];
          final extractedUpdates = <String, Object?>{};
          Map<String, Object?>? lastExtractedJson;
          for (final rawOutput in outcome.outputs) {
            final outputPath = p.normalize(rawOutput);
            if (!await File(outputPath).exists()) {
              throw EngineException(
                'Результат операции «${spec.title}» не найден: '
                '${p.basename(outputPath)}',
              );
            }
            final child = _RunFile(
              path: outputPath,
              inputPath: inputPath,
              variables: baseFile.variables,
              extractedJson: baseFile.extractedJson,
            );
            final sidecar = await _readSidecar(child);
            if (sidecar != null) {
              child.extractedJson = sidecar.json;
              extractedUpdates.addAll(sidecar.variables);
              lastExtractedJson = sidecar.json;
            }
            produced.add(child);
            producedFiles.add(child);
            if (!_isSidecarPath(outputPath)) {
              intermediates.add(outputPath);
            }
          }
          if (extractedUpdates.isNotEmpty) {
            for (final child in producedFiles) {
              child.variables.addAll(extractedUpdates);
              child.extractedJson ??= lastExtractedJson;
            }
            inputVariables.addAll(extractedUpdates);
          }
          return producedFiles;
        }

        if (incoming.isNotEmpty) {
          final jobKind = spec.jobKind ?? node.operation;
          final derivedPdfMerge =
              node.operation == 'pdf.merge' &&
              _parsePathListParam(node.params['sources']).isEmpty;
          final derivedPdfDiff =
              node.operation == 'pdf.diff' &&
              _parsePathListParam(node.params['sources']).isEmpty;
          final derivedSpreadsheetDiff =
              node.operation == 'spreadsheet.diff' &&
              (_stringParam(node.params, 'left') == null ||
                  _stringParam(node.params, 'right') == null);
          final batchInvocation =
              spec.passInputsList ||
              derivedPdfMerge ||
              derivedPdfDiff ||
              derivedSpreadsheetDiff;

          if (batchInvocation) {
            final first = incoming.first;
            final jobInput = _jobInputFor(node, spec);
            jobInput['source'] = first.path;
            jobInput['outputDir'] = nodeDir.path;
            if (spec.passInputsList) {
              final explicit = _parsePathListParam(node.params['inputs']);
              jobInput['inputs'] = explicit.isNotEmpty
                  ? explicit
                  : <String>[for (final file in incoming) file.path];
            }
            if (node.operation == 'pdf.merge' || node.operation == 'pdf.diff') {
              final sources = _parsePathListParam(jobInput['sources']);
              jobInput['sources'] = sources.isNotEmpty
                  ? sources
                  : <String>[for (final file in incoming) file.path];
            }
            if (node.operation == 'spreadsheet.diff') {
              var left = _stringParam(node.params, 'left');
              var right = _stringParam(node.params, 'right');
              if (left == null || right == null) {
                final used = <String>{?left, ?right};
                for (final file in incoming) {
                  if (left == null && !used.contains(file.path)) {
                    left = file.path;
                    used.add(file.path);
                    continue;
                  }
                  if (right == null && !used.contains(file.path)) {
                    right = file.path;
                    used.add(file.path);
                    break;
                  }
                }
              }
              if (left != null) {
                jobInput['left'] = left;
              } else {
                jobInput.remove('left');
              }
              if (right != null) {
                jobInput['right'] = right;
              } else {
                jobInput.remove('right');
              }
            }
            final mergedVariables = <String, Object?>{};
            for (final file in incoming) {
              mergedVariables.addAll(file.variables);
            }
            final baseFile = _RunFile(
              path: first.path,
              inputPath: inputPath,
              variables: mergedVariables,
              extractedJson: first.extractedJson,
            );
            try {
              final outcome = await queue.runInline(
                jobKind,
                jobInput,
                cancel: token,
                pipelineId: pipelineId,
                onProgress: (fraction, {stage}) => nodeProgress(
                  fraction.isFinite ? fraction.clamp(0.0, 1.0).toDouble() : 0.0,
                  stage: stage == null ? spec.title : '${spec.title}: $stage',
                ),
                onLog: log,
              );
              token.throwIfCancelled();
              final producedFiles = await acceptOutcome(
                outcome,
                baseFile: baseFile,
                jobInput: jobInput,
              );
              log(
                'info',
                'Узел «${node.id}» (${spec.title}): файлов '
                    '${incoming.length} → результатов ${producedFiles.length}',
              );
            } on CancelledException {
              rethrow;
            } on _NodeFailure {
              rethrow;
            } on Object catch (error) {
              throw _NodeFailure(node.id, _errorMessage(error), cause: error);
            }
          } else {
            for (var i = 0; i < incoming.length; i++) {
              token.throwIfCancelled();
              final file = incoming[i];
              final jobInput = _jobInputFor(node, spec);
              jobInput['source'] = file.path;
              jobInput['outputDir'] = nodeDir.path;
              if (node.operation == 'pdf.merge' ||
                  node.operation == 'pdf.diff') {
                final sources = _parsePathListParam(jobInput['sources']);
                if (sources.isNotEmpty) {
                  jobInput['sources'] = sources;
                }
              }
              if (node.operation == 'spreadsheet.diff') {
                final left = _stringParam(node.params, 'left');
                final right = _stringParam(node.params, 'right');
                if (left != null) jobInput['left'] = left;
                if (right != null) jobInput['right'] = right;
              }
              try {
                final outcome = await queue.runInline(
                  jobKind,
                  jobInput,
                  cancel: token,
                  pipelineId: pipelineId,
                  onProgress: (fraction, {stage}) => nodeProgress(
                    (i + (fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0)) /
                        incoming.length,
                    stage: stage == null
                        ? '${spec.title}: ${p.basename(file.path)}'
                        : '${spec.title}: $stage',
                  ),
                  onLog: log,
                );
                token.throwIfCancelled();
                final producedFiles = await acceptOutcome(
                  outcome,
                  baseFile: file,
                  jobInput: jobInput,
                );
                log(
                  'info',
                  'Узел «${node.id}» (${spec.title}): '
                      '${p.basename(file.path)} → файлов '
                      '${producedFiles.length}',
                );
              } on CancelledException {
                rethrow;
              } on _NodeFailure {
                rethrow;
              } on Object catch (error) {
                throw _NodeFailure(node.id, _errorMessage(error), cause: error);
              }
            }
          }
        }
        nodeOutputs[node.id] = produced;
        continue;
      }

      if (node.type == PipelineNodeTypes.output) {
        try {
          if (node.operation == 'output.save') {
            final saved = await _saveOutputs(
              node,
              spec,
              incoming,
              nodeProgress,
            );
            nodeOutputs[node.id] = saved;
            finalOutputs.addAll(saved.map((file) => file.path));
          } else if (node.operation == 'output.manifest') {
            final manifests = await _writeManifests(
              node,
              spec,
              incoming,
              nodeProgress,
            );
            nodeOutputs[node.id] = const <_RunFile>[];
            finalOutputs.addAll(manifests);
          } else {
            throw EngineException(
              'Операция выхода «${node.operation}» не поддерживается.',
            );
          }
        } on CancelledException {
          rethrow;
        } on _NodeFailure {
          rethrow;
        } on Object catch (error) {
          throw _NodeFailure(node.id, _errorMessage(error), cause: error);
        }
        continue;
      }

      throw _NodeFailure(node.id, 'Неподдерживаемый тип узла «${node.type}».');
    }
    return _InputRunResult(
      entered: entered,
      outputs: finalOutputs,
      intermediateOutputs: intermediates,
      variables: inputVariables,
    );
  }

  /// Формирует `input` обработчика: параметры узла + значения по умолчанию из
  /// каталога (для отсутствующих/пустых параметров) + дополнительные ключи
  /// (совместимость вперёд).
  Map<String, Object?> _jobInputFor(
    PipelineNode node,
    PipelineOperationSpec spec,
  ) {
    final input = <String, Object?>{};
    for (final param in spec.params) {
      final raw = node.params[param.key];
      if (raw != null) {
        input[param.key] = raw;
      } else if (param.defaultValue != null) {
        input[param.key] = param.defaultValue;
      }
    }
    for (final entry in node.params.entries) {
      if (!input.containsKey(entry.key) && entry.value != null) {
        input[entry.key] = entry.value;
      }
    }
    return input;
  }

  /// Допустим ли пустой список результатов для узла (например,
  /// `pdf.metadata` с `readOnly: true` возвращает только метрики).
  bool _allowsEmptyOutputs(
    PipelineNode node,
    PipelineOperationSpec spec,
    Map<String, Object?> jobInput,
  ) {
    if (!spec.allowNoOutputs) return false;
    if (node.operation == 'pdf.metadata') {
      return _boolParam(jobInput, 'readOnly') ?? false;
    }
    return true;
  }

  List<_RunFile> _gatherIncoming(
    PipelineNode node,
    Map<String, List<_RunFile>> nodeOutputs,
    Map<String, List<_RunFile>> conditionTrue,
    Map<String, List<_RunFile>> conditionFalse,
  ) {
    final edges = incomingEdges[node.id] ?? const <PipelineEdge>[];
    if (edges.isEmpty) return const <_RunFile>[];
    final merged = <_RunFile>[];
    final seenPaths = <String>{};
    void append(Iterable<_RunFile> files) {
      for (final file in files) {
        if (seenPaths.add(_pathKey(file.path))) merged.add(file);
      }
    }

    for (final edge in edges) {
      final source = nodesById[edge.from];
      if (source == null) continue;
      if (source.type == PipelineNodeTypes.condition) {
        final label = edge.condition?.trim().toLowerCase();
        if (label == 'true') {
          append(conditionTrue[source.id] ?? const <_RunFile>[]);
        } else if (label == 'false') {
          append(conditionFalse[source.id] ?? const <_RunFile>[]);
        } else {
          append(nodeOutputs[source.id] ?? const <_RunFile>[]);
        }
      } else {
        append(nodeOutputs[edge.from] ?? const <_RunFile>[]);
      }
    }
    return merged;
  }

  bool _matchesInputFilter(PipelineNode node, String inputPath) {
    final raw = _stringParam(node.params, 'extensions');
    if (raw == null) return true;
    final allowed = raw
        .split(RegExp(r'[,;\s]+'))
        .map(
          (item) => item.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), ''),
        )
        .where((item) => item.isNotEmpty)
        .toSet();
    if (allowed.isEmpty) return true;
    final extension = p
        .extension(inputPath)
        .replaceFirst('.', '')
        .toLowerCase();
    if (extension.isEmpty) return false;
    return allowed.contains(extension);
  }

  Future<bool> _evaluateCondition(PipelineNode node, _RunFile file) async {
    switch (node.operation) {
      case 'condition.fileSize':
        final bytes = await File(file.path).length();
        final hasBytes = _isValuePresent(node.params['bytes']);
        final threshold = hasBytes
            ? (_intParam(node.params, 'bytes') ?? 0).toDouble()
            : (_doubleParam(node.params, 'megabytes') ?? 0) * 1024 * 1024;
        final operator = (_stringParam(node.params, 'operator') ?? 'gt')
            .toLowerCase();
        return switch (operator) {
          'gt' => bytes > threshold,
          'lt' => bytes < threshold,
          'ge' => bytes >= threshold,
          'le' => bytes <= threshold,
          _ => throw EngineException(
            'Неизвестный оператор сравнения размера «$operator».',
          ),
        };
      case 'condition.extensionIn':
        final extension = p
            .extension(file.path)
            .replaceFirst('.', '')
            .toLowerCase();
        if (extension.isEmpty) return false;
        final raw = _stringParam(node.params, 'extensions') ?? '';
        final allowed = raw
            .split(RegExp(r'[,;\s]+'))
            .map(
              (item) =>
                  item.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), ''),
            )
            .where((item) => item.isNotEmpty)
            .toSet();
        return allowed.contains(extension);
      case 'condition.nameMatches':
        final pattern = _stringParam(node.params, 'pattern');
        if (pattern == null) {
          throw const EngineException('Не задан шаблон имени файла (pattern).');
        }
        try {
          return RegExp(pattern).hasMatch(p.basename(file.path));
        } on FormatException catch (error) {
          throw EngineException(
            'Некорректное регулярное выражение «$pattern»: ${error.message}',
            cause: error,
          );
        }
      case 'condition.variableEquals':
        final variable = _stringParam(node.params, 'variable') ?? '';
        final expected = _stringParam(node.params, 'value') ?? '';
        final actual = file.variables[variable];
        if (actual == null) return false;
        return '$actual'.trim() == expected.trim();
      case 'condition.hasTextLayer':
        if (p.extension(file.path).toLowerCase() != '.pdf') return false;
        final engine = pdfEngine;
        if (engine == null) {
          log(
            'warn',
            'Условие hasTextLayer: PDF-движок не передан — результат «нет».',
          );
          return false;
        }
        final minChars = _intParam(node.params, 'minChars') ?? 20;
        try {
          final structured = await engine.extractStructured(
            File(file.path),
            cancel: token,
          );
          token.throwIfCancelled();
          var textLength = 0;
          for (final page in structured.pages) {
            textLength += page.lines
                .map((line) => line.text.trim())
                .where((text) => text.isNotEmpty)
                .join(' ')
                .length;
          }
          return textLength >= minChars;
        } on CancelledException {
          rethrow;
        } on Object catch (error) {
          log(
            'warn',
            'Не удалось прочитать текстовый слой '
                '${p.basename(file.path)}: $error',
          );
          return false;
        }
      default:
        throw EngineException(
          'Неизвестная условная операция «${node.operation}».',
        );
    }
  }

  Future<List<_RunFile>> _saveOutputs(
    PipelineNode node,
    PipelineOperationSpec spec,
    List<_RunFile> incoming,
    void Function(double fraction, {String? stage, String? filePath}) report,
  ) async {
    if (incoming.isEmpty) {
      report(1.0, stage: spec.title);
      return const <_RunFile>[];
    }
    final subdir = _stringParam(node.params, 'subdir') ?? '';
    final destDir = _resolveSafeSubdir(outputRoot, subdir);
    await destDir.create(recursive: true);
    final template = (_stringParam(node.params, 'nameTemplate') ?? '').trim();
    final transliterate = _boolParam(node.params, 'transliterate') ?? false;
    final regexPattern = _stringParam(node.params, 'regexPattern');
    final targetByOldPath = <String, String>{};
    final targetByFile = <_RunFile, String>{};
    var counter = 1;

    final regular = <_RunFile>[];
    final sidecars = <_RunFile>[];
    for (final file in incoming) {
      if (_isSidecarPath(file.path)) {
        sidecars.add(file);
      } else {
        regular.add(file);
      }
    }
    for (final file in regular) {
      final name = _renderSaveName(
        template: template,
        originalName: p.basename(file.path),
        variables: file.variables,
        transliterate: transliterate,
        regexPattern: regexPattern,
        counter: counter++,
      );
      final target = _uniqueTarget(destDir.path, name);
      targetByFile[file] = target;
      targetByOldPath[_pathKey(file.path)] = target;
    }
    for (final file in sidecars) {
      final json = await _readJsonMap(file.path);
      final oldOutputPath = _sidecarOutputOldPath(json);
      final linkedTarget = oldOutputPath == null
          ? null
          : targetByOldPath[_pathKey(oldOutputPath)];
      String target;
      final baseName = p.basename(file.path);
      if (template.isNotEmpty && linkedTarget != null) {
        target = _uniqueTarget(
          destDir.path,
          '${p.basename(linkedTarget)}.omniforge.json',
        );
      } else if (template.isNotEmpty) {
        final pairedBase = baseName.substring(
          0,
          baseName.length - '.omniforge.json'.length,
        );
        final rendered = _renderSaveName(
          template: template,
          originalName: pairedBase,
          variables: file.variables,
          transliterate: transliterate,
          regexPattern: regexPattern,
          counter: counter++,
        );
        final pairedExt = p.extension(pairedBase);
        final withExt =
            pairedExt.isNotEmpty &&
                !rendered.toLowerCase().endsWith(pairedExt.toLowerCase())
            ? '$rendered$pairedExt'
            : rendered;
        target = _uniqueTarget(destDir.path, '$withExt.omniforge.json');
      } else {
        target = _uniqueTarget(
          destDir.path,
          RenameTemplate.sanitizeFileName(baseName),
        );
      }
      targetByFile[file] = target;
      targetByOldPath[_pathKey(file.path)] = target;
    }

    final commitDir = Directory(p.join(runRoot.path, 'commit', 'save'));
    await commitDir.create(recursive: true);
    final saved = <_RunFile>[];
    for (var i = 0; i < incoming.length; i++) {
      token.throwIfCancelled();
      final file = incoming[i];
      final target = targetByFile[file]!;
      final staged = File(
        p.join(
          commitDir.path,
          's_${stagedCounter++}_${RenameTemplate.sanitizeFileName(p.basename(target))}',
        ),
      );
      await staged.parent.create(recursive: true);
      if (_isSidecarPath(file.path)) {
        final rewritten = await _rewriteSidecarForSave(
          file.path,
          targetByOldPath,
        );
        if (rewritten != null) {
          await staged.writeAsString(rewritten, encoding: utf8, flush: true);
        } else {
          await File(file.path).copy(staged.path);
        }
      } else {
        await File(file.path).copy(staged.path);
      }
      final sha = await tempManager.sha256OfFile(staged);
      final committed = await tempManager.commitFile(
        stagedFile: staged,
        targetPath: target,
        expectedSha256: sha,
        overwrite: false,
      );
      log('info', 'Сохранено: $committed (SHA-256 ${sha.substring(0, 12)}…)');
      saved.add(
        _RunFile(
          path: committed,
          inputPath: file.inputPath,
          variables: file.variables,
          extractedJson: file.extractedJson,
        ),
      );
      report(
        (i + 1) / incoming.length,
        stage: '${spec.title}: ${p.basename(committed)}',
        filePath: committed,
      );
    }
    return saved;
  }

  Future<List<String>> _writeManifests(
    PipelineNode node,
    PipelineOperationSpec spec,
    List<_RunFile> incoming,
    void Function(double fraction, {String? stage, String? filePath}) report,
  ) async {
    if (incoming.isEmpty) {
      report(1.0, stage: spec.title);
      return const <String>[];
    }
    final subdir = _stringParam(node.params, 'subdir') ?? '';
    final destDir = _resolveSafeSubdir(outputRoot, subdir);
    await destDir.create(recursive: true);
    final extractRequisites =
        _boolParam(node.params, 'extractRequisites') ?? true;
    final textVariable = _stringParam(node.params, 'textVariable') ?? 'text';
    final pipelineLabel = (pipelineId == null || pipelineId!.trim().isEmpty)
        ? 'pipeline'
        : pipelineId!.trim();
    final commitDir = Directory(p.join(runRoot.path, 'commit', 'manifest'));
    await commitDir.create(recursive: true);
    final manifests = <String>[];
    for (var i = 0; i < incoming.length; i++) {
      token.throwIfCancelled();
      final file = incoming[i];
      final isSidecar = _isSidecarPath(file.path);
      final baseName = p.basename(file.path);
      final sidecarName = isSidecar ? baseName : '$baseName.omniforge.json';
      final target = _uniqueTarget(destDir.path, sidecarName);
      final existing = isSidecar
          ? await _readJsonMap(file.path)
          : file.extractedJson;
      var requisites = _emptyRequisites();
      String? sourceText;
      final extra = <String, Object?>{'pipeline_used': pipelineLabel};
      if (existing != null) {
        final entities = existing['extracted_entities'];
        if (entities is Map) {
          extra['extracted_entities'] = entities.map(
            (key, value) => MapEntry('$key', value),
          );
        }
        final ocr = existing['ocr'];
        if (ocr is Map) {
          extra['ocr'] = ocr.map((key, value) => MapEntry('$key', value));
        }
      } else if (extractRequisites) {
        final fromVariable = file.variables[textVariable];
        if (fromVariable is String && fromVariable.trim().isNotEmpty) {
          sourceText = fromVariable;
        } else if (_isTextResult(file.path)) {
          sourceText = await _readTextFileSafely(file.path);
        }
        if (sourceText != null && sourceText.trim().isNotEmpty) {
          requisites = RequisitesExtractor.extract(sourceText);
        }
      }
      final staged = File(
        p.join(commitDir.path, 'm_${stagedCounter++}.omniforge.json'),
      );
      await staged.parent.create(recursive: true);
      final outputPath = _isInsideDir(outputRoot.path, file.path)
          ? file.path
          : null;
      await OmniforgeJsonBuilder.write(
        staged,
        sourcePath: file.inputPath,
        outputPath: outputPath,
        jobId: jobId,
        requisites: requisites,
        ocrText: sourceText,
        extra: extra,
      );
      final sha = await tempManager.sha256OfFile(staged);
      final committed = await tempManager.commitFile(
        stagedFile: staged,
        targetPath: target,
        expectedSha256: sha,
        overwrite: false,
      );
      log('info', 'Манифест сохранён: $committed');
      manifests.add(committed);
      report(
        (i + 1) / incoming.length,
        stage: '${spec.title}: ${p.basename(committed)}',
        filePath: committed,
      );
    }
    return manifests;
  }

  Future<_SidecarData?> _readSidecar(_RunFile file) async {
    if (!_isSidecarPath(file.path)) return null;
    final json = await _readJsonMap(file.path);
    if (json == null) return null;
    return _SidecarData(json, _variablesFromSidecar(json));
  }

  Future<Map<String, Object?>?> _readJsonMap(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is! Map) return null;
      return decoded.map((key, value) => MapEntry('$key', value));
    } on Object catch (error) {
      log('warn', 'Не удалось разобрать JSON ${p.basename(path)}: $error');
      return null;
    }
  }

  Future<String?> _rewriteSidecarForSave(
    String sidecarPath,
    Map<String, String> targetByOldPath,
  ) async {
    final json = await _readJsonMap(sidecarPath);
    if (json == null) return null;
    var changed = false;
    final oldOutputPath = _sidecarOutputOldPath(json);
    if (oldOutputPath != null) {
      final newTarget = targetByOldPath[_pathKey(oldOutputPath)];
      final output = json['output'];
      if (newTarget != null && output is Map) {
        final updated = output.map((key, value) => MapEntry('$key', value));
        updated['path'] = p.normalize(p.absolute(newTarget));
        updated['filename'] = p.basename(newTarget);
        json['output'] = updated;
        changed = true;
      }
    }
    final label = pipelineId?.trim();
    if (label != null && label.isNotEmpty && json['pipeline_used'] != label) {
      json['pipeline_used'] = label;
      changed = true;
    }
    if (!changed) return null;
    return '${const JsonEncoder.withIndent('  ').convert(json)}\n';
  }

  String? _sidecarOutputOldPath(Map<String, Object?>? json) {
    if (json == null) return null;
    final output = json['output'];
    if (output is! Map) return null;
    final path = output['path'];
    if (path is String && path.trim().isNotEmpty) return path.trim();
    return null;
  }

  Map<String, Object?> _variablesFromSidecar(Map<String, Object?> json) {
    final vars = <String, Object?>{};
    void put(String key, Object? value) {
      if (value == null) return;
      if (value is String) {
        final trimmed = value.trim();
        if (trimmed.isNotEmpty) vars[key] = trimmed;
      } else {
        vars[key] = value;
      }
    }

    final rawEntities = json['extracted_entities'];
    if (rawEntities is! Map) return vars;
    final section = rawEntities.map((key, value) => MapEntry('$key', value));
    final category = section['detected_category'];
    if (category is String) put('doc_type', category);
    final dates = section['dates_found'];
    if (dates is List && dates.isNotEmpty && dates.first is Map) {
      final iso = (dates.first as Map)['date_iso'];
      if (iso is String) {
        put('doc_date', iso);
        if (RegExp(r'^\d{4}').hasMatch(iso.trim())) {
          put('doc_year', iso.trim().substring(0, 4));
        }
      }
    }
    final bank = section['bank_details'];
    if (bank is Map) {
      void firstOf(String key, String variable) {
        final list = bank[key];
        if (list is! List || list.isEmpty) return;
        final first = list.first;
        final value = first is Map
            ? (first['account'] ?? first['value'] ?? first['number'])
            : first;
        if (value == null) return;
        put(variable, '$value');
      }

      firstOf('inn', 'inn');
      firstOf('ogrn', 'ogrn');
      firstOf('kpp', 'kpp');
      firstOf('bik', 'bik');
      firstOf('snils', 'snils');
      firstOf('accounts', 'account');
    }
    final organizations = section['organizations'];
    if (organizations is List &&
        organizations.isNotEmpty &&
        organizations.first is Map) {
      put('org', (organizations.first as Map)['name']);
    }
    final persons = section['persons'];
    if (persons is List && persons.isNotEmpty && persons.first is Map) {
      put('fio', (persons.first as Map)['name']);
    }
    final numbers = section['document_numbers'];
    if (numbers is List && numbers.isNotEmpty && numbers.first is Map) {
      put('doc_number', (numbers.first as Map)['value']);
    }
    final amounts = section['amounts'];
    if (amounts is List && amounts.isNotEmpty && amounts.first is Map) {
      final first = amounts.first as Map;
      put('amount', first['amount']);
      put('currency', first['currency']);
    }
    final entities = section['entities'];
    if (entities is List) {
      for (final raw in entities) {
        if (raw is! Map) continue;
        final type = raw['type'];
        final value = raw['value'];
        if (type is! String || value == null) continue;
        final mapped = switch (type) {
          'date' => 'doc_date',
          'inn' => 'inn',
          'ogrn' => 'ogrn',
          'kpp' => 'kpp',
          'bik' => 'bik',
          'snils' => 'snils',
          'account' => 'account',
          'org' => 'org',
          'fio' => 'fio',
          'amount' => 'amount',
          'contract' ||
          'act' ||
          'order' ||
          'invoice' ||
          'waybill' ||
          'power_of_attorney' ||
          'policy' => 'doc_number',
          _ => null,
        };
        if (mapped != null && !vars.containsKey(mapped)) {
          put(mapped, '$value');
        }
      }
    }
    return vars;
  }

  String _renderSaveName({
    required String template,
    required String originalName,
    required Map<String, Object?> variables,
    required bool transliterate,
    required String? regexPattern,
    required int counter,
  }) {
    if (template.isEmpty) {
      return RenameTemplate.sanitizeFileName(p.basename(originalName));
    }
    final metadata = <String, String>{};
    for (final entry in variables.entries) {
      final value = entry.value;
      if (value == null) continue;
      metadata[entry.key] = '$value';
    }
    String rendered;
    try {
      rendered = RenameTemplate.render(
        template,
        originalName: originalName,
        metadata: metadata,
        counter: counter,
        date: templateDate,
        regexPattern: regexPattern,
        transliterate: transliterate,
      );
    } on RenameTemplateException catch (error) {
      throw EngineException(
        'Ошибка шаблона имени «$template»: ${error.message}',
        cause: error,
      );
    }
    final extension = p.extension(originalName);
    if (extension.isNotEmpty &&
        !rendered.toLowerCase().endsWith(extension.toLowerCase())) {
      return RenameTemplate.sanitizeFileName('$rendered$extension');
    }
    return RenameTemplate.sanitizeFileName(rendered);
  }

  String _uniqueTarget(String dir, String rawName) {
    final sanitized = RenameTemplate.sanitizeFileName(rawName);
    var candidateName = sanitized;
    var suffix = 2;
    while (true) {
      final candidate = p.join(dir, candidateName);
      final key = _pathKey(candidate);
      final forbidden =
          usedTargets.contains(key) ||
          protectedInputs.any((input) => _pathKey(input) == key) ||
          FileSystemEntity.typeSync(candidate, followLinks: false) !=
              FileSystemEntityType.notFound;
      if (!forbidden) {
        usedTargets.add(key);
        return candidate;
      }
      candidateName = _appendNumericSuffix(sanitized, suffix);
      suffix++;
      if (suffix > 100000) {
        throw EngineException(
          'Не удалось подобрать свободное имя файла в каталоге «$dir».',
        );
      }
    }
  }

  String _appendNumericSuffix(String name, int number) {
    const sidecarSuffix = '.omniforge.json';
    if (name.toLowerCase().endsWith(sidecarSuffix) &&
        name.length > sidecarSuffix.length) {
      final stem = name.substring(0, name.length - sidecarSuffix.length);
      return '${stem}_$number$sidecarSuffix';
    }
    final extension = p.extension(name);
    if (extension.isNotEmpty && extension != name) {
      final stem = name.substring(0, name.length - extension.length);
      return '${stem}_$number$extension';
    }
    return '${name}_$number';
  }

  Directory _resolveSafeSubdir(Directory root, String subdir) {
    final trimmed = subdir.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) return root;
    if (trimmed.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(trimmed)) {
      throw EngineException(
        'Подкаталог результатов не может быть абсолютным: $subdir',
      );
    }
    final segments = trimmed
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.any((segment) => segment == '..' || segment == '.')) {
      throw const EngineException(
        'Подкаталог результатов не может содержать «..» или «.».',
      );
    }
    return Directory(p.joinAll(<String>[root.path, ...segments]));
  }

  Future<String?> _readTextFileSafely(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      if (bytes.isEmpty) return null;
      const maxBytes = 4 * 1024 * 1024;
      final slice = bytes.length > maxBytes
          ? bytes.sublist(0, maxBytes)
          : bytes;
      return utf8.decode(slice, allowMalformed: true);
    } on Object catch (error) {
      log('warn', 'Не удалось прочитать текст ${p.basename(path)}: $error');
      return null;
    }
  }

  Future<void> _cleanupRunRoot() async {
    try {
      if (!await runRoot.exists()) return;
      final files = <File>[];
      final links = <Link>[];
      final dirs = <Directory>[];
      await for (final entity in runRoot.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          files.add(entity);
        } else if (entity is Link) {
          links.add(entity);
        } else if (entity is Directory) {
          dirs.add(entity);
        }
      }
      for (final file in files) {
        await tempManager.shredFile(file);
      }
      for (final link in links) {
        try {
          await link.delete();
        } on Object catch (error) {
          AppLogger.debug('pipeline', 'Удаление ссылки не удалось: $error');
        }
      }
      dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
      for (final dir in dirs) {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
      if (await runRoot.exists()) await runRoot.delete(recursive: true);
    } on Object catch (error) {
      AppLogger.warn(
        'pipeline',
        'Не удалось зачистить временный каталог пайплайна: $error',
      );
    }
  }
}

/* ------------------------------------------------------------- утилиты */

String _errorMessage(Object error) {
  if (error is AppException) return error.message;
  return '$error';
}

bool _isSidecarPath(String path) =>
    path.toLowerCase().endsWith('.omniforge.json');

bool _isTextResult(String path) {
  final extension = p.extension(path).toLowerCase();
  return extension == '.txt' || extension == '.md';
}

String _safeSegment(String raw) {
  final sanitized = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
    return 'node';
  }
  return sanitized;
}

String _pathKey(String path) {
  final normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

bool _isInsideDir(String root, String path) {
  final rootNorm = p.normalize(p.absolute(root));
  final pathNorm = p.normalize(p.absolute(path));
  if (Platform.isWindows) {
    return p.isWithin(rootNorm.toLowerCase(), pathNorm.toLowerCase());
  }
  return p.isWithin(rootNorm, pathNorm);
}

bool _isValuePresent(Object? raw) {
  if (raw == null) return false;
  if (raw is String) return raw.trim().isNotEmpty;
  return true;
}

/// Разбирает список путей из параметра узла: JSON-массив, массив строк,
/// многострочный текст (по одному пути в строке) или одиночный путь.
List<String> _parsePathListParam(Object? raw) {
  if (raw == null) return const <String>[];
  if (raw is List) {
    return raw
        .map((item) => item == null ? '' : '$item'.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <String>[];
    if (trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return decoded
              .map((item) => item == null ? '' : '$item'.trim())
              .where((item) => item.isNotEmpty)
              .toList(growable: false);
        }
      } on FormatException {
        // Не JSON-массив — разбираем как многострочный список путей.
      }
    }
    return trimmed
        .split(RegExp(r'\r?\n'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
  return const <String>[];
}

String? _stringParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  if (raw == null) return null;
  final value = '$raw'.trim();
  return value.isEmpty ? null : value;
}

int? _intParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  if (raw is int) return raw;
  if (raw is num) {
    return raw.isFinite && raw == raw.roundToDouble() ? raw.toInt() : null;
  }
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

double? _doubleParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  if (raw is num) return raw.isFinite ? raw.toDouble() : null;
  if (raw is String) {
    return double.tryParse(raw.trim().replaceAll(',', '.'));
  }
  return null;
}

bool? _boolParam(Map<String, Object?> params, String key) {
  final raw = params[key];
  if (raw is bool) return raw;
  if (raw is num) {
    if (raw == 0) return false;
    if (raw == 1) return true;
    return null;
  }
  if (raw is String) {
    final text = raw.trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
  }
  return null;
}

RequisitesResult _emptyRequisites() {
  return const RequisitesResult(
    dates: <ExtractedDate>[],
    documentNumbers: <ExtractedDocumentNumber>[],
    amounts: <ExtractedAmount>[],
    bankDetails: ExtractedBankDetails(
      inn: <String>[],
      ogrn: <String>[],
      snils: <String>[],
      kpp: <String>[],
      bik: <String>[],
      accounts: <ExtractedBankAccount>[],
    ),
    organizations: <ExtractedOrganization>[],
    persons: <ExtractedPerson>[],
    documentCategory: 'other',
    keywords: <String>[],
    entities: <ExtractedEntity>[],
  );
}
