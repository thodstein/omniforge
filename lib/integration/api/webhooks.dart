import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/jobs/job_queue.dart';
import '../../core/logging/app_logger.dart';
import '../../core/storage/app_database.dart';
import 'api_models.dart';

/// Ключ настройки локальных webhooks в таблице `app_settings`.
abstract final class WebhookSettingKeys {
  static const String subscriptions = 'api.webhooks';
}

/// Максимальное количество зарегистрированных webhooks.
const int kMaxWebhooks = 16;

/// Ошибка конфигурации webhook (сообщение на русском).
class WebhookConfigException implements Exception {
  const WebhookConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Подписка на локальные webhooks завершения заданий (`INTEGRATION_API.md`
/// §2.5). URL допускается только loopback (`127.0.0.1`, `::1`, `localhost`) —
/// это исключает отправку метаданных за пределы устройства.
class WebhookSubscription {
  const WebhookSubscription({
    required this.id,
    required this.url,
    this.secret = '',
    this.enabled = true,
  });

  factory WebhookSubscription.create({
    required String url,
    String secret = '',
    String? id,
    bool enabled = true,
  }) {
    final normalizedUrl = validateWebhookUrl(url).toString();
    final normalizedSecret = secret.trim();
    if (normalizedSecret.isNotEmpty && normalizedSecret.length < 8) {
      throw const WebhookConfigException(
        'Секрет webhook должен содержать не менее 8 символов (или быть пустым).',
      );
    }
    if (normalizedSecret.length > 256) {
      throw const WebhookConfigException(
        'Секрет webhook слишком длинный (максимум 256 символов).',
      );
    }
    return WebhookSubscription(
      id: (id ?? '').trim().isNotEmpty ? id!.trim() : 'wh_${const Uuid().v4()}',
      url: normalizedUrl,
      secret: normalizedSecret,
      enabled: enabled,
    );
  }

  final String id;
  final String url;
  final String secret;
  final bool enabled;

  bool get hasSecret => secret.isNotEmpty;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'url': url,
      'secret': secret,
      'enabled': enabled,
    };
  }

  static WebhookSubscription? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty || id.length > 128) return null;
    final urlRaw = '${raw['url'] ?? ''}'.trim();
    final String url;
    try {
      url = validateWebhookUrl(urlRaw).toString();
    } on FormatException {
      return null;
    } on WebhookConfigException {
      return null;
    }
    final secret = '${raw['secret'] ?? ''}'.trim();
    if (secret.length > 256) return null;
    if (secret.isNotEmpty && secret.length < 8) return null;
    final enabled = raw['enabled'];
    return WebhookSubscription(
      id: id,
      url: url,
      secret: secret,
      enabled: enabled is bool ? enabled : true,
    );
  }

  WebhookSubscription copyWith({bool? enabled}) {
    return WebhookSubscription(
      id: id,
      url: url,
      secret: secret,
      enabled: enabled ?? this.enabled,
    );
  }
}

/// Проверяет и нормализует URL локального webhook.
Uri validateWebhookUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const WebhookConfigException('URL webhook не может быть пустым.');
  }
  if (trimmed.length > 2048) {
    throw const WebhookConfigException('URL webhook слишком длинный.');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw const WebhookConfigException(
      'Некорректный URL webhook: укажите http://127.0.0.1:порт/путь.',
    );
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw const WebhookConfigException(
      'Webhook поддерживает только схемы http и https.',
    );
  }
  if (uri.userInfo.isNotEmpty) {
    throw const WebhookConfigException(
      'URL webhook не должен содержать логин или пароль.',
    );
  }
  if (uri.hasFragment) {
    throw const WebhookConfigException(
      'URL webhook не должен содержать фрагмент (#…).',
    );
  }
  final host = uri.host.toLowerCase();
  final isLoopback =
      host == '127.0.0.1' ||
      host == 'localhost' ||
      host == '::1' ||
      host == '[::1]';
  if (!isLoopback) {
    throw const WebhookConfigException(
      'Webhook разрешён только на локальный loopback-адрес '
      '(127.0.0.1, ::1 или localhost).',
    );
  }
  if (!uri.hasPort || uri.port < 1 || uri.port > 65535) {
    throw const WebhookConfigException(
      'Укажите порт локального сервиса в URL webhook '
      '(например, http://127.0.0.1:8080/hook).',
    );
  }
  return uri;
}

