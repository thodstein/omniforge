import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'cli_api_client.dart';
import 'cli_size_parser.dart';

/// Версия CLI (совпадает с версией приложения в `pubspec.yaml`).
const String omniforgeCliVersion = '0.1.0';

/// Адрес локального API OmniForge по умолчанию (loopback-режим).
const String defaultOmniforgeApiUrl = 'http://127.0.0.1:48920';

/// Таймаут ожидания задания по умолчанию, секунды.
const double defaultJobTimeoutSeconds = 600;

/// Единые коды возврата CLI (`INTEGRATION_API.md` §2.2).
abstract final class CliExitCode {
  /// Успешное выполнение операции.
  static const int ok = 0;

  /// Ошибка чтения/записи файла/пути или сетевая ошибка/недоступен сервер.
  static const int ioOrNetwork = 1;

  /// Сбой движка/задания (`failed`/`cancelled`, HTTP 409/5xx).
  static const int jobFailed = 2;

  /// Превышен таймаут ожидания задания.
  static const int timeout = 3;

  /// Невалидные аргументы/схема (включая HTTP 400/401/403/404/422).
  static const int usage = 4;
}

class _CliFailure implements Exception {
  const _CliFailure(this.exitCode, this.message);

  final int exitCode;
  final String message;

  @override
  String toString() => 'CliFailure($exitCode): $message';
}

/// Запускает CLI `omniforge-cli`.
///
/// [args] — аргументы командной строки (без имени исполняемого файла).
/// Вывод результата и ошибок пишется в [stdout]/[stderr]; при `--json` в
/// stdout пишется строгий JSON, а человекочитаемые сообщения — в stderr.
/// Возвращает код возврата ([CliExitCode]).
///
/// [clientFactory] и [pollInterval] инъектируются для тестов; [clock]
/// используется для расчёта дедлайна ожидания задания; [environment] по
/// умолчанию — [Platform.environment].
Future<int> runOmniforgeCli(
  List<String> args, {
  required StringSink stdout,
  required StringSink stderr,
  HttpClient Function()? clientFactory,
  Duration pollInterval = const Duration(milliseconds: 300),
  DateTime Function()? clock,
  Map<String, String>? environment,
}) async {
  final env = environment ?? Platform.environment;
  final jsonMode = args.contains('--json');
  CliApiClient? client;
  try {
    if (args.contains('--help') || args.contains('-h')) {
      stdout.writeln(_buildHelp(_findCommandToken(args)));
      return CliExitCode.ok;
    }
    if (args.contains('--version')) {
      if (jsonMode) {
        stdout.writeln(
          jsonEncode(<String, Object?>{
            'name': 'omniforge-cli',
            'version': omniforgeCliVersion,
          }),
        );
      } else {
        stdout.writeln('omniforge-cli $omniforgeCliVersion');
      }
      return CliExitCode.ok;
    }

    final tokens = List<String>.of(args);
    final globals = _GlobalOptions();
    var index = 0;
    String? commandToken;
    while (index < tokens.length) {
      final token = tokens[index];
      if (token == '--') {
        index++;
        if (index < tokens.length) {
          final candidate = tokens[index];
          index++;
          if (candidate.startsWith('-') && candidate != '-') {
            throw _CliFailure(
              CliExitCode.usage,
              'Неизвестный флаг «$candidate». Используйте --help для справки.',
            );
          }
          commandToken = candidate;
        }
        break;
      }
      final split = _splitFlag(token);
      if (_isGlobalFlagName(split.name)) {
        index = _consumeGlobalFlag(tokens, index, globals);
        continue;
      }
      if (token.startsWith('-') && token != '-') {
        throw _CliFailure(
          CliExitCode.usage,
          'Неизвестный флаг «$token». Используйте --help для справки.',
        );
      }
      commandToken = token;
      index++;
      break;
    }
    if (commandToken == null) {
      throw const _CliFailure(
        CliExitCode.usage,
        'Не указана команда. Используйте --help для справки.',
      );
    }
    final command = _canonicalCommand(commandToken);
    if (command == null) {
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестная команда «$commandToken». Используйте --help для справки.',
      );
    }
    final spec = _commandSpecs[command]!;
    final parsed = _parseCommandArgs(
      command,
      tokens.sublist(index),
      globals,
      spec,
    );

    final apiUrlRaw = (globals.apiUrl ?? env['OMNIFORGE_API_URL'] ?? '').trim();
    final baseUrl = apiUrlRaw.isEmpty ? defaultOmniforgeApiUrl : apiUrlRaw;
    final baseUri = _parseApiBaseUri(baseUrl);
    final tokenEnv = env['OMNIFORGE_API_TOKEN'];
    final tokenRaw = globals.token ?? tokenEnv;
    final trimmedToken = tokenRaw?.trim();
    final token = trimmedToken == null || trimmedToken.isEmpty
        ? null
        : trimmedToken;
    if (token == null && !_isLoopbackHost(baseUri.host)) {
      throw const _CliFailure(
        CliExitCode.usage,
        'Для сетевого (LAN) адреса API требуется токен: укажите --token или '
        'переменную окружения OMNIFORGE_API_TOKEN.',
      );
    }
    final normalizedBaseUrl = baseUrl.replaceFirst(RegExp(r'/+$'), '');
    var effectiveClientFactory = clientFactory ?? _defaultHttpClientFactory;
    if (clientFactory == null) {
      final caPathRaw =
          (globals.caCertPath ?? env['OMNIFORGE_API_CA_CERT'] ?? '').trim();
      SecurityContext? securityContext;
      if (caPathRaw.isNotEmpty) {
        final caFile = File(caPathRaw);
        if (!caFile.existsSync()) {
          throw _CliFailure(
            CliExitCode.usage,
            'Файл сертификата --ca-cert не найден: $caPathRaw',
          );
        }
        try {
          securityContext = SecurityContext(withTrustedRoots: false)
            ..setTrustedCertificatesBytes(caFile.readAsBytesSync());
        } on Object catch (error) {
          throw _CliFailure(
            CliExitCode.usage,
            'Не удалось загрузить сертификат --ca-cert: $error',
          );
        }
      }
      final insecure = globals.insecure;
      effectiveClientFactory = () {
        final httpClient = HttpClient(context: securityContext);
        httpClient.connectionTimeout = const Duration(seconds: 10);
        if (insecure) {
          httpClient.badCertificateCallback = (cert, host, port) => true;
        }
        return httpClient;
      };
    }
    client = CliApiClient(
      baseUrl: normalizedBaseUrl,
      token: token,
      clientFactory: effectiveClientFactory,
    );
    final timeoutMs = (globals.timeoutSeconds * 1000).round();
    final ctx = _CliContext(
      client: client,
      globals: globals,
      stdout: stdout,
      stderr: stderr,
      pollInterval: pollInterval,
      clock: clock ?? DateTime.now,
      timeout: Duration(milliseconds: timeoutMs < 1 ? 1 : timeoutMs),
    );
    return await _executeCommand(command, parsed, ctx);
  } on _CliFailure catch (failure) {
    return _reportFailure(failure, jsonMode, stdout, stderr);
  } on CliApiTransportException catch (error) {
    return _reportFailure(
      _CliFailure(CliExitCode.ioOrNetwork, error.message),
      jsonMode,
      stdout,
      stderr,
    );
  } finally {
    client?.close();
  }
}

int _reportFailure(
  _CliFailure failure,
  bool jsonMode,
  StringSink stdout,
  StringSink stderr,
) {
  if (jsonMode) {
    stdout.writeln(
      jsonEncode(<String, Object?>{
        'ok': false,
        'error': <String, Object?>{
          'code': failure.exitCode,
          'message': failure.message,
        },
      }),
    );
  }
  stderr.writeln(failure.message);
  return failure.exitCode;
}

HttpClient _defaultHttpClientFactory() {
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 10);
  return client;
}

/* --------------------------------------------------------------- разбор args */

class _GlobalOptions {
  bool json = false;
  bool async = false;
  bool insecure = false;
  String? apiUrl;
  String? token;
  String? caCertPath;
  double timeoutSeconds = defaultJobTimeoutSeconds;
}

const Set<String> _globalFlagNames = <String>{
  '--json',
  '--async',
  '--insecure',
  '--api-url',
  '--token',
  '--ca-cert',
  '--timeout',
  '--help',
  '-h',
  '--version',
};

bool _isGlobalFlagName(String name) => _globalFlagNames.contains(name);

({String name, String? inlineValue}) _splitFlag(String token) {
  if (token.startsWith('--')) {
    final eq = token.indexOf('=');
    if (eq > 2) {
      return (
        name: token.substring(0, eq),
        inlineValue: token.substring(eq + 1),
      );
    }
  }
  return (name: token, inlineValue: null);
}

