import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/watch/watch_folder_providers.dart';
import '../../integration/api/api_providers.dart';
import '../../integration/api/webhooks.dart';
import '../../platform/android_content_provider.dart';
import '../../platform/android_external_intents.dart';
import '../../platform/android_foreground_service.dart';
import '../../platform/windows_shell.dart';
import '../image_tools/image_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../scanner/scanner_screen.dart';
import '../settings/integration_section.dart' show IntegrationKeys;
import '../shell/shell_tab_provider.dart';

/// Допустимые действия контекстного меню Проводника (`--action`).
const Set<String> kStartupActionNames = <String>{'ocr', 'compress', 'topdf'};

/// Разобранные аргументы командной строки запуска OmniForge.
class StartupArgs {
  const StartupArgs({
    this.pipeline,
    this.action,
    this.outputDir,
    this.inputs = const <String>[],
  });

  /// Идентификатор или точное имя пайплайна (`--pipeline`).
  final String? pipeline;

  /// Действие контекстного меню Проводника (`--action ocr|compress|topdf`).
  final String? action;

  /// Каталог результатов (`--out-dir`).
  final String? outputDir;

  /// Позиционные входные файлы.
  final List<String> inputs;

  bool get hasPipeline => pipeline != null && pipeline!.isNotEmpty;

  bool get hasAction => action != null && action!.isNotEmpty;

  bool get isEmpty =>
      !hasPipeline && !hasAction && outputDir == null && inputs.isEmpty;

  @override
  String toString() =>
      'StartupArgs(pipeline: $pipeline, action: $action, '
      'outputDir: $outputDir, inputs: ${inputs.length})';
}

/// Разбирает аргументы запуска `--pipeline <id|name>`,
/// `--action <ocr|compress|topdf>`, `--out-dir <dir>` (также формы с `=`) и
/// позиционные пути входных файлов.
///
/// Бросает [FormatException], если флаг `--pipeline`/`--action`/`--out-dir`
/// указан без значения или действие `--action` неизвестно. Неизвестные флаги
/// игнорируются; после `--` все токены считаются позиционными путями.
StartupArgs parseStartupArgs(List<String> args) {
  String? pipeline;
  String? action;
  String? outputDir;
  final inputs = <String>[];
  var index = 0;
  var positionalOnly = false;
  while (index < args.length) {
    final token = args[index];
    if (!positionalOnly && token == '--') {
      positionalOnly = true;
      index++;
      continue;
    }
    if (!positionalOnly &&
        (token == '--pipeline' ||
            token == '--action' ||
            token == '--out-dir' ||
            token.startsWith('--pipeline=') ||
            token.startsWith('--action=') ||
            token.startsWith('--out-dir='))) {
      final eq = token.indexOf('=');
      final name = eq > 0 ? token.substring(0, eq) : token;
      String value;
      if (eq > 0) {
        value = token.substring(eq + 1);
        index++;
      } else {
        if (index + 1 >= args.length) {
          throw FormatException('Флаг $name требует значение.');
        }
        value = args[index + 1];
        index += 2;
      }
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        throw FormatException('Флаг $name требует значение.');
      }
      if (name == '--pipeline') {
        pipeline = trimmed;
      } else if (name == '--action') {
        final normalized = trimmed.toLowerCase();
        if (!kStartupActionNames.contains(normalized)) {
          throw FormatException(
            'Неизвестное действие «$trimmed» (допустимо: ocr, compress, topdf).',
          );
        }
        action = normalized;
      } else {
        outputDir = trimmed;
      }
      continue;
    }
    if (!positionalOnly && token.startsWith('--')) {
      index++;
      continue;
    }
    final trimmed = token.trim();
    if (trimmed.isNotEmpty) inputs.add(trimmed);
    index++;
  }
  return StartupArgs(
    pipeline: pipeline,
    action: action,
    outputDir: outputDir,
    inputs: List<String>.unmodifiable(inputs),
  );
}

/// Ставит задания по действию контекстного меню Проводника (`--action`):
/// `ocr` → `ocr.recognize`, `compress` → `pdf.compress` (только PDF),
/// `topdf` → `convert.file` с `targetFormat: pdf` (кроме PDF).
///
/// Все входы проверяются до постановки первого задания; при ошибке в списке
/// не ставится ни одного задания. Возвращает идентификаторы заданий очереди.
Future<List<String>> dispatchStartupAction({
  required StartupArgs args,
  required JobQueueService queue,
}) async {
  final action = args.action?.trim().toLowerCase() ?? '';
  if (action.isEmpty) {
    throw const FormatException('Не указано действие (--action).');
  }
  if (!kStartupActionNames.contains(action)) {
    throw FormatException('Неизвестное действие «$action».');
  }
  final inputs = _normalizePaths(args.inputs);
  if (inputs.isEmpty) {
    throw FormatException('Не переданы входные файлы для действия «$action».');
  }
  final outputDir = await _optionalDirectory(args.outputDir);
  final requests = <JobRequest>[];
  for (final path in inputs) {
    final extension = p.extension(path).toLowerCase();
    switch (action) {
      case 'ocr':
        final input = <String, Object?>{
          'source': path,
          'language': 'mixed',
          'extractRequisites': true,
          'index': true,
        };
        if (outputDir != null) input['outputDir'] = outputDir.path;
        requests.add(JobRequest(kind: 'ocr.recognize', input: input));
        break;
      case 'compress':
        if (extension != '.pdf') {
          throw FormatException(
            'Действие «Сжать PDF» поддерживается только для PDF-файлов: '
            '«${p.basename(path)}».',
          );
        }
        final input = <String, Object?>{'source': path};
        if (outputDir != null) input['outputDir'] = outputDir.path;
        requests.add(JobRequest(kind: 'pdf.compress', input: input));
        break;
      case 'topdf':
        if (extension == '.pdf') {
          throw FormatException(
            'Файл уже в формате PDF: «${p.basename(path)}».',
          );
        }
        final input = <String, Object?>{'source': path, 'targetFormat': 'pdf'};
        if (outputDir != null) input['outputDir'] = outputDir.path;
        requests.add(JobRequest(kind: 'convert.file', input: input));
        break;
      default:
        throw FormatException('Неизвестное действие «$action».');
    }
  }
  final ids = <String>[];
  for (final request in requests) {
    ids.add(await queue.enqueue(request));
  }
  return ids;
}