/// Разбирает JSON-список webhooks из настройки `api.webhooks`.
List<WebhookSubscription> parseWebhookSubscriptions(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <WebhookSubscription>[];
  }
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const <WebhookSubscription>[];
  }
  if (decoded is! List) return const <WebhookSubscription>[];
  final result = <WebhookSubscription>[];
  final ids = <String>{};
  for (final item in decoded) {
    final parsed = WebhookSubscription.fromJson(item);
    if (parsed == null) continue;
    if (!ids.add(parsed.id)) continue;
    result.add(parsed);
    if (result.length >= kMaxWebhooks) break;
  }
  return List<WebhookSubscription>.unmodifiable(result);
}

/// Сериализует список webhooks для сохранения в БД (SQLCipher).
String encodeWebhookSubscriptions(Iterable<WebhookSubscription> value) {
  return jsonEncode(<Object?>[for (final item in value) item.toJson()]);
}

/// Подпись тела webhook: `sha256=<hex(HMAC-SHA256(secret, body))>`.
String webhookSignature(String secret, List<int> bodyBytes) {
  final digest = Hmac(sha256, utf8.encode(secret)).convert(bodyBytes);
  return 'sha256=$digest';
}

/// Отправляет локальные webhooks при завершении заданий очереди.
///
/// Слушает [JobQueueService.terminalJobs], читает подписки из настройки
/// `api.webhooks` и отправляет JSON-метаданные задания методом `POST`.
/// Доставка последовательная (сохраняет порядок событий), с таймаутом;
/// ошибки доставки не влияют на очередь и только логируются.
class WebhookDispatcher {
  WebhookDispatcher({
    required this.database,
    required this.queue,
    this.timeout = const Duration(seconds: 5),
    this.clientFactory,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String _logTag = 'webhooks';

  final AppDatabase database;
  final JobQueueService queue;
  final Duration timeout;

  /// Фабрика HTTP-клиента (подмена в тестах); по умолчанию `HttpClient()`.
  final HttpClient Function()? clientFactory;
  final DateTime Function() _clock;

  // Подписка отменяется в dispose().
  // ignore: cancel_subscriptions
  StreamSubscription<Job>? _subscription;
  Future<void> _tail = Future<void>.value();
  bool _disposed = false;

  bool get isStarted => _subscription != null;

  void start() {
    if (_disposed || _subscription != null) return;
    _subscription = queue.terminalJobs.listen(_onJob);
  }

  /// Останавливает прослушивание и дожидается текущих доставок.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    try {
      await _tail.timeout(
        timeout + const Duration(seconds: 1),
        onTimeout: () {},
      );
    } on Object catch (_) {
      // Ошибки доставки уже логируются в _dispatch.
    }
  }

  void _onJob(Job job) {
    if (_disposed) return;
    _tail = _tail.then((_) => _dispatch(job)).catchError((Object error) {
      AppLogger.debug(
        _logTag,
        'Ошибка обработки события задания ${job.id}: ${error.runtimeType}',
      );
    });
  }