void _rejectInlineValue(String name, String? inlineValue) {
  if (inlineValue != null) {
    throw _CliFailure(CliExitCode.usage, 'Флаг «$name» не принимает значение.');
  }
}

({String value, int nextIndex}) _takeFlagValue(
  List<String> tokens,
  int flagIndex,
  String name,
  String? inlineValue,
) {
  if (inlineValue != null) {
    return (value: inlineValue, nextIndex: flagIndex + 1);
  }
  final next = flagIndex + 1;
  if (next >= tokens.length) {
    throw _CliFailure(CliExitCode.usage, 'Флаг «$name» требует значение.');
  }
  return (value: tokens[next], nextIndex: next + 1);
}

int _consumeGlobalFlag(List<String> tokens, int index, _GlobalOptions globals) {
  final split = _splitFlag(tokens[index]);
  final name = split.name;
  switch (name) {
    case '--json':
      _rejectInlineValue(name, split.inlineValue);
      globals.json = true;
      return index + 1;
    case '--async':
      _rejectInlineValue(name, split.inlineValue);
      globals.async = true;
      return index + 1;
    case '--help':
    case '-h':
    case '--version':
      _rejectInlineValue(name, split.inlineValue);
      return index + 1;
    case '--api-url':
      final taken = _takeFlagValue(tokens, index, name, split.inlineValue);
      final value = taken.value.trim();
      if (value.isEmpty) {
        throw const _CliFailure(
          CliExitCode.usage,
          'Флаг «--api-url» не должен быть пустым.',
        );
      }
      globals.apiUrl = value;
      return taken.nextIndex;
    case '--token':
      final taken = _takeFlagValue(tokens, index, name, split.inlineValue);
      final value = taken.value.trim();
      if (value.isEmpty) {
        throw const _CliFailure(
          CliExitCode.usage,
          'Флаг «--token» не должен быть пустым.',
        );
      }
      globals.token = value;
      return taken.nextIndex;
    case '--insecure':
      _rejectInlineValue(name, split.inlineValue);
      globals.insecure = true;
      return index + 1;
    case '--ca-cert':
      final taken = _takeFlagValue(tokens, index, name, split.inlineValue);
      final value = taken.value.trim();
      if (value.isEmpty) {
        throw const _CliFailure(
          CliExitCode.usage,
          'Флаг «--ca-cert» не должен быть пустым.',
        );
      }
      globals.caCertPath = value;
      return taken.nextIndex;
    case '--timeout':
      final taken = _takeFlagValue(tokens, index, name, split.inlineValue);
      globals.timeoutSeconds = _parseTimeoutSeconds(taken.value);
      return taken.nextIndex;
    default:
      return index + 1;
  }
}

double _parseTimeoutSeconds(String raw) {
  final trimmed = raw.trim();
  final value = double.tryParse(trimmed);
  if (value == null || !value.isFinite || value <= 0) {
    throw _CliFailure(
      CliExitCode.usage,
      'Флаг «--timeout» должен быть положительным числом секунд '
      '(получено «$raw»).',
    );
  }
  return value;
}

String? _findCommandToken(List<String> args) {
  var index = 0;
  while (index < args.length) {
    final token = args[index];
    final split = _splitFlag(token);
    final name = split.name;
    if (name == '--help' ||
        name == '-h' ||
        name == '--version' ||
        name == '--json' ||
        name == '--async' ||
        name == '--insecure') {
      index++;
      continue;
    }
    if (name == '--api-url' ||
        name == '--token' ||
        name == '--ca-cert' ||
        name == '--timeout') {
      index += split.inlineValue != null ? 1 : 2;
      continue;
    }
    if (token.startsWith('-')) {
      index++;
      continue;
    }
    return _canonicalCommand(token);
  }
  return null;
}

String? _canonicalCommand(String token) {
  if (_commandSpecs.containsKey(token)) return token;
  if (token == 'verify-sig') return 'verify-signature';
  return null;
}

class _OptionSpec {
  const _OptionSpec(
    this.name, {
    this.takesValue = true,
    this.repeatable = false,
    this.aliases = const <String>[],
  });

  final String name;
  final bool takesValue;
  final bool repeatable;
  final List<String> aliases;
}

class _CommandSpec {
  const _CommandSpec({
    required this.name,
    required this.options,
    required this.summary,
    required this.usage,
    required this.details,
    this.allowPositionals = false,
  });

  final String name;
  final List<_OptionSpec> options;
  final String summary;
  final String usage;
  final String details;
  final bool allowPositionals;
}

class _ArgEntry {
  const _ArgEntry(this.option, this.value);

  final String? option;
  final String value;
}

class _CommandArgs {
  _CommandArgs(this.command);

  final String command;
  final Map<String, List<String>> options = <String, List<String>>{};
  final Set<String> flags = <String>{};
  final List<String> positionals = <String>[];
  final List<_ArgEntry> entries = <_ArgEntry>[];

  bool hasFlag(String name) => flags.contains(name);

  String? single(String name) {
    final list = options[name];
    if (list == null || list.isEmpty) return null;
    return list.last;
  }

  List<String> all(String name) => options[name] ?? const <String>[];
}

_CommandArgs _parseCommandArgs(
  String command,
  List<String> tokens,
  _GlobalOptions globals,
  _CommandSpec spec,
) {
  final args = _CommandArgs(command);
  final byName = <String, _OptionSpec>{};
  for (final option in spec.options) {
    byName['--${option.name}'] = option;
    for (final alias in option.aliases) {
      byName['--$alias'] = option;
    }
  }
  var index = 0;
  var positionalOnly = false;
  while (index < tokens.length) {
    final token = tokens[index++];
    if (positionalOnly) {
      args.positionals.add(token);
      args.entries.add(_ArgEntry(null, token));
      continue;
    }
    if (token == '--') {
      positionalOnly = true;
      continue;
    }
    if (!token.startsWith('-') || token == '-') {
      args.positionals.add(token);
      args.entries.add(_ArgEntry(null, token));
      continue;
    }
    final split = _splitFlag(token);
    final name = split.name;
    if (name == '-h' || _isGlobalFlagName(name)) {
      index = _consumeGlobalFlag(tokens, index - 1, globals);
      continue;
    }
    final option = byName[name];
    if (option == null) {
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестный флаг «$name» для команды «$command». '
        'Используйте «$command --help» для справки.',
      );
    }
    if (!option.takesValue) {
      if (split.inlineValue != null) {
        throw _CliFailure(
          CliExitCode.usage,
          'Флаг «--${option.name}» не принимает значение.',
        );
      }
      args.flags.add(option.name);
      continue;
    }
    final taken = _takeFlagValue(
      tokens,
      index - 1,
      '--${option.name}',
      split.inlineValue,
    );
    index = taken.nextIndex;
    if (taken.value.trim().isEmpty) {
      throw _CliFailure(
        CliExitCode.usage,
        'Флаг «--${option.name}» не должен быть пустым.',
      );
    }
    final list = args.options.putIfAbsent(option.name, () => <String>[]);
    if (list.isNotEmpty && !option.repeatable) {
      throw _CliFailure(
        CliExitCode.usage,
        'Флаг «--${option.name}» указан несколько раз.',
      );
    }
    list.add(taken.value);
    args.entries.add(_ArgEntry(option.name, taken.value));
  }
  if (!spec.allowPositionals && args.positionals.isNotEmpty) {
    throw _CliFailure(
      CliExitCode.usage,
      'Лишний аргумент «${args.positionals.first}» для команды «$command».',
    );
  }
  return args;
}

/* ------------------------------------------------------------- API-контекст */

class _CliContext {
  _CliContext({
    required this.client,
    required this.globals,
    required this.stdout,
    required this.stderr,
    required this.pollInterval,
    required this.clock,
    required this.timeout,
  });

  final CliApiClient client;
  final _GlobalOptions globals;
  final StringSink stdout;
  final StringSink stderr;
  final Duration pollInterval;
  final DateTime Function() clock;
  final Duration timeout;

  bool get json => globals.json;
  bool get async => globals.async;
}

Uri _parseApiBaseUri(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw _CliFailure(
      CliExitCode.usage,
      'Некорректный адрес API «$raw»: ожидается http://host:port '
      '(например, $defaultOmniforgeApiUrl).',
    );
  }
  if (uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      uri.path.contains('..')) {
    throw _CliFailure(
      CliExitCode.usage,
      'Некорректный адрес API «$raw»: не допускаются параметры, фрагмент, '
      'учётные данные или «..» в пути.',
    );
  }
  return uri;
}