/// Запускает пайплайн из аргументов командной строки: разрешает пайплайн по
/// идентификатору или точному имени, создаёт каталог результатов и ставит
/// задание `pipeline.run` в очередь.
Future<String> dispatchStartupPipeline({
  required StartupArgs args,
  required AppDatabase database,
  required JobQueueService queue,
  required Directory defaultOutputDir,
}) async {
  final key = args.pipeline?.trim() ?? '';
  final pipeline = await _resolvePipeline(database, key);
  final inputs = _normalizePaths(args.inputs);
  if (inputs.isEmpty) {
    throw const FormatException(
      'Не переданы входные файлы для пайплайна (позиционные аргументы).',
    );
  }
  final Directory outputDir;
  final rawOut = args.outputDir?.trim();
  if (rawOut != null && rawOut.isNotEmpty) {
    outputDir = await _prepareDirectory(rawOut);
  } else {
    try {
      await defaultOutputDir.create(recursive: true);
    } on FileSystemException catch (error) {
      throw FormatException(
        'Не удалось создать каталог результатов '
        '«${defaultOutputDir.path}»: ${error.message}',
      );
    }
    outputDir = defaultOutputDir;
  }
  return queue.enqueue(
    JobRequest(
      kind: 'pipeline.run',
      pipelineId: pipeline.id,
      input: <String, Object?>{
        'pipelineId': pipeline.id,
        'inputs': inputs,
        'outputDir': outputDir.path,
      },
    ),
  );
}

/// Обрабатывает внешний Android Intent (`RUN_PIPELINE`/`CONVERT`/`OCR` или
/// Deep Link `omniforge://pipeline/...`): ставит соответствующие задания в
/// очередь и возвращает их идентификаторы.
///
/// Успех и ошибка фиксируются в аудите (`interfaceName: 'INTENT'`,
/// `operation: 'intent.<тип>'`, `paths` — только basenames без каталогов,
/// без токенов и содержимого файлов). Ошибка записи аудита не подменяет
/// исходное исключение.
///
/// Бросает [FormatException] при невалидном намерении (не найден пайплайн,
/// нет входных файлов, некорректный целевой формат, неизвестный тип).
Future<List<String>> dispatchExternalIntent({
  required ExternalIntent intent,
  required AppDatabase database,
  required JobQueueService queue,
  required Directory defaultOutputDir,
}) async {
  final operation = 'intent.${intent.type.wireName}';
  final auditPaths = _auditBasenames(intent.paths);
  try {
    final ids = await _dispatchExternalIntent(
      intent: intent,
      database: database,
      queue: queue,
      defaultOutputDir: defaultOutputDir,
    );
    await _writeAudit(
      database: database,
      interfaceName: 'INTENT',
      operation: operation,
      paths: auditPaths,
      status: 'accepted',
    );
    return ids;
  } on Object {
    await _writeAudit(
      database: database,
      interfaceName: 'INTENT',
      operation: operation,
      paths: auditPaths,
      status: 'error',
    );
    rethrow;
  }
}

Future<List<String>> _dispatchExternalIntent({
  required ExternalIntent intent,
  required AppDatabase database,
  required JobQueueService queue,
  required Directory defaultOutputDir,
}) async {
  switch (intent.type) {
    case ExternalIntentType.pipeline:
      final key = intent.pipelineId?.trim().isNotEmpty == true
          ? intent.pipelineId!.trim()
          : (intent.pipelineName?.trim() ?? '');
      final pipeline = await _resolvePipeline(database, key);
      final inputs = _normalizePaths(intent.paths);
      if (inputs.isEmpty) {
        throw const FormatException('Не переданы входные файлы для пайплайна.');
      }
      final Directory outputDir;
      final rawOut = intent.outputDir?.trim();
      if (rawOut != null && rawOut.isNotEmpty) {
        outputDir = await _prepareDirectory(rawOut);
      } else {
        try {
          await defaultOutputDir.create(recursive: true);
        } on FileSystemException catch (error) {
          throw FormatException(
            'Не удалось создать каталог результатов '
            '«${defaultOutputDir.path}»: ${error.message}',
          );
        }
        outputDir = await _prepareDirectory(
          p.join(defaultOutputDir.path, 'pipeline_${pipeline.id}'),
        );
      }
      final id = await queue.enqueue(
        JobRequest(
          kind: 'pipeline.run',
          pipelineId: pipeline.id,
          input: <String, Object?>{
            'pipelineId': pipeline.id,
            'inputs': inputs,
            'outputDir': outputDir.path,
          },
        ),
      );
      return <String>[id];
    case ExternalIntentType.convert:
      final paths = _normalizePaths(intent.paths);
      if (paths.isEmpty) {
        throw const FormatException('Не переданы файлы для конвертации.');
      }
      final target = _normalizeTargetFormat(intent.targetFormat);
      final pdfaMatch = RegExp(r'^pdfa(?:-([123][bu]))?$').firstMatch(target);
      final isPdfa = pdfaMatch != null;
      if (isPdfa) {
        for (final path in paths) {
          if (p.extension(path).toLowerCase() != '.pdf') {
            throw FormatException(
              'Конвертация в PDF/A поддерживается только для PDF-файлов: '
              '«${p.basename(path)}». Сначала конвертируйте файл в PDF.',
            );
          }
        }
      }
      final outputDir = await _optionalDirectory(intent.outputDir);
      final conformance = pdfaMatch?.group(1) ?? '2b';
      final requests = <JobRequest>[];
      for (final path in paths) {
        final input = <String, Object?>{'source': path};
        if (isPdfa) {
          input['conformance'] = conformance;
        } else {
          input['targetFormat'] = target;
        }
        if (outputDir != null) input['outputDir'] = outputDir.path;
        requests.add(
          JobRequest(
            kind: isPdfa ? 'pdf.toPdfA' : 'convert.file',
            input: input,
          ),
        );
      }
      final ids = <String>[];
      for (final request in requests) {
        ids.add(await queue.enqueue(request));
      }
      return ids;
    case ExternalIntentType.ocr:
      final paths = _normalizePaths(intent.paths);
      if (paths.isEmpty) {
        throw const FormatException('Не переданы файлы для OCR.');
      }
      final kind = _ocrKindFor(intent.outputFormat);
      final language = _ocrLanguageFor(intent.languages);
      final outputDir = await _optionalDirectory(intent.outputDir);
      final ids = <String>[];
      for (final path in paths) {
        final input = <String, Object?>{
          'source': path,
          'language': language,
          'extractRequisites': true,
          'index': true,
        };
        if (outputDir != null) input['outputDir'] = outputDir.path;
        final id = await queue.enqueue(JobRequest(kind: kind, input: input));
        ids.add(id);
      }
      return ids;
  }
}

