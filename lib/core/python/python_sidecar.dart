import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;

import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../process/cancellation.dart';
import '../process/process_runner.dart';

/// Ошибка недоступности Python-сайдкара: не найден интерпретатор или скрипт
/// в `assets/python/`.
class PythonSidecarUnavailable implements Exception {
  const PythonSidecarUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

class _ExecutableCandidate {
  const _ExecutableCandidate(this.executable, this.prefixArgs);

  final String executable;
  final List<String> prefixArgs;
}

class _ResolvedExecutable {
  const _ResolvedExecutable(this.executable, this.prefixArgs);

  final String executable;
  final List<String> prefixArgs;
}

/// Мост к Python-сайдкарам из `assets/python/`.
///
/// Скрипты ищутся в каталоге репозитория (для разработки и тестов), рядом с
/// исполняемым файлом (`data/flutter_assets/assets/python/...`) и, в последнюю
/// очередь, извлекаются из ресурсов приложения через [rootBundle].
///
/// Обмен данными — JSON-файлами в [workDir] (UTF-8): входной и выходной файлы
/// имеют уникальные имена и удаляются после завершения вызова. Процесс
/// запускается через [ProcessRunner] (таймаут, отмена с убийством дерева
/// процессов, неблокирующее чтение stdout/stderr). На Windows принудительно
/// задаётся UTF-8 для ввода-вывода (`PYTHONIOENCODING`, `PYTHONUTF8`).
class PythonSidecar {
  PythonSidecar({
    ProcessRunner? runner,
    this.executableOverride,
    this.scriptsDirOverride,
    this.workingDirectory,
    this.probeTimeout = const Duration(seconds: 5),
  }) : _runner = runner ?? const ProcessRunner();

  final ProcessRunner _runner;

  /// Каталог скриптов сайдкаров в ресурсах и репозитории.
  static const String assetDir = 'assets/python';

  static const String _assetSubdir = 'python'; // assets/python

  /// Явный путь/имя интерпретатора (используется в тестах и при нестандартной
  /// установке). Если задан — другие кандидаты не перебираются.
  final String? executableOverride;

  /// Явный каталог со скриптами (для тестов). Проверяется первым.
  final Directory? scriptsDirOverride;

  /// Дополнительный каталог, от которого ищется `assets/python/`.
  final Directory? workingDirectory;

  /// Таймаут проверки доступности интерпретатора.
  final Duration probeTimeout;

  Future<bool>? _availability;
  bool _executableChecked = false;
  _ResolvedExecutable? _resolved;
  final Map<String, File> _scriptCache = <String, File>{};
  static int _sequence = 0;

  /// Доступен ли интерпретатор Python (результат кэшируется на экземпляр).
  Future<bool> isAvailable() => _availability ??= _detectAvailability();

  Future<bool> _detectAvailability() async {
    final resolved = await _resolveExecutable();
    return resolved != null;
  }

  Future<_ResolvedExecutable?> _resolveExecutable() async {
    if (_executableChecked) return _resolved;
    _executableChecked = true;
    final override = executableOverride?.trim();
    final candidates = <_ExecutableCandidate>[];
    if (override != null && override.isNotEmpty) {
      candidates.add(_ExecutableCandidate(override, const <String>[]));
    } else {
      final envExecutable = Platform.environment['OMNIFORGE_PYTHON']?.trim();
      if (envExecutable != null && envExecutable.isNotEmpty) {
        candidates.add(_ExecutableCandidate(envExecutable, const <String>[]));
      }
      candidates.addAll(const <_ExecutableCandidate>[
        _ExecutableCandidate('python', <String>[]), // assets/python
        _ExecutableCandidate('py', <String>['-3']),
        _ExecutableCandidate('python3', <String>[]), // assets/python
      ]);
    }
    for (final candidate in candidates) {
      if (await _probeCandidate(candidate)) {
        _resolved = _ResolvedExecutable(
          candidate.executable,
          candidate.prefixArgs,
        );
        return _resolved;
      }
    }
    return null;
  }

