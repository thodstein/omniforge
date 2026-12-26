import 'dart:convert';

import '../../core/storage/app_database.dart';

/// Ошибка запуска или остановки локального API-сервера.
class ApiServerException implements Exception {
  const ApiServerException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'ApiServerException: $message';
}

/// HTTP-ошибка обработки запроса локального API.
///
/// Преобразуется сервером в JSON-ответ `{error, message}` с кодом [statusCode].
class ApiHttpException implements Exception {
  const ApiHttpException(
    this.statusCode,
    this.code,
    this.message, {
    this.headers = const <String, String>{},
    this.extra = const <String, Object?>{},
  });

  final int statusCode;
  final String code;
  final String message;
  final Map<String, String> headers;
  final Map<String, Object?> extra;

  @override
  String toString() => 'ApiHttpException($statusCode, $code): $message';
}

/// Снимок состояния задания для отслеживания изменений WebSocket-событий.
class ApiJobSnapshot {
  const ApiJobSnapshot({
    required this.id,
    required this.kind,
    required this.status,
    required this.progress,
    this.stage,
    this.error,
    this.finishedAt,
    this.outputJson,
  });

  factory ApiJobSnapshot.fromJob(Job job) {
    return ApiJobSnapshot(
      id: job.id,
      kind: job.kind,
      status: job.status,
      progress: job.progress,
      stage: job.stage,
      error: job.error,
      finishedAt: job.finishedAt,
      outputJson: job.outputJson,
    );
  }

  final String id;
  final String kind;
  final String status;
  final double progress;
  final String? stage;
  final String? error;
  final int? finishedAt;
  final String? outputJson;

  /// Совпадает ли снимок с [other] по наблюдаемым для событий полям.
  bool sameAs(ApiJobSnapshot other) {
    return status == other.status &&
        progress == other.progress &&
        stage == other.stage &&
        error == other.error &&
        finishedAt == other.finishedAt &&
        outputJson == other.outputJson;
  }
}

/// Разобранные результаты задания из `jobs.output_json`.
class ApiJobOutput {
  const ApiJobOutput({
    this.outputs = const <String>[],
    this.metrics = const <String, Object?>{},
  });

  final List<String> outputs;
  final Map<String, Object?> metrics;
}

/// Разбирает `output_json` задания: `{outputs: [...], metrics: {...}}`.
///
/// При отсутствии или повреждении JSON возвращает пустые списки (без исключений).
ApiJobOutput parseJobOutputJson(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const ApiJobOutput();
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      final outputs = <String>[];
      final rawOutputs = decoded['outputs'];
      if (rawOutputs is List) {
        for (final item in rawOutputs) {
          if (item == null) continue;
          final text = '$item'.trim();
          if (text.isNotEmpty) outputs.add(text);
        }
      }
      final rawMetrics = decoded['metrics'];
      final metrics = rawMetrics is Map
          ? <String, Object?>{
              for (final entry in rawMetrics.entries)
                '${entry.key}': entry.value,
            }
          : const <String, Object?>{};
      return ApiJobOutput(outputs: outputs, metrics: metrics);
    }
  } on FormatException {
    // Повреждённый output_json не должен ломать ответ API.
  }
  return const ApiJobOutput();
}

/// Преобразует миллисекунды эпохи в ISO-8601 UTC (`...Z`).
String isoUtcFromMillis(int millis) =>
    DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true).toIso8601String();

/// Представление задания в ответе `GET /api/v1/jobs/{job_id}`.
///
/// Входные данные (`input_json`) намеренно не раскрываются: они могут содержать
/// чувствительные параметры и пути.
Map<String, Object?> jobToApiJson(Job job) {
  final output = parseJobOutputJson(job.outputJson);
  return <String, Object?>{
    'job_id': job.id,
    'kind': job.kind,
    'status': job.status,
    'progress': job.progress,
    'stage': job.stage,
    'pipeline_id': job.pipelineId,
    'created_at': isoUtcFromMillis(job.createdAt),
    'started_at': job.startedAt == null
        ? null
        : isoUtcFromMillis(job.startedAt!),
    'finished_at': job.finishedAt == null
        ? null
        : isoUtcFromMillis(job.finishedAt!),
    'duration_ms': job.durationMs,
    'bytes_in': job.bytesIn,
    'bytes_out': job.bytesOut,
    'error': job.error,
    'outputs': output.outputs,
    'metrics': output.metrics,
  };
}