/// Обрабатывает внешний Intent с учётом ActivityResult-контракта.
///
/// Без `request_id` только ставит задания в очередь (как раньше). Если
/// `request_id` передан трамплином `ExternalActionActivity` (запуск через
/// `startActivityForResult`), дожидается завершения всех заданий, читает
/// результат (полный текст из `.txt`/`.md`, sidecar `.omniforge.json`,
/// основной выходной файл) и вызывает
/// [AndroidExternalIntents.completeExternalAction]. Ошибка постановки или
/// выполнения задания возвращается с `ok: false` и текстом ошибки.
Future<void> handleExternalIntentRequest({
  required ExternalIntent intent,
  required AppDatabase database,
  required JobQueueService queue,
  required AndroidExternalIntents externalIntents,
  required Directory defaultOutputDir,
  Duration jobTimeout = const Duration(minutes: 30),
}) async {
  final requestId = intent.requestId?.trim();
  if (requestId == null || requestId.isEmpty) {
    await dispatchExternalIntent(
      intent: intent,
      database: database,
      queue: queue,
      defaultOutputDir: defaultOutputDir,
    );
    return;
  }
  try {
    final ids = await dispatchExternalIntent(
      intent: intent,
      database: database,
      queue: queue,
      defaultOutputDir: defaultOutputDir,
    );
    final jobs = await _waitForJobsTerminal(
      queue: queue,
      database: database,
      jobIds: ids,
      timeout: jobTimeout,
    );
    Job? failed;
    for (final job in jobs) {
      if (job.status != JobStatus.done) {
        failed = job;
        break;
      }
    }
    if (failed != null) {
      final message = failed.status == JobStatus.cancelled
          ? 'Задание отменено.'
          : (_nonEmptyText(failed.error) ?? 'Задание завершилось с ошибкой.');
      await _completeExternalRequest(
        externalIntents,
        requestId,
        ok: false,
        error: message,
      );
      return;
    }
    final outputs = <String>[];
    for (final job in jobs) {
      for (final path in _jobOutputPaths(job)) {
        if (!outputs.contains(path)) outputs.add(path);
      }
    }
    final text = await _readExternalResultText(outputs);
    final metaJson = await _readExternalResultMeta(outputs);
    final outputPath = _selectPrimaryOutput(intent, outputs);
    if (text == null && metaJson == null && outputPath == null) {
      await _completeExternalRequest(
        externalIntents,
        requestId,
        ok: false,
        error: 'Задание не создало файлов результата.',
      );
      return;
    }
    await _completeExternalRequest(
      externalIntents,
      requestId,
      ok: true,
      text: text,
      metaJson: metaJson,
      outputPath: outputPath,
    );
  } on Object catch (error) {
    final message = _externalErrorMessage(error);
    AppLogger.warn(
      'bootstrap',
      'Внешний Intent с request_id не выполнен: '
          '${error is FormatException ? 'некорректные аргументы' : error.runtimeType}',
    );
    await _completeExternalRequest(
      externalIntents,
      requestId,
      ok: false,
      error: message,
    );
  }
}

Future<List<Job>> _waitForJobsTerminal({
  required JobQueueService queue,
  required AppDatabase database,
  required List<String> jobIds,
  required Duration timeout,
}) async {
  final uniqueIds = jobIds.toSet().toList(growable: false);
  if (uniqueIds.isEmpty) return const <Job>[];
  final completed = <String, Job>{};
  final completer = Completer<void>();
  void record(Job job) {
    if (!uniqueIds.contains(job.id)) return;
    if (!JobStatus.finished.contains(job.status)) return;
    if (completed.containsKey(job.id)) return;
    completed[job.id] = job;
    if (completed.length == uniqueIds.length && !completer.isCompleted) {
      completer.complete();
    }
  }

  final subscription = queue.terminalJobs.listen(record);
  try {
    for (final id in uniqueIds) {
      final job = await database.jobById(id);
      if (job != null) record(job);
    }
    if (completed.length < uniqueIds.length) {
      await completer.future.timeout(timeout);
    }
  } finally {
    await subscription.cancel();
  }
  return <Job>[for (final id in jobIds) completed[id]!];
}

List<String> _jobOutputPaths(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const <String>[];
    final outputs = decoded['outputs'];
    if (outputs is! List) return const <String>[];
    return <String>[
      for (final item in outputs)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  } on FormatException {
    return const <String>[];
  }
}

Future<String?> _readExternalResultText(List<String> outputs) async {
  final textFiles = <String>[];
  final markdownFiles = <String>[];
  for (final path in outputs) {
    final extension = p.extension(path).toLowerCase();
    if (extension == '.txt') {
      textFiles.add(path);
    } else if (extension == '.md') {
      markdownFiles.add(path);
    }
  }
  final selected = textFiles.isNotEmpty ? textFiles : markdownFiles;
  if (selected.isEmpty) return null;
  final parts = <String>[];
  for (final path in selected) {
    final file = File(path);
    try {
      if (!await file.exists()) continue;
      var content = await file.readAsString(encoding: utf8);
      if (content.startsWith('\uFEFF')) content = content.substring(1);
      if (content.isEmpty) continue;
      parts.add(content);
    } on Object catch (error) {
      AppLogger.debug(
        'bootstrap',
        'Не удалось прочитать текст результата: ${error.runtimeType}',
      );
    }
  }
  if (parts.isEmpty) return null;
  return parts.join('\n\n');
}

Future<String?> _readExternalResultMeta(List<String> outputs) async {
  for (final path in outputs) {
    if (!path.toLowerCase().endsWith('.omniforge.json')) continue;
    final file = File(path);
    try {
      if (!await file.exists()) continue;
      if (await file.length() > 4 * 1024 * 1024) continue;
      var content = await file.readAsString(encoding: utf8);
      if (content.startsWith('\uFEFF')) content = content.substring(1);
      if (content.trim().isEmpty) continue;
      return content;
    } on Object catch (error) {
      AppLogger.debug(
        'bootstrap',
        'Не удалось прочитать метаданные результата: ${error.runtimeType}',
      );
    }
  }
  return null;
}