  Future<void> _dispatch(Job job) async {
    if (_disposed) return;
    final String? raw;
    try {
      raw = await database.getSetting(WebhookSettingKeys.subscriptions);
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось прочитать настройки webhooks: ${error.runtimeType}',
      );
      return;
    }
    final subscriptions = parseWebhookSubscriptions(raw);
    if (subscriptions.isEmpty) return;
    final payload = buildWebhookPayload(job, clock: _clock);
    for (final subscription in subscriptions) {
      if (!subscription.enabled) continue;
      await deliverWebhook(subscription, payload);
    }
  }

  /// Отправляет одно событие на указанный webhook. Возвращает `true` при 2xx.
  Future<bool> deliverWebhook(
    WebhookSubscription subscription,
    Map<String, Object?> payload,
  ) async {
    final Uri uri;
    try {
      uri = validateWebhookUrl(subscription.url);
    } on WebhookConfigException catch (error) {
      AppLogger.warn(_logTag, 'Пропуск webhook: ${error.message}');
      return false;
    }
    final body = utf8.encode(jsonEncode(payload));
    final client = clientFactory?.call() ?? HttpClient();
    client.connectionTimeout = timeout;
    try {
      final request = await client.postUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.headers.set('X-OmniForge-Event', 'job.${payload['status']}');
      request.headers.set('X-OmniForge-Client', 'webhook');
      if (subscription.hasSecret) {
        request.headers.set(
          'X-OmniForge-Signature',
          webhookSignature(subscription.secret, body),
        );
      }
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(timeout);
      final status = response.statusCode;
      await response.drain<void>().timeout(timeout);
      if (status < 200 || status >= 300) {
        AppLogger.warn(
          _logTag,
          'Webhook ${subscription.id} вернул HTTP $status',
        );
        return false;
      }
      return true;
    } on Object catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось доставить webhook ${subscription.id}: '
        '${error.runtimeType}',
      );
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

/// Собирает JSON-пакет метаданных для webhook (совместим с контрактом
/// sidecar `.omniforge.json` по ключевым полям).
Map<String, Object?> buildWebhookPayload(
  Job job, {
  DateTime Function()? clock,
}) {
  final output = parseJobOutputJson(job.outputJson);
  final sourcePath = _firstInputPath(job.inputJson);
  final firstOutputPath = output.outputs.isEmpty ? null : output.outputs.first;
  final processedAt =
      (job.finishedAt != null
              ? DateTime.fromMillisecondsSinceEpoch(
                  job.finishedAt!,
                  isUtc: true,
                )
              : (clock?.call() ?? DateTime.now()).toUtc())
          .toIso8601String();
  final outputSection = firstOutputPath == null
      ? null
      : <String, Object?>{
          'filename': p.basename(firstOutputPath),
          'path': p.normalize(File(firstOutputPath).absolute.path),
          'size_bytes': _fileSize(firstOutputPath),
        };
  return <String, Object?>{
    r'$schema': 'https://omniforge.local/schemas/metadata-v1.json',
    'schema_version': '1.0',
    'job_id': job.id,
    'processed_at': processedAt,
    'pipeline_used': (job.pipelineId ?? '').trim().isEmpty
        ? 'standard'
        : job.pipelineId,
    'status': job.status,
    'kind': job.kind,
    'source': <String, Object?>{
      'original_filename': sourcePath == null ? null : p.basename(sourcePath),
      'original_size_bytes': sourcePath == null ? null : _fileSize(sourcePath),
    },
    'output': outputSection,
    'outputs': output.outputs,
    'metrics': output.metrics,
    'error': job.error,
    'duration_ms': job.durationMs,
    'bytes_in': job.bytesIn,
    'bytes_out': job.bytesOut,
  };
}

String? _firstInputPath(String? inputJson) {
  if (inputJson == null || inputJson.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(inputJson);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  for (final key in const <String>[
    'source',
    'path',
    'template',
    'base',
    'original',
    'modified',
  ]) {
    final value = decoded[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  for (final key in const <String>[
    'sources',
    'inputPaths',
    'inputs',
    'paths',
  ]) {
    final value = decoded[key];
    if (value is List) {
      for (final item in value) {
        if (item is String && item.trim().isNotEmpty) return item.trim();
      }
    }
  }
  return null;
}

int? _fileSize(String path) {
  try {
    final file = File(path);
    if (!file.existsSync()) return null;
    return file.lengthSync();
  } on FileSystemException {
    return null;
  }
}