bool _isLoopbackHost(String host) {
  final lower = host.toLowerCase();
  if (lower == 'localhost') return true;
  final address = InternetAddress.tryParse(host);
  return address != null && address.isLoopback;
}

int _exitCodeForHttpStatus(int status) {
  switch (status) {
    case 400:
    case 401:
    case 403:
    case 404:
    case 405:
    case 413:
    case 422:
      return CliExitCode.usage;
    default:
      return CliExitCode.jobFailed;
  }
}

void _ensureApiSuccess(CliApiResponse response, String operation) {
  final status = response.statusCode;
  if (response.isSuccess) return;
  final map = response.jsonMap;
  String? apiCode;
  String? apiMessage;
  if (map != null) {
    final rawCode = map['error'];
    if (rawCode is String && rawCode.trim().isNotEmpty) {
      apiCode = rawCode.trim();
    }
    final rawMessage = map['message'];
    if (rawMessage is String && rawMessage.trim().isNotEmpty) {
      apiMessage = rawMessage.trim();
    }
  }
  final buffer = StringBuffer('Ошибка API ($operation): HTTP $status');
  if (apiCode != null) buffer.write(' ($apiCode)');
  if (apiMessage != null) {
    buffer.write(': $apiMessage');
  } else if (map == null) {
    final raw = response.rawBody.trim();
    if (raw.isNotEmpty) {
      final short = raw.length > 300 ? '${raw.substring(0, 300)}…' : raw;
      buffer.write(': $short');
    }
  }
  throw _CliFailure(_exitCodeForHttpStatus(status), buffer.toString());
}

Map<String, Object?> _requireJsonMap(
  CliApiResponse response,
  String operation,
) {
  final map = response.jsonMap;
  if (map == null) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Некорректный ответ API ($operation): ожидался JSON-объект.',
    );
  }
  return map;
}

Future<CliApiResponse> _postJson(
  _CliContext ctx,
  String path,
  Map<String, Object?> body, {
  String? operation,
}) async {
  final response = await ctx.client.postJson(path, body);
  _ensureApiSuccess(response, operation ?? 'POST $path');
  return response;
}

/* ---------------------------------------------------------- файловые проверки */

Future<FileSystemEntityType> _pathType(String path, String label) async {
  try {
    return await FileSystemEntity.type(path, followLinks: true);
  } on FileSystemException catch (error) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Не удалось проверить путь ($label) $path: ${error.message}',
    );
  }
}

String _normalizePathValue(String raw, String label) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw _CliFailure(
      CliExitCode.usage,
      'Путь в $label не должен быть пустым.',
    );
  }
  if (trimmed.contains('\u0000')) {
    throw _CliFailure(
      CliExitCode.usage,
      'Путь в $label содержит недопустимые символы.',
    );
  }
  return p.normalize(p.absolute(trimmed));
}

Future<String> _requireExistingFile(String path, String label) async {
  final normalized = _normalizePathValue(path, label);
  final type = await _pathType(normalized, label);
  if (type == FileSystemEntityType.notFound) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Файл не найден ($label): $normalized',
    );
  }
  if (type == FileSystemEntityType.directory) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Ожидается файл, а не каталог ($label): $normalized',
    );
  }
  if (type != FileSystemEntityType.file) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Ожидается обычный файл ($label): $normalized',
    );
  }
  return normalized;
}

Future<String?> _validateOutputDir(String? dir) async {
  if (dir == null) return null;
  final normalized = _normalizePathValue(dir, '--out-dir');
  final type = await _pathType(normalized, '--out-dir');
  if (type == FileSystemEntityType.file) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Путь --out-dir указывает на файл, а не каталог: $normalized',
    );
  }
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.directory) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'Недопустимый путь --out-dir: $normalized',
    );
  }
  return normalized;
}

int? _parseThreads(_CommandArgs args) {
  final raw = _optionalSingle(args, 'threads');
  if (raw == null) return null;
  final value = int.tryParse(raw);
  if (value == null || value < 1) {
    throw _CliFailure(
      CliExitCode.usage,
      'Флаг --threads должен быть целым числом ≥ 1 (получено «$raw»).',
    );
  }
  return value;
}

bool _hasExtension(String path, String extension) {
  return path.toLowerCase().endsWith(extension.toLowerCase());
}

/* ----------------------------------------------------------- разбор значений */

String _requireSingle(_CommandArgs args, String name, String hint) {
  final value = args.single(name)?.trim();
  if (value == null || value.isEmpty) {
    throw _CliFailure(
      CliExitCode.usage,
      'Команда «${args.command}» требует флаг --$name ($hint).',
    );
  }
  return value;
}

String? _optionalSingle(_CommandArgs args, String name) {
  final value = args.single(name)?.trim();
  if (value == null || value.isEmpty) return null;
  return value;
}

List<String> _collectInputs(_CommandArgs args) {
  final result = <String>[];
  for (final entry in args.entries) {
    if (entry.option == 'inputs') {
      for (final part in entry.value.split(',')) {
        final trimmed = part.trim();
        if (trimmed.isNotEmpty) result.add(trimmed);
      }
    } else if (entry.option == null) {
      final trimmed = entry.value.trim();
      if (trimmed.isNotEmpty) result.add(trimmed);
    }
  }
  return result;
}

List<String> _resolveOcrLanguages(List<String> rawValues) {
  if (rawValues.isEmpty) return const <String>['ru', 'en'];
  final tokens = <String>[];
  for (final raw in rawValues) {
    for (final part in raw.split(RegExp(r'[\s,;+]+'))) {
      final token = part.trim().toLowerCase();
      if (token.isNotEmpty) tokens.add(token);
    }
  }
  if (tokens.isEmpty) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Флаг --lang должен содержать коды языков (ru, en, mixed, auto).',
    );
  }
  final result = <String>[];
  void add(String value) {
    if (!result.contains(value)) result.add(value);
  }

  for (final token in tokens) {
    if (token == 'ru' ||
        token == 'rus' ||
        token == 'russian' ||
        token == 'cyrillic' ||
        token == 'русский' ||
        token == 'кириллица') {
      add('ru');
    } else if (token == 'en' ||
        token == 'eng' ||
        token == 'english' ||
        token == 'lat' ||
        token == 'latin') {
      add('en');
    } else if (token == 'mixed' ||
        token == 'auto' ||
        token == 'ru-en' ||
        token == 'ruen') {
      add('ru');
      add('en');
    } else {
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестный код языка OCR «$token» (допустимо: ru, en, mixed, auto).',
      );
    }
  }
  if (result.isEmpty) return const <String>['ru', 'en'];
  return result;
}

String _resolveOcrFormat(String? rawFormat, {required bool searchablePdf}) {
  final String? explicit = rawFormat == null
      ? null
      : switch (rawFormat.trim().toLowerCase().replaceAll('-', '_')) {
          'text' || 'txt' || 'md' || 'markdown' || 'recognize' => 'text',
          'searchable_pdf' ||
          'searchable' ||
          'searchablepdf' => 'searchable_pdf',
          'tables' || 'table' || 'xlsx' => 'tables',
          _ => throw _CliFailure(
            CliExitCode.usage,
            'Неизвестный формат OCR «$rawFormat» '
            '(допустимо: text, searchable_pdf, tables).',
          ),
        };
  if (searchablePdf) {
    if (explicit != null && explicit != 'searchable_pdf') {
      throw _CliFailure(
        CliExitCode.usage,
        'Флаг --searchable-pdf несовместим с --format $rawFormat.',
      );
    }
    return 'searchable_pdf';
  }
  return explicit ?? 'text';
}

String _normalizeTargetFormat(String raw) {
  var value = raw.trim().toLowerCase();
  while (value.startsWith('.')) {
    value = value.substring(1);
  }
  if (RegExp(r'^pdf/?a(?:[-_/]?[123][bu])?$').hasMatch(value)) {
    return value.startsWith('pdf/a')
        ? value.replaceFirst('pdf/a', 'pdfa')
        : value;
  }
  if (value.isEmpty || !RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(value)) {
    throw _CliFailure(
      CliExitCode.usage,
      'Недопустимый целевой формат «$raw» (пример: pdf, docx, png).',
    );
  }
  return value;
}

bool _isPdfaTarget(String target) =>
    RegExp(r'^pdf/?a(?:[-_/]?[123][bu])?$').hasMatch(target);

String _normalizePdfaLevel(String raw) {
  final text = raw.trim().toLowerCase();
  final match = RegExp(r'^(?:pdf/?a[-_/]?)?([123][bu])$').firstMatch(text);
  if (match == null) {
    throw _CliFailure(
      CliExitCode.usage,
      'Некорректный уровень PDF/A «$raw» (допустимо: 1b, 2b, 2u, 3b '
      'или PDF/A-2b).',
    );
  }
  return match.group(1)!;
}

