import 'dart:convert';
import 'dart:math';

import 'api_config.dart' show generateApiToken;

/// Области доступа (scope) токенов локального API (`INTEGRATION_API.md` §
/// «Изоляция токенов доступа»).
abstract final class ApiScopes {
  /// Просмотр списка доступных пайплайнов (`GET /api/v1/presets`).
  static const String readPresets = 'read:presets';

  /// Запуск OCR-задач (`POST /api/v1/jobs/ocr`).
  static const String jobsOcr = 'jobs:ocr';

  /// Задачи маскирования/удаления данных (`POST /api/v1/jobs/redact`).
  static const String jobsRedact = 'jobs:redact';

  /// Полный административный доступ ко всем эндпоинтам.
  static const String jobsAll = 'jobs:all';

  static const List<String> all = <String>[
    readPresets,
    jobsOcr,
    jobsRedact,
    jobsAll,
  ];

  static bool isValid(String scope) => all.contains(scope);

  /// Человекочитаемое описание области (русский).
  static String describe(String scope) {
    switch (scope) {
      case readPresets:
        return 'Просмотр пайплайнов';
      case jobsOcr:
        return 'Запуск OCR';
      case jobsRedact:
        return 'Маскирование и удаление данных';
      case jobsAll:
        return 'Полный доступ (администратор)';
      default:
        return scope;
    }
  }
}

/// Максимальное число дополнительных токенов с ограниченными правами.
const int kMaxApiScopedTokens = 32;

/// Именованный токен API с ограниченным набором прав (scope).
class ApiScopedToken {
  const ApiScopedToken({
    required this.id,
    required this.label,
    required this.token,
    required this.scopes,
    required this.createdAt,
  });

  /// Генерирует новый токен со случайным секретом (≥ 256 бит).
  factory ApiScopedToken.generate({
    required String label,
    required Iterable<String> scopes,
    String? id,
    DateTime? createdAt,
    String Function()? tokenGenerator,
  }) {
    final normalizedLabel = label.trim();
    if (normalizedLabel.isEmpty || normalizedLabel.length > 64) {
      throw ArgumentError.value(
        label,
        'label',
        'Имя токена должно содержать от 1 до 64 символов.',
      );
    }
    final normalizedScopes = normalizeScopes(scopes);
    if (normalizedScopes.isEmpty) {
      throw ArgumentError.value(
        scopes,
        'scopes',
        'Токен должен иметь хотя бы одну область доступа.',
      );
    }
    final generator = tokenGenerator ?? generateApiToken;
    final generatedId = (id ?? '').trim().isNotEmpty
        ? id!.trim()
        : 'tok_${_randomHex(8)}';
    return ApiScopedToken(
      id: generatedId,
      label: normalizedLabel,
      token: generator(),
      scopes: normalizedScopes,
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
    );
  }

  /// Стабильный идентификатор токена (для отзыва/редактирования).
  final String id;

  /// Отображаемое имя (например, «Телефон»).
  final String label;

  /// Секретный токен (хранится в защищённом хранилище ОС).
  final String token;

  /// Набор областей доступа; нормализован и непуст.
  final List<String> scopes;

  /// Время создания (UTC).
  final DateTime createdAt;

  /// Есть ли полный административный доступ.
  bool get isAdmin => scopes.contains(ApiScopes.jobsAll);

  /// Разрешено ли действие с требуемой областью [requiredScope].
  ///
  /// `jobs:all` покрывает все области. `null` означает «любой валидный токен».
  bool allows(String? requiredScope) {
    if (requiredScope == null) return true;
    return isAdmin || scopes.contains(requiredScope);
  }

  ApiScopedToken copyWith({String? label, Iterable<String>? scopes}) {
    return ApiScopedToken(
      id: id,
      label: label ?? this.label,
      token: token,
      scopes: scopes == null ? this.scopes : normalizeScopes(scopes),
      createdAt: createdAt,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'label': label,
      'token': token,
      'scopes': scopes,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }

  /// Разбирает запись токена; возвращает `null` для повреждённых данных.
  static ApiScopedToken? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    final label = '${raw['label'] ?? ''}'.trim();
    final token = '${raw['token'] ?? ''}'.trim();
    if (id.isEmpty || label.isEmpty || token.isEmpty) return null;
    if (label.length > 64 || token.length < 16) return null;
    final rawScopes = raw['scopes'];
    if (rawScopes is! List) return null;
    final scopes = normalizeScopes(rawScopes.map((item) => '$item'));
    if (scopes.isEmpty) return null;
    final createdAtRaw = '${raw['created_at'] ?? ''}'.trim();
    final createdAt =
        DateTime.tryParse(createdAtRaw)?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return ApiScopedToken(
      id: id,
      label: label,
      token: token,
      scopes: scopes,
      createdAt: createdAt,
    );
  }

  @override
  String toString() {
    return 'ApiScopedToken(id=$id, label=$label, scopes=$scopes)';
  }
}

/// Нормализует список областей: только известные, без дублей, стабильный
/// порядок. Если указан `jobs:all`, остальные области не требуются.
List<String> normalizeScopes(Iterable<String> scopes) {
  final seen = <String>{};
  for (final raw in scopes) {
    final scope = raw.trim();
    if (ApiScopes.isValid(scope)) seen.add(scope);
  }
  if (seen.isEmpty) return const <String>[];
  if (seen.contains(ApiScopes.jobsAll)) {
    return const <String>[ApiScopes.jobsAll];
  }
  return List<String>.unmodifiable(<String>[
    for (final scope in ApiScopes.all)
      if (scope != ApiScopes.jobsAll && seen.contains(scope)) scope,
  ]);
}

/// Разбирает JSON-список токенов из защищённого хранилища.
List<ApiScopedToken> parseApiScopedTokens(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <ApiScopedToken>[];
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const <ApiScopedToken>[];
  }
  if (decoded is! List) return const <ApiScopedToken>[];
  final result = <ApiScopedToken>[];
  final ids = <String>{};
  final tokens = <String>{};
  for (final item in decoded) {
    final parsed = ApiScopedToken.fromJson(item);
    if (parsed == null) continue;
    if (!ids.add(parsed.id)) continue;
    if (!tokens.add(parsed.token)) continue;
    result.add(parsed);
    if (result.length >= kMaxApiScopedTokens) break;
  }
  return List<ApiScopedToken>.unmodifiable(result);
}

/// Сериализует токены для хранения в защищённом хранилище.
String encodeApiScopedTokens(Iterable<ApiScopedToken> tokens) {
  return jsonEncode(<Object?>[for (final token in tokens) token.toJson()]);
}

String _randomHex(int bytes) {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