String? _selectPrimaryOutput(ExternalIntent intent, List<String> outputs) {
  final files = <String>[];
  for (final path in outputs) {
    if (path.toLowerCase().endsWith('.omniforge.json')) continue;
    if (File(path).existsSync()) files.add(path);
  }
  if (files.isEmpty) return null;
  String? pick(bool Function(String) test) {
    for (final path in files) {
      if (test(path)) return path;
    }
    return null;
  }

  String extensionOf(String path) => p.extension(path).toLowerCase();
  if (intent.type == ExternalIntentType.ocr) {
    final format = (intent.outputFormat ?? 'text')
        .trim()
        .toLowerCase()
        .replaceAll('-', '_');
    if (format == 'searchable_pdf' ||
        format == 'searchable' ||
        format == 'searchablepdf') {
      return pick((path) => extensionOf(path) == '.pdf') ??
          pick((path) => extensionOf(path) == '.txt') ??
          files.first;
    }
    if (format == 'tables' || format == 'table' || format == 'xlsx') {
      return pick((path) => extensionOf(path) == '.xlsx') ??
          pick((path) => extensionOf(path) == '.csv') ??
          files.first;
    }
    return pick((path) => extensionOf(path) == '.txt') ??
        pick((path) => extensionOf(path) == '.md') ??
        files.first;
  }
  return pick((path) => extensionOf(path) == '.pdf') ?? files.first;
}

Future<void> _completeExternalRequest(
  AndroidExternalIntents externalIntents,
  String requestId, {
  required bool ok,
  String? text,
  String? metaJson,
  String? outputPath,
  String? error,
}) async {
  try {
    await externalIntents.completeExternalAction(
      requestId: requestId,
      ok: ok,
      text: text,
      metaJson: metaJson,
      outputPath: outputPath,
      error: error,
    );
  } on Object catch (error) {
    AppLogger.warn(
      'bootstrap',
      'Не удалось вернуть результат внешнего действия: ${error.runtimeType}',
    );
  }
}

String? _nonEmptyText(String? raw) {
  final trimmed = raw?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

String _externalErrorMessage(Object error) {
  if (error is FormatException) return error.message;
  if (error is AppException) return error.message;
  if (error is TimeoutException) {
    return 'Превышено время ожидания выполнения задания.';
  }
  return 'Не удалось обработать внешний запрос.';
}

/// Строит JSON-конверт `{"rows":[...]}` для Android ContentProvider
/// (`ProviderCursorMapper.kt`): `health`, `jobs`, `job`, `presets`, `search`.
///
/// Запрос (успех/ошибка) фиксируется в аудите (`interfaceName: 'PROVIDER'`,
/// `operation: 'provider.<путь>'`) без параметров поиска и содержимого;
/// ошибка записи аудита не влияет на ответ. Для `presets` секретные параметры
/// графа (`userPassword`/`ownerPassword`/`password`/`secret`) маскируются
/// пустой строкой.
Future<Map<String, Object?>> buildProviderRows({
  required Map<String, Object?> args,
  required AppDatabase database,
  required String version,
}) async {
  final rawPath = args['path'];
  final path = rawPath is String ? rawPath.trim().toLowerCase() : '';
  final operation = 'provider.${_auditProviderPath(path)}';
  try {
    final envelope = await _buildProviderRows(
      args: args,
      database: database,
      version: version,
      path: path,
    );
    await _writeAudit(
      database: database,
      interfaceName: 'PROVIDER',
      operation: operation,
      status: 'accepted',
    );
    return envelope;
  } on Object catch (error) {
    AppLogger.warn(
      'bootstrap',
      'Запрос ContentProvider «$path»: ${error.runtimeType}',
    );
    await _writeAudit(
      database: database,
      interfaceName: 'PROVIDER',
      operation: operation,
      status: 'error',
    );
    return const <String, Object?>{'rows': <Object?>[]};
  }
}

Future<Map<String, Object?>> _buildProviderRows({
  required Map<String, Object?> args,
  required AppDatabase database,
  required String version,
  required String path,
}) async {
  switch (path) {
    case 'health':
      return <String, Object?>{
        'rows': <Map<String, Object?>>[
          <String, Object?>{'status': 'ok', 'version': version},
        ],
      };
    case 'jobs':
      final jobs = await database.recentJobs(limit: 500);
      return <String, Object?>{
        'rows': jobs.map(_jobProviderRow).toList(growable: false),
      };
    case 'job':
      final rawId = args['id'];
      final id = rawId is String ? rawId.trim() : '';
      if (id.isEmpty) {
        return const <String, Object?>{'rows': <Object?>[]};
      }
      final job = await database.jobById(id);
      return <String, Object?>{
        'rows': job == null
            ? const <Object?>[]
            : <Map<String, Object?>>[_jobProviderRow(job)],
      };
    case 'presets':
      final pipelines = await database.listPipelines();
      return <String, Object?>{
        'rows': <Map<String, Object?>>[
          for (final pipeline in pipelines)
            <String, Object?>{
              '_id': pipeline.id,
              'name': pipeline.name,
              'description': pipeline.description,
              'is_favorite': pipeline.isFavorite,
              'graph_json': _maskPipelineGraphJson(pipeline.graphJson),
            },
        ],
      };
    case 'search':
      final rawQuery = args['q'];
      final query = rawQuery is String ? rawQuery.trim() : '';
      if (query.isEmpty) {
        return const <String, Object?>{'rows': <Object?>[]};
      }
      final hits = await database.searchOcrDocuments(query, limit: 20);
      return <String, Object?>{
        'rows': <Map<String, Object?>>[
          for (final hit in hits)
            <String, Object?>{
              '_id': hit.id,
              'path': hit.path,
              'title': hit.title,
              'snippet': hit.snippet,
              'rank': hit.rank,
            },
        ],
      };
    default:
      return const <String, Object?>{'rows': <Object?>[]};
  }
}

/// Обработчик моста ContentProvider: возвращает JSON-строку-конверт
/// `{"rows":[...]}` (см. [buildProviderRows]).
Future<String> handleContentProviderQuery(
  Map<String, Object?> args, {
  required AppDatabase database,
  required String version,
}) async {
  final envelope = await buildProviderRows(
    args: args,
    database: database,
    version: version,
  );
  return jsonEncode(envelope);
}

Future<void> _writeAudit({
  required AppDatabase database,
  required String interfaceName,
  required String operation,
  required String status,
  String client = '',
  String paths = '',
}) async {
  try {
    await database.addAuditEntry(
      interfaceName: interfaceName,
      operation: operation,
      client: client,
      paths: paths,
      status: status,
    );
  } on Object catch (error) {
    AppLogger.warn(
      'bootstrap',
      'Не удалось записать аудит $interfaceName/$operation: '
          '${error.runtimeType}',
    );
  }
}

String _auditBasenames(List<String> paths) {
  final names = <String>[];
  for (final raw in paths) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final parts = trimmed.split(RegExp(r'[\\/]'));
    final name = parts.isEmpty ? trimmed : parts.last.trim();
    if (name.isEmpty || names.contains(name)) continue;
    names.add(name);
    if (names.length >= 5) break;
  }
  final joined = names.join(', ');
  return joined.length <= 200 ? joined : joined.substring(0, 200);
}