  Future<bool> _probeCandidate(_ExecutableCandidate candidate) async {
    try {
      final result = await _runner.run(
        ProcessRequest(
          executable: candidate.executable,
          arguments: <String>[...candidate.prefixArgs, '--version'],
          timeout: probeTimeout,
          maxOutputBytes: 64 * 1024,
        ),
      );
      return result.exitCode == 0;
    } on Object catch (error) {
      AppLogger.debug(
        'sidecar',
        'Кандидат «${candidate.executable}» недоступен: $error',
      );
      return false;
    }
  }

  /// Находит (или извлекает из ресурсов) скрипт `assets/python/<name>.py`.
  ///
  /// [name] может быть с расширением `.py` или без него. Бросает
  /// [ArgumentError] при недопустимом имени и [EngineException] с русским
  /// текстом, если скрипт не найден ни в одном из мест.
  Future<File> script(String name) async {
    final normalized = name.endsWith('.py')
        ? name.substring(0, name.length - 3)
        : name;
    if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(normalized)) {
      throw ArgumentError.value(
        name,
        'name',
        'Некорректное имя скрипта сайдкара.',
      );
    }
    final fileName = '$normalized.py';
    final cached = _scriptCache[fileName];
    if (cached != null && cached.existsSync()) return cached;

    final candidates = <File>[];
    final overrideDir = scriptsDirOverride;
    if (overrideDir != null) {
      candidates.add(File(p.join(overrideDir.path, fileName)));
    }
    final roots = <Directory>[Directory.current];
    final extraRoot = workingDirectory;
    if (extraRoot != null) roots.add(extraRoot);
    for (final root in roots) {
      _addProjectCandidates(candidates, root, fileName);
    }
    var exeDir = File(Platform.resolvedExecutable).parent;
    for (var depth = 0; depth < 5; depth++) {
      candidates.add(
        File(p.join(exeDir.path, 'assets', _assetSubdir, fileName)),
      );
      candidates.add(
        File(
          p.join(
            exeDir.path,
            'data',
            'flutter_assets',
            'assets',
            _assetSubdir,
            fileName,
          ),
        ),
      );
      candidates.add(
        File(
          p.join(
            exeDir.path,
            'flutter_assets',
            'assets',
            _assetSubdir,
            fileName,
          ),
        ),
      );
      final parent = exeDir.parent;
      if (parent.path == exeDir.path) break;
      exeDir = parent;
    }
    for (final file in candidates) {
      if (file.existsSync()) {
        final resolved = file.absolute;
        _scriptCache[fileName] = resolved;
        return resolved;
      }
    }
    final bundled = await _extractBundledScript(fileName);
    if (bundled != null) {
      _scriptCache[fileName] = bundled;
      return bundled;
    }
    throw EngineException(
      'Скрипт сайдкара assets/python/$fileName не найден. '
      'Проверьте установку приложения.',
    );
  }

