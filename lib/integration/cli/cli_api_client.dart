import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Ошибка транспорта при обращении к локальному API OmniForge
/// (недоступен сервер, таймаут HTTP, обрыв соединения, некорректный ответ).
class CliApiTransportException implements Exception {
  const CliApiTransportException(this.message);

  final String message;

  @override
  String toString() => 'CliApiTransportException: $message';
}

/// Фабрика [HttpClient] для инъекции в тестах.
typedef CliHttpClientFactory = HttpClient Function();

/// Ответ локального API без интерпретации статуса.
class CliApiResponse {
  const CliApiResponse({
    required this.statusCode,
    required this.body,
    required this.rawBody,
  });

  final int statusCode;

  /// Разобранный JSON (или `null`, если тело пустое/не JSON).
  final Object? body;

  /// Сырое тело ответа в UTF-8.
  final String rawBody;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  /// Ответ как JSON-объект с строковыми ключами (`null`, если это не объект).
  Map<String, Object?>? get jsonMap {
    final value = body;
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries) '${entry.key}': entry.value,
      };
    }
    return null;
  }
}

/// Минимальный HTTP-клиент локального API OmniForge на `dart:io`.
///
/// * Передаёт `Authorization: Bearer <token>` (если токен задан).
/// * Ограничивает ожидание запроса таймаутом [requestTimeout].
/// * Преобразует сетевые ошибки в [CliApiTransportException] и не логирует
///   токен.
/// * Закрывает соединения методом [close] (`force: true`).
class CliApiClient {
  CliApiClient({
    required String baseUrl,
    this.token,
    required CliHttpClientFactory clientFactory,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _baseUrl = baseUrl.replaceFirst(RegExp(r'/+$'), ''),
       _client = clientFactory();

  final String _baseUrl;

  /// Токен Bearer (не логируется и не включается в сообщения об ошибках).
  final String? token;

  /// Таймаут одного HTTP-запроса.
  final Duration requestTimeout;

  final HttpClient _client;

  bool _closed = false;

  /// `GET <path>` с необязательными query-параметрами.
  Future<CliApiResponse> get(String path, {Map<String, String>? query}) {
    var uriText = '$_baseUrl$path';
    if (query != null && query.isNotEmpty) {
      uriText = '$uriText?${Uri(queryParameters: query).query}';
    }
    return _send('GET', Uri.parse(uriText), null);
  }

  /// `POST <path>` с JSON-телом.
  Future<CliApiResponse> postJson(String path, Map<String, Object?> body) {
    return _send('POST', Uri.parse('$_baseUrl$path'), jsonEncode(body));
  }

  Future<CliApiResponse> _send(String method, Uri uri, String? jsonBody) async {
    if (_closed) {
      throw const CliApiTransportException('HTTP-клиент уже закрыт.');
    }
    try {
      final request = await _client
          .openUrl(method, uri)
          .timeout(requestTimeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set('X-OmniForge-Client', 'cli');
      final bearer = token;
      if (bearer != null && bearer.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (jsonBody != null) {
        final bytes = utf8.encode(jsonBody);
        request.headers.contentType = ContentType(
          'application',
          'json',
          charset: 'utf-8',
        );
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(requestTimeout);
      final rawBody = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(requestTimeout);
      Object? decoded;
      final trimmed = rawBody.trim();
      if (trimmed.isNotEmpty) {
        try {
          decoded = jsonDecode(trimmed);
        } on FormatException {
          decoded = null;
        }
      }
      return CliApiResponse(
        statusCode: response.statusCode,
        body: decoded,
        rawBody: rawBody,
      );
    } on CliApiTransportException {
      rethrow;
    } on TimeoutException {
      throw CliApiTransportException(
        'Превышен таймаут HTTP-запроса к локальному API ($_baseUrl).',
      );
    } on SocketException catch (error) {
      final detail = error.osError?.message ?? error.message;
      throw CliApiTransportException(
        'Не удалось подключиться к локальному API ($_baseUrl): $detail. '
        'Убедитесь, что приложение OmniForge запущено и локальный API включён.',
      );
    } on HandshakeException catch (error) {
      throw CliApiTransportException(
        'Ошибка TLS-соединения с локальным API ($_baseUrl): ${error.message}.',
      );
    } on HttpException catch (error) {
      throw CliApiTransportException(
        'Ошибка HTTP-протокола при обращении к локальному API '
        '($_baseUrl): ${error.message}.',
      );
    } on OSError catch (error) {
      throw CliApiTransportException(
        'Сетевая ошибка при обращении к локальному API '
        '($_baseUrl): ${error.message}.',
      );
    }
  }

  /// Закрывает HTTP-клиент и принудительно разрывает все соединения.
  void close() {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
  }
}