String _auditProviderPath(String path) {
  if (path.isEmpty) return 'unknown';
  final sanitized = path.replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
  if (sanitized.isEmpty) return 'unknown';
  return sanitized.length <= 32 ? sanitized : sanitized.substring(0, 32);
}

String _maskPipelineGraphJson(String raw) {
  if (raw.trim().isEmpty) return raw;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return '{}';
    if (_maskGraphSecrets(decoded)) {
      return jsonEncode(decoded);
    }
    return raw;
  } on FormatException catch (error) {
    AppLogger.warn(
      'bootstrap',
      'Некорректный graph_json пайплайна: ${error.message}',
    );
    return '{}';
  } on Object catch (error) {
    AppLogger.warn(
      'bootstrap',
      'Некорректный graph_json пайплайна: ${error.runtimeType}',
    );
    return '{}';
  }
}

bool _maskGraphSecrets(Object? value) {
  var changed = false;
  if (value is Map) {
    for (final entry in value.entries.toList(growable: false)) {
      final key = entry.key;
      final entryValue = entry.value;
      if (key == 'nodes' && entryValue is List) {
        for (final node in entryValue) {
          if (node is! Map) continue;
          final params = node['params'];
          if (params is! Map) continue;
          for (final paramKey in params.keys.toList(growable: false)) {
            if (paramKey is! String || !_isSecretParamKey(paramKey)) continue;
            if (params[paramKey] != '') {
              params[paramKey] = '';
              changed = true;
            }
          }
        }
      } else if (_maskGraphSecrets(entryValue)) {
        changed = true;
      }
    }
  } else if (value is List) {
    for (final item in value) {
      if (_maskGraphSecrets(item)) changed = true;
    }
  }
  return changed;
}

bool _isSecretParamKey(String key) {
  final normalized = key.toLowerCase().replaceAll(RegExp(r'[_\-\s]'), '');
  return normalized.contains('password') || normalized.contains('secret');
}

Map<String, Object?> _jobProviderRow(Job job) {
  return <String, Object?>{
    '_id': job.id,
    'kind': job.kind,
    'status': job.status,
    'progress': job.progress,
    'stage': job.stage,
    'error': job.error,
    'created_at': job.createdAt,
    'finished_at': job.finishedAt,
    'outputs_json': job.outputJson ?? '',
  };
}

Future<Pipeline> _resolvePipeline(AppDatabase database, String key) async {
  final trimmed = key.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Не указан идентификатор или имя пайплайна.');
  }
  final byId = await database.pipelineById(trimmed);
  if (byId != null) return byId;
  final all = await database.listPipelines();
  for (final pipeline in all) {
    if (pipeline.name.trim() == trimmed) return pipeline;
  }
  throw FormatException('Пайплайн «$trimmed» не найден.');
}

List<String> _normalizePaths(List<String> paths) {
  final result = <String>[];
  for (final raw in paths) {
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty) result.add(trimmed);
  }
  return List<String>.unmodifiable(result);
}

String _normalizeTargetFormat(String? raw) {
  var value = (raw ?? '').trim().toLowerCase();
  while (value.startsWith('.')) {
    value = value.substring(1);
  }
  if (value.isEmpty) {
    throw FormatException(
      raw == null || raw.trim().isEmpty
          ? 'Не указан целевой формат конвертации.'
          : 'Недопустимый целевой формат «$raw».',
    );
  }
  // PDF/A: pdfa, pdfa-2b, pdfa2b, pdf/a, pdf/a-2b → pdfa / pdfa-<уровень>.
  if (RegExp(r'^(?:pdf/?a|pdfa)(?:$|[-_/])').hasMatch(value)) {
    final pdfa = RegExp(r'^(?:pdf/?a|pdfa)(?:[-_/]?([123][bu]))?$')
        .firstMatch(value);
    if (pdfa == null) {
      throw FormatException(
        'Недопустимый уровень PDF/A «$raw» (допустимо: 1b, 2b, 2u, 3b).',
      );
    }
    final level = pdfa.group(1);
    return level == null ? 'pdfa' : 'pdfa-$level';
  }
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(value)) {
    throw FormatException('Недопустимый целевой формат «$raw».');
  }
  return value;
}

String _ocrKindFor(String? raw) {
  final format = (raw ?? '').trim().toLowerCase().replaceAll('-', '_');
  if (format == 'searchable_pdf' ||
      format == 'searchable' ||
      format == 'searchablepdf') {
    return 'ocr.searchablePdf';
  }
  if (format == 'tables' || format == 'table' || format == 'xlsx') {
    return 'ocr.tables';
  }
  // text/txt/md/markdown и неизвестные значения — базовое распознавание (TXT + Markdown).
  return 'ocr.recognize';
}

String _ocrLanguageFor(List<String> languages) {
  var hasRu = false;
  var hasEn = false;
  var hasMixed = false;
  for (final raw in languages) {
    for (final token
        in raw
            .toLowerCase()
            .split(RegExp(r'[\s,;+]+'))
            .where((part) => part.isNotEmpty)) {
      if (token == 'mixed' ||
          token == 'ru+en' ||
          token == 'ru-en' ||
          token == 'ruen' ||
          token == 'auto') {
        hasMixed = true;
      } else if (token == 'ru' ||
          token == 'rus' ||
          token == 'russian' ||
          token == 'cyrillic' ||
          token == 'русский' ||
          token == 'кириллица' ||
          token.startsWith('ru-') ||
          token.startsWith('ru_')) {
        hasRu = true;
      } else if (token == 'en' ||
          token == 'eng' ||
          token == 'english' ||
          token == 'lat' ||
          token == 'latin' ||
          token.startsWith('en-') ||
          token.startsWith('en_')) {
        hasEn = true;
      }
    }
  }
  if (hasMixed || (hasRu && hasEn)) return 'mixed';
  if (hasEn) return 'english';
  return 'cyrillic';
}