String? _pdfaLevelFromTarget(String target) {
  final match = RegExp(r'^pdf/?a[-_/]?([123][bu])$').firstMatch(target);
  return match?.group(1);
}

String _validateTranscribeLanguage(String raw) {
  final normalized = raw.trim().toLowerCase().replaceAll('_', '-');
  if (normalized == 'auto') return 'auto';
  if (!RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})?$').hasMatch(normalized)) {
    throw _CliFailure(
      CliExitCode.usage,
      'Некорректный код языка «$raw» (ожидается auto, ru, en и т.п.).',
    );
  }
  return normalized;
}

List<String> _resolveTranscribeFormats(List<String> rawValues) {
  if (rawValues.isEmpty) return const <String>['txt', 'srt'];
  final result = <String>[];
  for (final raw in rawValues) {
    for (final part in raw.split(',')) {
      final value = part.trim().toLowerCase();
      if (value.isEmpty) continue;
      final canonical = switch (value) {
        'txt' || 'text' => 'txt',
        'srt' => 'srt',
        'vtt' => 'vtt',
        'md' || 'markdown' => 'md',
        _ => throw _CliFailure(
          CliExitCode.usage,
          'Неизвестный формат транскрибации «$part» '
          '(допустимо: txt, md, srt, vtt).',
        ),
      };
      if (!result.contains(canonical)) result.add(canonical);
    }
  }
  if (result.isEmpty) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Флаг --formats должен содержать хотя бы один формат '
      '(txt, md, srt, vtt).',
    );
  }
  return result;
}

const List<String> _defaultRedactRuleFlags = <String>[
  'redact_inn',
  'redact_snils',
  'redact_passport',
  'redact_email',
  'redact_phone',
  'redact_card',
  'redact_ogrn',
  'redact_account',
];

const Map<String, String> _redactRuleAliases = <String, String>{
  'redact_inn': 'redact_inn',
  'inn': 'redact_inn',
  'redact_snils': 'redact_snils',
  'snils': 'redact_snils',
  'redact_passport': 'redact_passport',
  'passport': 'redact_passport',
  'redact_email': 'redact_email',
  'email': 'redact_email',
  'redact_phone': 'redact_phone',
  'phone': 'redact_phone',
  'redact_card': 'redact_card',
  'card': 'redact_card',
  'redact_bank_card': 'redact_card',
  'bank_card': 'redact_card',
  'redact_ogrn': 'redact_ogrn',
  'ogrn': 'redact_ogrn',
  'redact_account': 'redact_account',
  'account': 'redact_account',
  'redact_bank_account': 'redact_account',
  'bank_account': 'redact_account',
};

Map<String, bool> _resolveRedactRules(List<String> rawValues) {
  if (rawValues.isEmpty) {
    return <String, bool>{
      for (final flag in _defaultRedactRuleFlags) flag: true,
    };
  }
  final tokens = <String>[];
  for (final raw in rawValues) {
    for (final part in raw.split(',')) {
      final token = part.trim().toLowerCase();
      if (token.isNotEmpty) tokens.add(token);
    }
  }
  if (tokens.isEmpty) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Флаг --rules не содержит ни одного правила.',
    );
  }
  final result = <String, bool>{};
  for (final token in tokens) {
    final canonical = _redactRuleAliases[token];
    if (canonical == null) {
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестное правило редакции «$token» (допустимо: redact_inn/inn, '
        'snils, passport, email, phone, card, ogrn, account).',
      );
    }
    result[canonical] = true;
  }
  return result;
}

/* ------------------------------------------------------------- команды CLI */

Future<int> _executeCommand(
  String command,
  _CommandArgs args,
  _CliContext ctx,
) async {
  switch (command) {
    case 'health':
      return _runHealth(ctx);
    case 'search':
      return _runSearch(args, ctx);
    case 'ocr':
      return _runOcr(args, ctx);
    case 'convert':
      return _runConvert(args, ctx);
    case 'compress':
      return _runCompress(args, ctx);
    case 'merge':
      return _runMerge(args, ctx);
    case 'pipeline':
      return _runPipeline(args, ctx);
    case 'transcribe':
      return _runTranscribe(args, ctx);
    case 'diff':
      return _runDiff(args, ctx);
    case 'redact':
      return _runRedact(args, ctx);
    case 'mail-merge':
      return _runMailMerge(args, ctx);
    case 'verify-signature':
      return _runVerifySignature(args, ctx);
    default:
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестная команда «$command». Используйте --help для справки.',
      );
  }
}

Future<int> _runHealth(_CliContext ctx) async {
  const path = '/api/v1/health';
  final response = await ctx.client.get(path);
  _ensureApiSuccess(response, 'GET $path');
  final map = _requireJsonMap(response, 'GET $path');
  if (ctx.json) {
    _writeJson(ctx.stdout, map);
  } else {
    _printHealthHuman(ctx.stdout, map);
  }
  return CliExitCode.ok;
}

Future<int> _runSearch(_CommandArgs args, _CliContext ctx) async {
  final query = _requireSingle(args, 'query', 'поисковая строка');
  final limitRaw = _optionalSingle(args, 'limit');
  final queryParams = <String, String>{'q': query};
  if (limitRaw != null) {
    final limit = int.tryParse(limitRaw);
    if (limit == null || limit < 1) {
      throw _CliFailure(
        CliExitCode.usage,
        'Флаг --limit должен быть положительным целым числом '
        '(получено «$limitRaw»).',
      );
    }
    queryParams['limit'] = '$limit';
  }
  final category = _optionalSingle(args, 'category');
  if (category != null) queryParams['category'] = category;
  final dateFrom = _optionalSingle(args, 'date-from');
  if (dateFrom != null) queryParams['date_from'] = dateFrom;
  final dateTo = _optionalSingle(args, 'date-to');
  if (dateTo != null) queryParams['date_to'] = dateTo;
  const path = '/api/v1/search';
  final response = await ctx.client.get(path, query: queryParams);
  _ensureApiSuccess(response, 'GET $path');
  final map = _requireJsonMap(response, 'GET $path');
  if (ctx.json) {
    _writeJson(ctx.stdout, map);
  } else {
    _printSearchHuman(ctx.stdout, map);
  }
  return CliExitCode.ok;
}