  void _addProjectCandidates(
    List<File> candidates,
    Directory root,
    String fileName,
  ) {
    var current = root.absolute;
    for (var depth = 0; depth < 8; depth++) {
      candidates.add(
        File(p.join(current.path, 'assets', _assetSubdir, fileName)),
      );
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
  }

  Future<File?> _extractBundledScript(String fileName) async {
    try {
      final source = await rootBundle.loadString('assets/python/$fileName');
      final dir = Directory(
        p.join(Directory.systemTemp.path, 'omniforge_sidecar_scripts'),
      );
      await dir.create(recursive: true);
      final target = File(p.join(dir.path, fileName));
      final needsWrite =
          !await target.exists() || await target.readAsString() != source;
      if (needsWrite) {
        await target.writeAsString(source, encoding: utf8, flush: true);
      }
      return target.absolute;
    } on Object catch (error) {
      AppLogger.debug(
        'sidecar',
        'Ресурс assets/python/$fileName недоступен: $error',
      );
      return null;
    }
  }

  /// Запускает скрипт `assets/python/<scriptName>.py` с JSON-протоколом
  /// `--input <json> --output <json>` и возвращает разобранный JSON-объект.
  ///
  /// Бросает:
  /// * [PythonSidecarUnavailable] — нет интерпретатора;
  /// * [CancelledException] — отменено через [cancel];
  /// * [ProcessTimeoutException] — превышен [timeout];
  /// * [EngineException] — ненулевой код выхода, отсутствие/битый JSON-ответ
  ///   (с ограниченным хвостом stderr).
  Future<Map<String, dynamic>> runJson(
    String scriptName,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(seconds: 60),
    CancellationToken? cancel,
    required Directory workDir,
  }) async {
    cancel?.throwIfCancelled();
    final executable = await _resolveExecutable();
    if (executable == null) {
      throw const PythonSidecarUnavailable(
        'Сайдкар недоступен: не найден интерпретатор в PATH '
        '(установите Python 3 для assets/python и добавьте его в PATH).',
      );
    }
    final scriptFile = await script(scriptName);
    await workDir.create(recursive: true);
    final safeName = scriptName.endsWith('.py')
        ? scriptName.substring(0, scriptName.length - 3)
        : scriptName;
    final stamp = '${DateTime.now().microsecondsSinceEpoch}_${_sequence++}';
    final inputFile = File(
      p.join(workDir.path, '${safeName}_${stamp}_in.json'),
    );
    final outputFile = File(
      p.join(workDir.path, '${safeName}_${stamp}_out.json'),
    );
    try {
      await inputFile.writeAsString(
        jsonEncode(payload),
        encoding: utf8,
        flush: true,
      );
      final result = await _runner.run(
        ProcessRequest(
          executable: executable.executable,
          arguments: <String>[
            ...executable.prefixArgs,
            scriptFile.path,
            '--input',
            inputFile.path,
            '--output',
            outputFile.path,
          ],
          workingDirectory: workDir.path,
          environment: const <String, String>{
            'PYTHONIOENCODING': 'utf-8',
            'PYTHONUTF8': '1',
            'PYTHONUNBUFFERED': '1',
          },
          timeout: timeout,
          maxOutputBytes: 1024 * 1024,
        ),
        cancel: cancel,
      );
      cancel?.throwIfCancelled();
      if (!result.success) {
        final detail = _tailText(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'Скрипт сайдкара «$safeName» завершился с кодом ${result.exitCode}'
          '${detail.isEmpty ? '' : ': $detail'}.',
          exitCode: result.exitCode,
        );
      }
      if (!await outputFile.exists()) {
        final detail = _tailText(result.stderr);
        throw EngineException(
          'Скрипт сайдкара «$safeName» не записал JSON-ответ'
          '${detail.isEmpty ? '' : ': $detail'}.',
        );
      }
      final raw = await outputFile.readAsString(encoding: utf8);
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException catch (error) {
        throw EngineException(
          'Некорректный JSON-ответ сайдкара «$safeName»: ${error.message}.',
          cause: error,
        );
      }
      if (decoded is! Map) {
        throw EngineException('Сайдкар «$safeName» вернул не JSON-объект.');
      }
      return Map<String, dynamic>.from(decoded);
    } finally {
      await _deleteQuietly(inputFile);
      await _deleteQuietly(outputFile);
    }
  }

  static String _tailText(String text, {int maxChars = 1600}) {
    final trimmed = text.trim();
    if (trimmed.length <= maxChars) return trimmed;
    return '…${trimmed.substring(trimmed.length - maxChars)}';
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      AppLogger.debug(
        'sidecar',
        'Не удалось удалить временный файл ${file.path}: $error',
      );
    }
  }
}