Future<Directory> _prepareDirectory(String path) async {
  final dir = Directory(p.normalize(p.absolute(path)));
  try {
    await dir.create(recursive: true);
  } on FileSystemException catch (error) {
    throw FormatException(
      'Не удалось создать каталог результатов «$path»: ${error.message}',
    );
  }
  return dir;
}

Future<Directory?> _optionalDirectory(String? raw) async {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return _prepareDirectory(trimmed);
}

/// Обёртка MethodChannel `com.thodstein.omniforge/quick_actions` (Android).
///
/// Статические ярлыки и плитка быстрых настроек передают `open_tool`
/// (`scanner`/`ocr`/`image`/`tools`). MainActivity доставляет событие
/// `onOpenTool` при тёплом запуске, а при холодном — возвращает сохранённое
/// действие методом `takePendingTool` при первой подписке на [events].
class AndroidQuickActions {
  AndroidQuickActions({MethodChannel? channel, bool? isAndroidOverride})
    : _channel = channel ?? const MethodChannel(channelName),
      _isAndroid = isAndroidOverride ?? Platform.isAndroid {
    if (_isAndroid) {
      _channel.setMethodCallHandler(_handlePlatformCall);
    }
  }

  static const String channelName = 'com.thodstein.omniforge/quick_actions';
  static const String toolScanner = 'scanner';
  static const String toolOcr = 'ocr';
  static const String toolImage = 'image';
  static const String toolTools = 'tools';
  static const Set<String> supportedTools = <String>{
    toolScanner,
    toolOcr,
    toolImage,
    toolTools,
  };

  final MethodChannel _channel;
  final bool _isAndroid;
  final List<String> _pendingTools = <String>[];
  late final StreamController<String> _toolController =
      StreamController<String>.broadcast(onListen: _handleFirstListen);
  bool _pendingFetched = false;
  bool _disposed = false;

  bool get isSupported => _isAndroid;

  /// Поток валидных действий `scanner`/`ocr`/`image`/`tools`.
  Stream<String> get events {
    if (!_isAndroid || _disposed) {
      return const Stream<String>.empty();
    }
    return _toolController.stream;
  }

  /// Освобождает обработчик канала и закрывает поток (идемпотентно).
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_isAndroid) {
      _channel.setMethodCallHandler(null);
    }
    if (!_toolController.isClosed) {
      await _toolController.close();
    }
  }

  static String? normalizeTool(String? raw) {
    final value = raw?.trim().toLowerCase();
    if (value == null || !supportedTools.contains(value)) return null;
    return value;
  }

  Future<Object?> _handlePlatformCall(MethodCall call) async {
    if (call.method != 'onOpenTool' || _disposed || _toolController.isClosed) {
      return null;
    }
    final arguments = call.arguments;
    final tool = normalizeTool(arguments is String ? arguments : null);
    if (tool != null) {
      _emitTool(tool);
    }
    return null;
  }

  void _handleFirstListen() {
    if (_disposed) return;
    scheduleMicrotask(_flushPendingTools);
    if (!_pendingFetched) {
      _pendingFetched = true;
      unawaited(_takePendingTool());
    }
  }

  void _emitTool(String tool) {
    if (_disposed || _toolController.isClosed) return;
    if (_toolController.hasListener) {
      _toolController.add(tool);
    } else {
      _pendingTools.add(tool);
    }
  }

  void _flushPendingTools() {
    if (_disposed || _toolController.isClosed) return;
    while (_pendingTools.isNotEmpty && _toolController.hasListener) {
      _toolController.add(_pendingTools.removeAt(0));
    }
  }

  Future<void> _takePendingTool() async {
    try {
      final raw = await _channel.invokeMethod<String>('takePendingTool');
      final tool = normalizeTool(raw);
      if (!_disposed && tool != null) {
        _emitTool(tool);
      }
    } on MissingPluginException {
      AppLogger.warn(
        'quick_actions',
        'Нативный канал быстрых действий Android недоступен.',
      );
    } on PlatformException catch (error) {
      AppLogger.warn(
        'quick_actions',
        'Не удалось получить быстрое действие Android: ${error.code}',
      );
    } on Object catch (error) {
      AppLogger.warn(
        'quick_actions',
        'Не удалось получить быстрое действие Android: '
            '${error.runtimeType}',
      );
    }
  }
}

/// Фоновая инициализация интеграций Этапа 7 после разблокировки приложения:
/// аргументы запуска, горячие папки, Windows-контекст/трей, автозапуск API,
/// Android Foreground Service/плитка, внешние Intent и мост ContentProvider.
///
/// Ни один шаг не блокирует UI и не роняет приложение: ошибки пишутся в
/// [AppLogger].
class IntegrationBootstrap extends ConsumerStatefulWidget {
  const IntegrationBootstrap({
    super.key,
    required this.child,
    required this.navigatorKey,
    this.startupArgs = const <String>[],
    this.quickActions,
  });

  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;
  final List<String> startupArgs;

  /// Инъекция для тестов; в production создаётся автоматически на Android.
  final AndroidQuickActions? quickActions;

  @override
  ConsumerState<IntegrationBootstrap> createState() =>
      _IntegrationBootstrapState();
}

class _IntegrationBootstrapState extends ConsumerState<IntegrationBootstrap> {
  static const String _logTag = 'bootstrap';