Future<int> _runOcr(_CommandArgs args, _CliContext ctx) async {
  final input = await _requireExistingFile(
    _requireSingle(args, 'input', 'путь к изображению или PDF'),
    '--input',
  );
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  final languages = _resolveOcrLanguages(args.all('lang'));
  final format = _resolveOcrFormat(
    _optionalSingle(args, 'format'),
    searchablePdf: args.hasFlag('searchable-pdf'),
  );
  final extractMeta = args.hasFlag('extract-meta');
  final noIndex = args.hasFlag('no-index');
  final body = <String, Object?>{
    'source_path': input,
    'languages': languages,
    'output_format': format,
    'extract_entities': extractMeta,
    'output_dir': ?outDir,
    if (noIndex) 'options': <String, Object?>{'index': false},
  };
  const path = '/api/v1/jobs/ocr';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runConvert(_CommandArgs args, _CliContext ctx) async {
  final inputRaw = _requireSingle(args, 'input', 'путь к исходному документу');
  final target = _normalizeTargetFormat(
    _requireSingle(args, 'to', 'целевой формат, например pdf'),
  );
  final input = await _requireExistingFile(inputRaw, '--input');
  final pdfaLevelRaw = _optionalSingle(args, 'pdfa-level');
  final isPdfa = _isPdfaTarget(target);
  String? pdfaLevel;
  if (pdfaLevelRaw != null) {
    if (!isPdfa) {
      throw const _CliFailure(
        CliExitCode.usage,
        'Флаг --pdfa-level допустим только с --to pdfa или pdf/a.',
      );
    }
    pdfaLevel = _normalizePdfaLevel(pdfaLevelRaw);
  }
  if (isPdfa) {
    final targetLevel = _pdfaLevelFromTarget(target);
    if (targetLevel != null && pdfaLevel != null && targetLevel != pdfaLevel) {
      throw _CliFailure(
        CliExitCode.usage,
        'Уровень PDF/A в --to ($targetLevel) не совпадает с --pdfa-level '
        '($pdfaLevel).',
      );
    }
    pdfaLevel ??= targetLevel;
    if (!_hasExtension(input, '.pdf')) {
      throw const _CliFailure(
        CliExitCode.usage,
        'Конвертация в PDF/A поддерживается только для PDF-источников: '
        'сначала конвертируйте документ в PDF (--to pdf).',
      );
    }
  }
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  final sheet = _optionalSingle(args, 'sheet');
  final body = <String, Object?>{
    'source_path': input,
    'target_format': target,
    'output_dir': ?outDir,
    'sheet_name': ?sheet,
    'pdfa_level': ?pdfaLevel,
  };
  const path = '/api/v1/jobs/convert';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runCompress(_CommandArgs args, _CliContext ctx) async {
  final input = await _requireExistingFile(
    _requireSingle(args, 'input', 'путь к PDF-файлу'),
    '--input',
  );
  final maxSizeRaw = _optionalSingle(args, 'max-size');
  final presetRaw = _optionalSingle(args, 'preset');
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  int? maxSizeBytes;
  if (maxSizeRaw != null) {
    try {
      maxSizeBytes = parseByteSize(maxSizeRaw);
    } on FormatException catch (error) {
      throw _CliFailure(CliExitCode.usage, error.message);
    }
    if (maxSizeBytes < 1024) {
      throw _CliFailure(
        CliExitCode.usage,
        'Максимальный размер должен быть не менее 1024 байт '
        '(получено $maxSizeBytes Б).',
      );
    }
  }
  String? preset;
  if (presetRaw != null) {
    preset = presetRaw.trim().toLowerCase();
    if (preset != 'screen' && preset != 'office' && preset != 'print') {
      throw _CliFailure(
        CliExitCode.usage,
        'Неизвестный пресет сжатия «$presetRaw» '
        '(допустимо: screen, office, print).',
      );
    }
  }
  if (!_hasExtension(input, '.pdf')) {
    throw _CliFailure(
      CliExitCode.usage,
      'Команда «compress» принимает только PDF-файлы: $input',
    );
  }
  final body = <String, Object?>{
    'source_path': input,
    'max_size_bytes': ?maxSizeBytes,
    'preset': ?preset,
    'output_dir': ?outDir,
  };
  const path = '/api/v1/jobs/compress';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runMerge(_CommandArgs args, _CliContext ctx) async {
  final rawInputs = _collectInputs(args);
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  if (rawInputs.length < 2) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Команда «merge» требует не менее двух PDF-файлов '
      '(--inputs a.pdf,b.pdf или позиционные аргументы).',
    );
  }
  final inputs = <String>[];
  for (final raw in rawInputs) {
    final input = await _requireExistingFile(raw, '--inputs');
    if (!_hasExtension(input, '.pdf')) {
      throw _CliFailure(
        CliExitCode.usage,
        'Команда «merge» принимает только PDF-файлы: $input',
      );
    }
    inputs.add(input);
  }
  final body = <String, Object?>{'source_paths': inputs, 'output_dir': ?outDir};
  const path = '/api/v1/jobs/merge';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runPipeline(_CommandArgs args, _CliContext ctx) async {
  final preset = _requireSingle(args, 'preset', 'id или имя пайплайна');
  final rawInputs = _collectInputs(args);
  if (rawInputs.isEmpty) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Команда «pipeline» требует флаг --input '
      '(путь или несколько путей через запятую).',
    );
  }
  final outDirExplicitRaw = _optionalSingle(args, 'out-dir');
  final String outDir;
  if (outDirExplicitRaw != null) {
    outDir = (await _validateOutputDir(outDirExplicitRaw))!;
  } else {
    outDir = p.normalize(p.absolute(Directory.current.path));
  }
  final threads = _parseThreads(args);
  final variables = <String, String>{};
  for (final raw in args.all('var')) {
    final eq = raw.indexOf('=');
    if (eq <= 0) {
      throw _CliFailure(
        CliExitCode.usage,
        'Формат --var: key=value (получено «$raw»).',
      );
    }
    final key = raw.substring(0, eq).trim();
    if (key.isEmpty) {
      throw _CliFailure(
        CliExitCode.usage,
        'Формат --var: key=value (получено «$raw»).',
      );
    }
    variables[key] = raw.substring(eq + 1).trim();
  }
  final stopOnError = !args.hasFlag('no-stop-on-error');
  final inputs = <String>[];
  for (final raw in rawInputs) {
    inputs.add(await _requireExistingFile(raw, '--input'));
  }
  final body = <String, Object?>{
    'inputs': inputs,
    'output_dir': outDir,
    'variables': variables,
    'stop_on_error': stopOnError,
    'threads': ?threads,
  };
  final path = '/api/v1/jobs/pipeline/${Uri.encodeComponent(preset)}';
  final operation = 'POST /api/v1/jobs/pipeline/$preset';
  final response = await _postJson(ctx, path, body, operation: operation);
  final map = _requireJsonMap(response, operation);
  return _completeJob(ctx, map, operation: operation);
}

Future<int> _runTranscribe(_CommandArgs args, _CliContext ctx) async {
  final input = await _requireExistingFile(
    _requireSingle(args, 'input', 'путь к аудио- или видеофайлу'),
    '--input',
  );
  final language = _validateTranscribeLanguage(
    _optionalSingle(args, 'lang') ?? 'auto',
  );
  final formats = _resolveTranscribeFormats(args.all('formats'));
  final translate = args.hasFlag('translate');
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  final threads = _parseThreads(args);
  final modelRaw = _optionalSingle(args, 'model');
  String? model;
  if (modelRaw != null) {
    model = modelRaw.trim().toLowerCase();
    if (model != 'small' && model != 'medium') {
      throw _CliFailure(
        CliExitCode.usage,
        'Флаг --model должен быть small или medium (получено «$modelRaw»).',
      );
    }
  }
  final modelPathRaw = _optionalSingle(args, 'model-path');
  String? modelPath;
  if (modelPathRaw != null) {
    modelPath = await _requireExistingFile(modelPathRaw, '--model-path');
  }
  if (model != null && modelPath != null) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Укажите что-то одно: --model (small/medium) или --model-path.',
    );
  }
  final body = <String, Object?>{
    'source_path': input,
    'language': language,
    'translate': translate,
    'format': formats,
    'output_dir': ?outDir,
    'threads': ?threads,
    'model': ?model,
    'model_path': ?modelPath,
  };
  const path = '/api/v1/jobs/transcribe';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runDiff(_CommandArgs args, _CliContext ctx) async {
  final originalRaw = _requireSingle(
    args,
    'original',
    'путь к исходному документу',
  );
  final modifiedRaw = _requireSingle(
    args,
    'modified',
    'путь к изменённому документу',
  );
  final original = await _requireExistingFile(originalRaw, '--original');
  final modified = await _requireExistingFile(modifiedRaw, '--modified');
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  final modeRaw = _optionalSingle(args, 'mode');
  String? mode;
  if (modeRaw != null) {
    mode = modeRaw.trim().toLowerCase();
    if (mode != 'text' && mode != 'visual' && mode != 'both') {
      throw _CliFailure(
        CliExitCode.usage,
        'Поле --mode должно быть text, visual или both '
        '(получено «$modeRaw»).',
      );
    }
  }
  final bothPdf =
      _hasExtension(original, '.pdf') && _hasExtension(modified, '.pdf');
  final bothXlsx =
      _hasExtension(original, '.xlsx') && _hasExtension(modified, '.xlsx');
  if (!bothPdf && !bothXlsx) {
    throw const _CliFailure(
      CliExitCode.usage,
      'Сравнение поддерживается только для пар PDF→PDF или XLSX→XLSX.',
    );
  }
  final body = <String, Object?>{
    'source_path_original': original,
    'source_path_modified': modified,
    'output_dir': ?outDir,
    'mode': ?mode,
  };
  const path = '/api/v1/jobs/diff';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runRedact(_CommandArgs args, _CliContext ctx) async {
  final input = await _requireExistingFile(
    _requireSingle(args, 'input', 'путь к PDF-файлу'),
    '--input',
  );
  final rules = _resolveRedactRules(args.all('rules'));
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  if (!_hasExtension(input, '.pdf')) {
    throw _CliFailure(
      CliExitCode.usage,
      'Команда «redact» принимает только PDF-файлы: $input',
    );
  }
  final body = <String, Object?>{
    'source_path': input,
    'rules': rules,
    'output_dir': ?outDir,
  };
  const path = '/api/v1/jobs/redact';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runMailMerge(_CommandArgs args, _CliContext ctx) async {
  final templateRaw = _requireSingle(args, 'template', 'путь к шаблону DOCX');
  final dataRaw = _requireSingle(args, 'data', 'путь к таблице XLSX');
  final template = await _requireExistingFile(templateRaw, '--template');
  final data = await _requireExistingFile(dataRaw, '--data');
  final outDir = await _validateOutputDir(_optionalSingle(args, 'out-dir'));
  final nameTemplate = _optionalSingle(args, 'name-template');
  final sheet = _optionalSingle(args, 'sheet');
  final body = <String, Object?>{
    'template_path': template,
    'data_path': data,
    'output_dir': ?outDir,
    'file_name_template': ?nameTemplate,
    'sheet_name': ?sheet,
  };
  const path = '/api/v1/jobs/mail-merge';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _runVerifySignature(_CommandArgs args, _CliContext ctx) async {
  final input = await _requireExistingFile(
    _requireSingle(args, 'input', 'путь к PDF, P7S или SIG-файлу'),
    '--input',
  );
  final signatureRaw = _optionalSingle(args, 'signature');
  final signature = signatureRaw == null
      ? null
      : await _requireExistingFile(signatureRaw, '--signature');
  var applyStamp = args.hasFlag('apply-stamp');
  String? outDirRaw = _optionalSingle(args, 'out-dir');
  final stampOutRaw = _optionalSingle(args, 'stamp-out');
  if (stampOutRaw != null) {
    applyStamp = true;
    final stampTarget = _normalizePathValue(stampOutRaw, '--stamp-out');
    final stampType = await _pathType(stampTarget, '--stamp-out');
    if (stampType == FileSystemEntityType.directory) {
      outDirRaw ??= stampTarget;
    } else {
      outDirRaw ??= p.dirname(stampTarget);
    }
  }
  final outDir = await _validateOutputDir(outDirRaw);
  final body = <String, Object?>{
    'source_path': input,
    'detached_signature_path': ?signature,
    'apply_stamp': applyStamp,
    'output_dir': ?outDir,
  };
  const path = '/api/v1/jobs/verify-signature';
  final response = await _postJson(ctx, path, body);
  final map = _requireJsonMap(response, 'POST $path');
  if (response.statusCode == 200) {
    if (ctx.json) {
      _writeJson(ctx.stdout, map);
    } else {
      _printVerificationHuman(ctx.stdout, map);
    }
    return CliExitCode.ok;
  }
  return _completeJob(ctx, map, operation: 'POST $path');
}

Future<int> _completeJob(
  _CliContext ctx,
  Map<String, Object?> accepted, {
  required String operation,
}) async {
  final rawJobId = accepted['job_id'];
  final jobId = rawJobId is String ? rawJobId.trim() : '';
  if (jobId.isEmpty) {
    throw _CliFailure(
      CliExitCode.ioOrNetwork,
      'API не вернул job_id в ответе на $operation.',
    );
  }
  if (ctx.async) {
    if (ctx.json) {
      _writeJson(ctx.stdout, accepted);
    } else {
      _printAcceptedHuman(ctx.stdout, accepted);
    }
    return CliExitCode.ok;
  }
  final job = await _waitForJob(ctx, jobId);
  final status = job['status'];
  if (status == 'done') {
    if (ctx.json) {
      _writeJson(ctx.stdout, job);
    } else {
      _printJobHuman(ctx.stdout, job);
    }
    return CliExitCode.ok;
  }
  final rawError = job['error'];
  final detail = rawError is String ? rawError.trim() : '';
  final suffix = detail.isEmpty ? '' : ': $detail';
  final message = status == 'cancelled'
      ? 'Задание $jobId отменено$suffix.'
      : 'Задание $jobId завершилось с ошибкой '
            '(статус: ${status ?? 'неизвестен'})$suffix.';
  throw _CliFailure(CliExitCode.jobFailed, message);
}

Future<Map<String, Object?>> _waitForJob(_CliContext ctx, String jobId) async {
  final path = '/api/v1/jobs/${Uri.encodeComponent(jobId)}';
  final operation = 'GET $path';
  final interval = ctx.pollInterval <= Duration.zero
      ? const Duration(milliseconds: 1)
      : ctx.pollInterval;
  final deadline = ctx.clock().add(ctx.timeout);
  final stopwatch = Stopwatch()..start();
  try {
    while (true) {
      final response = await ctx.client.get(path);
      _ensureApiSuccess(response, operation);
      final map = _requireJsonMap(response, operation);
      final status = map['status'];
      if (status == 'done' || status == 'failed' || status == 'cancelled') {
        return map;
      }
      final now = ctx.clock();
      final remainingByClock = deadline.difference(now);
      final remainingByWatch = ctx.timeout - stopwatch.elapsed;
      final remaining = remainingByClock < remainingByWatch
          ? remainingByClock
          : remainingByWatch;
      if (remaining <= Duration.zero) {
        throw _CliFailure(
          CliExitCode.timeout,
          'Превышен таймаут ожидания задания $jobId '
          '(${_formatSeconds(ctx.timeout)} с).',
        );
      }
      final wait = remaining < interval ? remaining : interval;
      await Future<void>.delayed(wait);
    }
  } finally {
    stopwatch.stop();
  }
}

String _formatSeconds(Duration duration) {
  final seconds = duration.inMilliseconds / 1000;
  if (seconds == seconds.roundToDouble()) {
    return seconds.toInt().toString();
  }
  return seconds.toString();
}

/* ------------------------------------------------------------ вывод в stdout */

void _writeJson(StringSink out, Object? value) {
  out.writeln(jsonEncode(value));
}

void _printHealthHuman(StringSink out, Map<String, Object?> data) {
  out.writeln('Статус: ${data['status'] ?? 'неизвестно'}');
  out.writeln('Версия: ${data['version'] ?? 'неизвестно'}');
  out.writeln('Платформа: ${data['host_platform'] ?? 'неизвестно'}');
  out.writeln(
    'Максимум параллельных заданий: '
    '${data['max_concurrent_jobs'] ?? 'неизвестно'}',
  );
  final engines = data['engines'];
  if (engines is Map && engines.isNotEmpty) {
    out.writeln('Движки:');
    for (final entry in engines.entries) {
      final value = entry.value;
      if (value is Map) {
        final name = value['name'] ?? '${entry.key}';
        final available = value['available'] == true;
        final parts = <String>[
          '  - ${entry.key}: $name',
          available ? 'доступен' : 'недоступен',
        ];
        final version = value['version'];
        if (version is String && version.trim().isNotEmpty) {
          parts.add('версия $version');
        }
        final message = value['message'];
        if (message is String && message.trim().isNotEmpty) {
          parts.add(message.trim());
        }
        out.writeln(parts.join(' — '));
      } else {
        out.writeln('  - ${entry.key}: $value');
      }
    }
  } else {
    out.writeln('Движки: нет данных');
  }
}

void _printSearchHuman(StringSink out, Map<String, Object?> data) {
  out.writeln('Запрос: ${data['query'] ?? ''}');
  final count = data['count'];
  out.writeln('Найдено: ${count ?? 0}');
  final hits = data['hits'];
  if (hits is List && hits.isNotEmpty) {
    var number = 1;
    for (final hit in hits) {
      if (hit is Map) {
        final title = hit['title'];
        final path = hit['path'];
        final titleText = title is String ? title.trim() : '';
        final pathText = path is String ? path : '';
        final prefix = titleText.isEmpty ? '' : '$titleText — ';
        out.writeln('${number++}. $prefix$pathText');
        final snippet = hit['snippet'];
        if (snippet is String && snippet.trim().isNotEmpty) {
          out.writeln('   ${snippet.trim()}');
        }
      } else {
        out.writeln('${number++}. $hit');
      }
    }
  } else {
    out.writeln('Ничего не найдено.');
  }
}

void _printAcceptedHuman(StringSink out, Map<String, Object?> data) {
  final jobId = data['job_id'];
  out.writeln('Задание запущено: ${jobId ?? 'неизвестно'}');
  final status = data['status'];
  if (status != null) out.writeln('Статус: $status');
  final createdAt = data['created_at'];
  if (createdAt != null) out.writeln('Создано: $createdAt');
}

void _printJobHuman(StringSink out, Map<String, Object?> job) {
  final jobId = job['job_id'] ?? job['id'] ?? 'неизвестно';
  out.writeln('Задание: $jobId');
  final kind = job['kind'];
  if (kind != null) out.writeln('Тип: $kind');
  out.writeln('Статус: ${job['status'] ?? 'неизвестно'}');
  final outputs = job['outputs'];
  if (outputs is List && outputs.isNotEmpty) {
    out.writeln('Выходные файлы:');
    for (final item in outputs) {
      out.writeln('  - $item');
    }
  } else {
    out.writeln('Выходные файлы: нет');
  }
  final bytesIn = job['bytes_in'];
  final bytesOut = job['bytes_out'];
  if (bytesIn != null || bytesOut != null) {
    out.writeln('Байт вход/выход: ${bytesIn ?? 0} / ${bytesOut ?? 0}');
  }
  final durationMs = job['duration_ms'];
  if (durationMs is num) {
    out.writeln('Длительность: ${durationMs.toInt()} мс');
  }
  final error = job['error'];
  if (error is String && error.trim().isNotEmpty) {
    out.writeln('Ошибка: ${error.trim()}');
  }
}

void _printVerificationHuman(StringSink out, Map<String, Object?> data) {
  final valid = data['valid'] == true;
  out.writeln(valid ? 'Подпись действительна.' : 'Подпись недействительна.');
  final source = data['source'];
  if (source != null) out.writeln('Файл: $source');
  final detached = data['detached_signature'];
  if (detached != null) out.writeln('Откреплённая подпись: $detached');
  final signatures = data['signatures'];
  if (signatures is List) {
    out.writeln('Подписей: ${signatures.length}');
    for (final signature in signatures) {
      if (signature is! Map) {
        out.writeln('  - $signature');
        continue;
      }
      final kind = signature['kind'] ?? 'подпись';
      final sigValid = signature['valid'] == true;
      final fieldName = signature['field_name'];
      final fieldSuffix = fieldName == null ? '' : ' (поле $fieldName)';
      out.writeln(
        '  - $kind: ${sigValid ? 'действительна' : 'недействительна'}'
        '$fieldSuffix',
      );
      final signers = signature['signers'];
      if (signers is List) {
        for (final signer in signers) {
          if (signer is! Map) continue;
          final commonName = signer['common_name'];
          final organization = signer['organization'];
          final status = signer['status'];
          final orgSuffix = organization == null ? '' : ' ($organization)';
          out.writeln(
            '    * ${commonName ?? 'подписант'}$orgSuffix, '
            'статус: ${status ?? 'неизвестен'}',
          );
        }
      }
      final sigError = signature['error'];
      if (sigError != null) out.writeln('    Ошибка: $sigError');
    }
  }
  final message = data['message'];
  if (message != null) out.writeln('Сообщение: $message');
}

/* ------------------------------------------------------------- справка CLI */

const String _exitCodesHelp = '''
Коды возврата:
  0 — успех
  1 — ошибка чтения/записи файла, неверный путь, сеть/недоступен сервер
  2 — сбой движка/задания (status failed/cancelled, HTTP 409/5xx)
  3 — превышен таймаут ожидания задания
  4 — невалидные аргументы/схема (включая HTTP 400/401/403/404/422)''';

const String _globalFlagsHelp = '''
Глобальные флаги (можно указывать до или после команды):
  --json              Строгий JSON только в stdout (сообщения — в stderr)
  --api-url <url>     Адрес локального API (по умолчанию
                      http://127.0.0.1:48920 или OMNIFORGE_API_URL; https://…)
  --token <token>     Токен Bearer (или OMNIFORGE_API_TOKEN; обязателен для LAN)
  --ca-cert <файл>    PEM-сертификат локального HTTPS API (или OMNIFORGE_API_CA_CERT)
  --insecure          Не проверять сертификат HTTPS API (только для своего сервера!)
  --async             Не ожидать завершения задания (вернуть ответ 202)
  --timeout <сек>     Таймаут ожидания задания в секундах (по умолчанию 600)
  --version           Показать версию CLI
  -h, --help          Показать справку (общую или по команде)''';

const String _commandListHelp = '''
Команды:
  health              Проверить состояние локального API и движков
  search              Полнотекстовый поиск по локальному индексу
  ocr                 Распознавание текста (OCR)
  convert             Конвертация документа в целевой формат
  compress            Сжатие PDF до заданного размера или пресета
  merge               Объединение нескольких PDF
  pipeline            Запуск пайплайна по пресету
  transcribe          Транскрибация аудио/видео (whisper.cpp)
  diff                Сравнение двух документов (PDF→PDF, XLSX→XLSX)
  redact              Санитизация персональных данных (PII) в PDF
  mail-merge          Пакетная генерация документов по шаблону
  verify-signature    Проверка электронной подписи (алиас: verify-sig)''';

String _buildHelp(String? commandName) {
  if (commandName != null) {
    final spec = _commandSpecs[commandName];
    if (spec != null) {
      return <String>[
        'Использование:',
        '  ${spec.usage}',
        '',
        spec.summary,
        '',
        'Параметры:',
        spec.details.trimRight(),
        '',
        _globalFlagsHelp,
        '',
        _exitCodesHelp,
      ].join('\n');
    }
  }
  return <String>[
    'omniforge-cli $omniforgeCliVersion — клиент локального REST API OmniForge',
    '',
    'Использование:',
    '  omniforge-cli [глобальные флаги] <команда> [параметры команды]',
    '  omniforge-cli <команда> --help',
    '',
    _commandListHelp,
    '',
    _globalFlagsHelp,
    '',
    'Переменные окружения:',
    '  OMNIFORGE_API_URL   Адрес локального API (по умолчанию',
    '                      http://127.0.0.1:48920)',
    '  OMNIFORGE_API_TOKEN Токен Bearer (обязателен для LAN-адресов)',
    '',
    'CLI обращается только к локальному API OmniForge: приложение должно быть',
    'запущено с включённым локальным API (loopback или LAN с токеном).',
    '',
    _exitCodesHelp,
  ].join('\n');
}

const Map<String, _CommandSpec> _commandSpecs = <String, _CommandSpec>{
  'health': _CommandSpec(
    name: 'health',
    options: <_OptionSpec>[],
    summary:
        'Проверяет доступность локального API и состояние движков '
        '(GET /api/v1/health). Токен не требуется.',
    usage: 'omniforge-cli health [--json]',
    details: '  Флагов нет (кроме глобальных).',
  ),
  'search': _CommandSpec(
    name: 'search',
    options: <_OptionSpec>[
      _OptionSpec('query', aliases: <String>['q']),
      _OptionSpec('limit'),
      _OptionSpec('category'),
      _OptionSpec('date-from'),
      _OptionSpec('date-to'),
    ],
    summary:
        'Полнотекстовый поиск по локальному индексу '
        '(GET /api/v1/search).',
    usage:
        'omniforge-cli search --query <строка> [--limit N] '
        '[--date-from <дата>] [--date-to <дата>] [--json]',
    details: '''
  --query, --q <строка>   Поисковый запрос (обязателен)
  --limit <N>             Максимум результатов, целое 1…100
  --category <категория>  Категория документа (не поддерживается индексом)
  --date-from <дата>      Начало периода: ISO-8601 (2026-12-27) или epoch
  --date-to <дата>        Конец периода включительно (ISO-8601 или epoch)''',
  ),
  'ocr': _CommandSpec(
    name: 'ocr',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('lang', repeatable: true, aliases: <String>['languages']),
      _OptionSpec('searchable-pdf', takesValue: false),
      _OptionSpec('extract-meta', takesValue: false),
      _OptionSpec('format', aliases: <String>['output-format']),
      _OptionSpec('out-dir', aliases: <String>['out']),
      _OptionSpec('no-index', takesValue: false),
    ],
    summary: 'Распознавание текста (POST /api/v1/jobs/ocr).',
    usage: 'omniforge-cli ocr --input <файл> [параметры] [--json]',
    details: '''
  --input <файл>         Исходное изображение или PDF (обязателен)
  --lang <коды>          Языки через запятую: ru, en, mixed, auto
                         (по умолчанию ru,en)
  --searchable-pdf       Сформировать Searchable PDF
                         (output_format=searchable_pdf)
  --extract-meta         Извлечь реквизиты (extract_entities=true)
  --format <формат>      text | searchable_pdf | tables (по умолчанию text);
                         алиас: --output-format
  --out-dir <каталог>    Каталог результатов; алиас: --out
  --no-index             Не индексировать результат (options.index=false)''',
  ),
  'convert': _CommandSpec(
    name: 'convert',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('to', aliases: <String>['format', 'output-format']),
      _OptionSpec('pdfa-level'),
      _OptionSpec('out-dir', aliases: <String>['out']),
      _OptionSpec('sheet'),
    ],
    summary:
        'Конвертация документа в целевой формат '
        '(POST /api/v1/jobs/convert).',
    usage:
        'omniforge-cli convert --input <файл> --to <формат> '
        '[--pdfa-level 1b|2b|2u|3b] [--out-dir <каталог>] [--sheet <лист>] '
        '[--json]',
    details: '''
  --input <файл>         Исходный документ (обязателен)
  --to <формат>          Целевой формат: pdf, docx, png, pdfa, pdf/a, ...
                         (обязателен; алиасы: --format, --output-format)
  --pdfa-level <уровень> Уровень PDF/A (1b, 2b, 2u, 3b или PDF/A-2b) для
                         --to pdfa/pdf/a (PDF-источник; по умолчанию 2b)
  --out-dir <каталог>    Каталог результатов; алиас: --out
  --sheet <лист>         Имя листа для таблиц (sheet_name)''',
  ),
  'compress': _CommandSpec(
    name: 'compress',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('max-size'),
      _OptionSpec('preset'),
      _OptionSpec('out-dir', aliases: <String>['out']),
    ],
    summary:
        'Сжатие PDF до заданного размера или пресета '
        '(POST /api/v1/jobs/compress).',
    usage:
        'omniforge-cli compress --input <pdf> [--max-size <размер>] '
        '[--preset screen|office|print] [--out-dir <каталог>] [--json]',
    details: '''
  --input <pdf>          Исходный PDF-файл (обязателен)
  --max-size <размер>    Целевой размер: 2MB, 1.5MB, 500KB, 2048KB, 100000B
                         (единицы B/KB/MB/GB, 1 КБ = 1024 Б, минимум 1024 Б)
  --preset <пресет>      screen | office | print
  --out-dir <каталог>    Каталог результатов; алиас: --out''',
  ),
  'merge': _CommandSpec(
    name: 'merge',
    options: <_OptionSpec>[
      _OptionSpec('inputs', repeatable: true, aliases: <String>['input']),
      _OptionSpec('out-dir', aliases: <String>['out']),
    ],
    allowPositionals: true,
    summary:
        'Объединение нескольких PDF в один файл '
        '(POST /api/v1/jobs/merge). Требуется не менее двух PDF.',
    usage:
        'omniforge-cli merge --inputs <a.pdf,b.pdf> [--inputs <c.pdf>] '
        '[--out-dir <каталог>] [--json]\n'
        '  omniforge-cli merge <a.pdf> <b.pdf> [--out-dir <каталог>] [--json]',
    details: '''
  --inputs <список>      Пути к PDF через запятую; флаг можно повторять
  --input <список>       Синоним --inputs
  <пути>                 Позиционные аргументы также допускаются
  --out-dir <каталог>    Каталог результатов; алиас: --out''',
  ),
  'pipeline': _CommandSpec(
    name: 'pipeline',
    options: <_OptionSpec>[
      _OptionSpec('preset'),
      _OptionSpec('inputs', repeatable: true, aliases: <String>['input']),
      _OptionSpec('out-dir', aliases: <String>['out']),
      _OptionSpec('var', repeatable: true),
      _OptionSpec('no-stop-on-error', takesValue: false),
      _OptionSpec('threads'),
    ],
    allowPositionals: true,
    summary:
        'Запуск пайплайна по пресету '
        '(POST /api/v1/jobs/pipeline/{preset}).',
    usage:
        'omniforge-cli pipeline --preset <id|имя> '
        '--input <файл[,файл]> [--out-dir <каталог>] '
        '[--threads N] [--var key=value ...] [--no-stop-on-error] [--json]',
    details: '''
  --preset <id|имя>      Идентификатор или имя пайплайна (обязателен)
  --input <список>       Входные файлы через запятую; флаг можно повторять;
                         допускаются позиционные аргументы
  --out-dir <каталог>    Каталог результатов (по умолчанию — текущий каталог);
                         алиас: --out
  --threads <N>          Число потоков CPU для задания (целое ≥ 1)
  --var <key=value>      Переменная пайплайна (можно повторять)
  --no-stop-on-error     Не останавливать пайплайн при ошибке
                         (stop_on_error=false)''',
  ),
  'transcribe': _CommandSpec(
    name: 'transcribe',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('lang', aliases: <String>['language']),
      _OptionSpec(
        'formats',
        repeatable: true,
        aliases: <String>['format', 'output-format'],
      ),
      _OptionSpec('translate', takesValue: false),
      _OptionSpec('model'),
      _OptionSpec('model-path'),
      _OptionSpec('threads'),
      _OptionSpec('out-dir', aliases: <String>['out']),
    ],
    summary: 'Транскрибация аудио/видео (POST /api/v1/jobs/transcribe).',
    usage:
        'omniforge-cli transcribe --input <аудио|видео> '
        '[--model small|medium] [--lang auto|ru|en|...] '
        '[--formats txt,md,srt,vtt] [--threads N] [--translate] '
        '[--out-dir <каталог>] [--json]',
    details: '''
  --input <файл>         Аудио- или видеофайл (обязателен)
  --model <small|medium> Модель Whisper (имя модели из models/whisper)
  --model-path <файл>    Явный файл модели Whisper (альтернатива --model)
  --lang <код>           Язык: auto (по умолчанию), ru, en, ...
  --formats <список>     txt, md, srt, vtt через запятую (по умолчанию txt,srt);
                         алиасы: --format, --output-format
  --threads <N>          Потоков CPU (целое ≥ 1)
  --translate            Перевести на английский (translate=true)
  --out-dir <каталог>    Каталог результатов; алиас: --out''',
  ),
  'diff': _CommandSpec(
    name: 'diff',
    options: <_OptionSpec>[
      _OptionSpec('original'),
      _OptionSpec('modified'),
      _OptionSpec('out-dir', aliases: <String>['out']),
      _OptionSpec('mode'),
    ],
    summary:
        'Сравнение двух документов (POST /api/v1/jobs/diff); '
        'поддерживаются пары PDF→PDF и XLSX→XLSX.',
    usage:
        'omniforge-cli diff --original <файл> --modified <файл> '
        '[--mode text|visual|both] [--out-dir <каталог>] [--json]',
    details: '''
  --original <файл>      Исходный документ (обязателен)
  --modified <файл>      Изменённый документ (обязателен)
  --mode <режим>         text | visual | both
  --out-dir <каталог>    Каталог результатов; алиас: --out''',
  ),
  'redact': _CommandSpec(
    name: 'redact',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('rules', repeatable: true),
      _OptionSpec('out-dir', aliases: <String>['out']),
    ],
    summary:
        'Санитизация персональных данных (PII) в PDF '
        '(POST /api/v1/jobs/redact).',
    usage:
        'omniforge-cli redact --input <pdf> [--rules <список>] '
        '[--out-dir <каталог>] [--json]',
    details: '''
  --input <pdf>          Исходный PDF-файл (обязателен)
  --rules <список>       Правила через запятую: redact_inn (inn), snils,
                         passport, email, phone, card, ogrn, account;
                         по умолчанию включены все правила
  --out-dir <каталог>    Каталог результатов; алиас: --out''',
  ),
  'mail-merge': _CommandSpec(
    name: 'mail-merge',
    options: <_OptionSpec>[
      _OptionSpec('template'),
      _OptionSpec('data'),
      _OptionSpec('out-dir', aliases: <String>['out']),
      _OptionSpec('name-template'),
      _OptionSpec('sheet'),
    ],
    summary:
        'Пакетная генерация документов по шаблону и таблице данных '
        '(POST /api/v1/jobs/mail-merge).',
    usage:
        'omniforge-cli mail-merge --template <docx> --data <xlsx> '
        '[--out-dir <каталог>] [--name-template <шаблон>] '
        '[--sheet <лист>] [--json]',
    details: '''
  --template <файл>         Шаблон DOCX (обязателен)
  --data <файл>             Таблица данных XLSX (обязателен)
  --out-dir <каталог>       Каталог результатов; алиас: --out
  --name-template <шаблон>  Маска имени файла (file_name_template)
  --sheet <лист>            Имя листа таблицы данных (sheet_name)''',
  ),
  'verify-signature': _CommandSpec(
    name: 'verify-signature',
    options: <_OptionSpec>[
      _OptionSpec('input'),
      _OptionSpec('signature', aliases: <String>['sig']),
      _OptionSpec('apply-stamp', takesValue: false),
      _OptionSpec('stamp-out'),
      _OptionSpec('out-dir', aliases: <String>['out']),
    ],
    summary:
        'Проверка электронной подписи '
        '(POST /api/v1/jobs/verify-signature). Синхронный ответ 200 или '
        'задание 202 при штампе (apply_stamp).',
    usage:
        'omniforge-cli verify-signature --input <pdf|p7s|sig> '
        '[--signature <файл>] [--apply-stamp | --stamp-out <путь>] '
        '[--out-dir <каталог>] [--json]',
    details: '''
  --input <файл>            PDF с встроенной подписью или .p7s/.sig
                            (обязателен)
  --signature, --sig <файл> Файл откреплённой подписи
                            (detached_signature_path)
  --apply-stamp             Проставить штамп ЭП (apply_stamp=true; для PDF,
                            вернёт задание 202)
  --stamp-out <путь>        Включить штамп и указать желаемый путь/каталог:
                            для файла используется его родительский каталог
  --out-dir <каталог>       Каталог результата штампа; алиас: --out''',
  ),
};