  JobQueueService? _queue;
  AndroidForegroundService? _foregroundService;
  AndroidContentProviderBridge? _contentProviderBridge;
  // Подписки отменяются в dispose; анализатор не отслеживает поля.
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _foregroundEvents;
  // ignore: cancel_subscriptions
  StreamSubscription<ExternalIntent>? _intentEvents;
  // ignore: cancel_subscriptions
  StreamSubscription<List<String>>? _startupArgsEvents;
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _quickActionEvents;
  AndroidQuickActions? _quickActions;
  bool _foregroundStarted = false;
  bool _foregroundBusy = false;
  int _foregroundRunning = 0;
  int _foregroundPending = 0;
  String? _foregroundSignature;
  String? _foregroundAppliedSignature;
  Future<void> _foregroundChain = Future<void>.value();
  bool _started = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed) return;
      unawaited(_bootstrap());
    });
  }

  @override
  void dispose() {
    _disposed = true;
    final queue = _queue;
    _queue = null;
    if (queue != null) {
      queue.removeListener(_syncForeground);
    }
    final foregroundService = _foregroundService;
    _foregroundService = null;
    if (foregroundService != null) {
      // Остановка ставится в очередь после текущего применения состояния:
      // если start/update уже выполняется, дождёмся его и затем корректно остановим.
      _foregroundChain = _foregroundChain.then<void>((_) async {
        if (!_foregroundStarted) return;
        _foregroundStarted = false;
        try {
          await foregroundService.stop();
        } on Object catch (error) {
          AppLogger.debug(_logTag, 'Остановка FGS: ${error.runtimeType}');
        }
      });
    }
    final bridge = _contentProviderBridge;
    _contentProviderBridge = null;
    if (bridge != null) {
      unawaited(_stopBridgeQuietly(bridge));
    }
    final foregroundSub = _foregroundEvents;
    _foregroundEvents = null;
    if (foregroundSub != null) {
      unawaited(foregroundSub.cancel());
    }
    final intentSub = _intentEvents;
    _intentEvents = null;
    if (intentSub != null) {
      unawaited(intentSub.cancel());
    }
    final startupSub = _startupArgsEvents;
    _startupArgsEvents = null;
    if (startupSub != null) {
      unawaited(startupSub.cancel());
    }
    final quickSub = _quickActionEvents;
    _quickActionEvents = null;
    if (quickSub != null) {
      unawaited(quickSub.cancel());
    }
    final quickActions = _quickActions;
    _quickActions = null;
    if (quickActions != null) {
      unawaited(quickActions.dispose());
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (_started) return;
    _started = true;
    final AppDatabase database;
    try {
      database = await ref.read(databaseProvider.future);
    } on Object catch (error) {
      AppLogger.error(
        _logTag,
        'База данных недоступна для фоновых интеграций',
        error: error,
      );
      return;
    }
    if (_disposed) return;
    await _runStep('аргументы запуска', () => _handleStartupArgs(database));
    if (_disposed) return;
    await _runStep('быстрые действия Android', _initQuickActions);
    if (_disposed) return;
    await _runStep('горячие папки', () => _startWatchFolders(database));
    if (_disposed) return;
    await _runStep(
      'Windows-интеграция',
      () => _restoreWindowsIntegration(database),
    );
    if (_disposed) return;
    await _runStep('локальный API', () => _autoStartApi(database));
    if (_disposed) return;
    await _runStep('локальные webhooks', () => _initWebhooks(database));
    if (_disposed) return;
    await _runStep('фоновый сервис Android', _initForegroundService);
    if (_disposed) return;
    await _runStep(
      'внешние Intent Android',
      () => _initExternalIntents(database),
    );
    if (_disposed) return;
    await _runStep(
      'мост ContentProvider',
      () => _initContentProviderBridge(database),
    );
  }

  Future<void> _runStep(String label, Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (error) {
      AppLogger.warn(_logTag, 'Шаг «$label» пропущен: ${_describe(error)}');
    }
  }

  Future<void> _handleStartupArgs(AppDatabase database) async {
    if (widget.startupArgs.isEmpty) return;
    await _dispatchStartupArguments(database, widget.startupArgs);
  }

  Future<void> _dispatchStartupArguments(
    AppDatabase database,
    List<String> args, {
    String source = 'аргументы запуска',
  }) async {
    if (args.isEmpty) return;
    final StartupArgs parsed;
    try {
      parsed = parseStartupArgs(args);
    } on FormatException catch (error) {
      AppLogger.warn(_logTag, 'Аргументы запуска ($source): ${error.message}');
      return;
    }
    if (parsed.hasAction) {
      try {
        final queue = await ref.read(jobQueueProvider.future);
        if (_disposed) return;
        final ids = await dispatchStartupAction(args: parsed, queue: queue);
        if (_disposed) return;
        AppLogger.info(
          _logTag,
          'Действие «${parsed.action}» из аргументов ($source) поставлено: '
          '${ids.length}',
        );
        if (ids.isNotEmpty) {
          // Показываем пользователю очередь с поставленными заданиями.
          ref.read(selectedTabProvider.notifier).select(2);
        }
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Не удалось выполнить действие из аргументов ($source): '
          '${_describe(error)}',
        );
      }
      return;
    }
    if (!parsed.hasPipeline) return;
    try {
      final queue = await ref.read(jobQueueProvider.future);
      if (_disposed) return;
      final appPaths = ref.read(appPathsProvider);
      final defaultOutput = Directory(
        p.join(appPaths.dataDir.path, 'pipeline_output'),
      );
      final jobId = await dispatchStartupPipeline(
        args: parsed,
        database: database,
        queue: queue,
        defaultOutputDir: defaultOutput,
      );
      AppLogger.info(
        _logTag,
        'Пайплайн из аргументов ($source) поставлен: $jobId',
      );
    } on Object catch (error) {
      AppLogger.warn(_logTag, 'Не удалось выполнить запуск ($source): $error');
    }
  }

  Future<void> _initQuickActions() async {
    final injected = widget.quickActions;
    if (injected == null && !Platform.isAndroid) return;
    final quickActions = injected ?? AndroidQuickActions();
    if (!quickActions.isSupported) {
      await quickActions.dispose();
      return;
    }
    _quickActions = quickActions;
    _quickActionEvents = quickActions.events.listen((tool) {
      if (_disposed) return;
      _handleOpenTool(tool);
    });
  }

  void _handleOpenTool(String tool) {
    switch (tool) {
      case AndroidQuickActions.toolTools:
        ref.read(selectedTabProvider.notifier).select(1);
        final navigator = widget.navigatorKey.currentState;
        if (navigator != null) {
          navigator.popUntil((route) => route.isFirst);
        }
      case AndroidQuickActions.toolScanner:
        _pushToolRoute(const ScannerScreen());
      case AndroidQuickActions.toolOcr:
        _pushToolRoute(const OcrToolsScreen());
      case AndroidQuickActions.toolImage:
        _pushToolRoute(const ImageToolsScreen());
      default:
        AppLogger.warn(_logTag, 'Неизвестное быстрое действие: $tool');
    }
  }

  void _pushToolRoute(Widget screen) {
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) {
      AppLogger.warn(_logTag, 'Навигатор недоступен для быстрого действия.');
      return;
    }
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => screen)));
  }

  Future<void> _startWatchFolders(AppDatabase database) async {
    final rules = await database.listWatchFolders();
    if (!rules.any((rule) => rule.enabled)) return;
    await ref.read(watchFolderServiceProvider.future);
  }

  Future<void> _restoreWindowsIntegration(AppDatabase database) async {
    final shell = ref.read(windowsShellProvider);
    if (!shell.isSupported) return;
    _startupArgsEvents ??= shell.startupArgsEvents.listen((args) {
      unawaited(
        _dispatchStartupArguments(database, args, source: 'повторный запуск'),
      );
    });
    final tray = await database.getSetting(IntegrationKeys.tray);
    if (_disposed) return;
    if (tray == 'true') {
      try {
        final result = await shell.setTrayEnabled(
          enabled: true,
          tooltip: 'OmniForge',
        );
        if (!result.ok) {
          AppLogger.warn(_logTag, 'Трей Windows недоступен при запуске');
        }
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Не удалось включить трей Windows: ${_describe(error)}',
        );
      }
    }
    final contextMenu = await database.getSetting(IntegrationKeys.contextMenu);
    if (_disposed) return;
    if (contextMenu == 'true') {
      try {
        final favorites = await database.favoritePipelines(limit: 5);
        if (favorites.isEmpty) return;
        await shell.registerContextMenu(<PipelineMenuItem>[
          for (final pipeline in favorites)
            PipelineMenuItem(id: pipeline.id, title: pipeline.name),
        ]);
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Не удалось восстановить контекстное меню: ${_describe(error)}',
        );
      }
    }
  }

  Future<void> _autoStartApi(AppDatabase database) async {
    final enabled =
        (await database.getSetting(ApiSettingKeys.enabled)) == 'true';
    if (!enabled) return;
    await ref.read(apiServerControllerProvider.future);
  }

  Future<void> _initWebhooks(AppDatabase database) async {
    final raw = await database.getSetting(WebhookSettingKeys.subscriptions);
    if (parseWebhookSubscriptions(raw).isEmpty) return;
    await ref.read(webhookDispatcherProvider.future);
  }

  Future<void> _initForegroundService() async {
    final foregroundService = ref.read(androidForegroundServiceProvider);
    if (!foregroundService.isSupported) return;
    final queue = await ref.read(jobQueueProvider.future);
    if (_disposed) return;
    _queue = queue;
    _foregroundService = foregroundService;
    _foregroundSignature = null;
    _foregroundAppliedSignature = null;
    _foregroundBusy = false;
    _foregroundRunning = 0;
    _foregroundPending = 0;
    queue.addListener(_syncForeground);
    _syncForeground();
    _foregroundEvents = foregroundService.events.listen(_handleForegroundEvent);
  }

  Future<void> _initExternalIntents(AppDatabase database) async {
    final intents = ref.read(androidExternalIntentsProvider);
    if (!intents.isSupported) return;
    _intentEvents = intents.events.listen((intent) {
      unawaited(_handleExternalIntent(intent, database));
    });
  }

  Future<void> _initContentProviderBridge(AppDatabase database) async {
    final bridge = ref.read(androidContentProviderBridgeProvider);
    if (!bridge.isSupported) return;
    final version = ref.read(currentVersionProvider).semver;
    _contentProviderBridge = bridge;
    await bridge.start((args) async {
      try {
        return await handleContentProviderQuery(
          args,
          database: database,
          version: version,
        );
      } on Object catch (error) {
        AppLogger.warn(
          _logTag,
          'Запрос ContentProvider не обработан: ${error.runtimeType}',
        );
        return jsonEncode(<String, Object?>{'rows': <Object?>[]});
      }
    });
  }

  void _syncForeground() {
    if (_disposed) return;
    final foregroundService = _foregroundService;
    final queue = _queue;
    if (foregroundService == null || queue == null) return;
    final busy = queue.isBusy;
    final running = queue.runningCount;
    final pending = queue.pendingCount;
    final signature = '$busy:$running:$pending';
    if (signature == _foregroundSignature) return;
    _foregroundSignature = signature;
    _foregroundBusy = busy;
    _foregroundRunning = running;
    _foregroundPending = pending;
    _foregroundChain = _foregroundChain.then<void>((_) async {
      try {
        await _applyForeground(foregroundService);
      } on Object catch (error) {
        AppLogger.warn(_logTag, 'Фоновый сервис Android: ${error.runtimeType}');
      }
    });
  }

  /// Последовательно применяет желаемое состояние очереди к FGS.
  ///
  /// Вызовы start/update/stop идут строго по одному (через [_foregroundChain]);
  /// изменения очереди во время `await` обновляют желаемые поля, и цикл
  /// применяет последнее состояние. После `dispose` новые start не выполняются,
  /// а остановка ставится в цепочку отдельной задачей в [dispose].
  Future<void> _applyForeground(AndroidForegroundService service) async {
    while (!_disposed) {
      final busy = _foregroundBusy;
      final running = _foregroundRunning;
      final pending = _foregroundPending;
      final signature = '$busy:$running:$pending';
      final text = 'Выполняется задач: $running, в очереди: $pending';
      if (busy) {
        if (_foregroundStarted) {
          if (_foregroundAppliedSignature == signature) return;
          await service.update(title: 'OmniForge', text: text);
          _foregroundStarted = true;
          _foregroundAppliedSignature = signature;
        } else {
          await service.start(title: 'OmniForge', text: text);
          _foregroundStarted = true;
          _foregroundAppliedSignature = signature;
        }
      } else {
        _foregroundAppliedSignature = signature;
        if (_foregroundStarted) {
          await service.stop();
          _foregroundStarted = false;
        }
      }
      if (_disposed) return;
      if (_foregroundSignature == signature) return;
    }
  }

  void _handleForegroundEvent(String event) {
    if (_disposed || event != 'openScanner') return;
    _pushToolRoute(const ScannerScreen());
  }

  Future<void> _handleExternalIntent(
    ExternalIntent intent,
    AppDatabase database,
  ) async {
    try {
      final queue = await ref.read(jobQueueProvider.future);
      if (_disposed) return;
      final appPaths = ref.read(appPathsProvider);
      final externalIntents = ref.read(androidExternalIntentsProvider);
      await handleExternalIntentRequest(
        intent: intent,
        database: database,
        queue: queue,
        externalIntents: externalIntents,
        defaultOutputDir: Directory(
          p.join(appPaths.dataDir.path, 'intent_output'),
        ),
      );
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Внешний Intent не обработан: ${_describe(error)}',
      );
    }
  }

  Future<void> _stopBridgeQuietly(AndroidContentProviderBridge bridge) async {
    try {
      await bridge.stop();
    } on Object catch (error) {
      AppLogger.debug(_logTag, 'Остановка моста: ${error.runtimeType}');
    }
  }

  static String _describe(Object error) {
    if (error is FormatException) return error.message;
    return error.runtimeType.toString();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
