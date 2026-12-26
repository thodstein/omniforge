import 'dart:io';

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import 'sidecar_paths.dart';

/// Описание CLI-движка (sidecar-бинарника в `engines/`).
class SidecarCliSpec {
  const SidecarCliSpec({
    required this.id,
    required this.displayName,
    required this.kind,
    required this.executableName,
    required this.versionArguments,
    this.versionPattern,
    this.optional = false,
    this.helpArguments = const <String>['--help'],
    this.allowNonZeroExit = false,
    this.fixedVersion,
  });

  final String id;
  final String displayName;
  final EngineKind kind;
  final String executableName;
  final List<String> versionArguments;

  /// RegExp с одной группой захвата — версией в выводе `versionArguments`.
  final String? versionPattern;
  final bool optional;
  final List<String> helpArguments;

  /// Для утилит, у которых проверочный вызов возвращает ненулевой код (например, `ddjvu --help` → 1).
  final bool allowNonZeroExit;

  /// Известная версия, если бинарник не умеет её печатать (ddjvu).
  final String? fixedVersion;
}

/// Универсальный адаптер для портативных CLI-движков (`mutool.exe`, `qpdf.exe`,
/// `ffmpeg.exe`, `magick.exe`, ...).
///
/// `probe()` реально запускает бинарник с аргументами версии и извлекает версию.
/// `execute()` запускает команду, переданную в `options['arguments']`, через
/// [ProcessRunner] с отменой, таймаутом и парсером прогресса.
class SidecarCliEngine implements ProcessingEngineAdapter {
  SidecarCliEngine({
    required this.spec,
    required this.paths,
    this.runner = const ProcessRunner(),
  });

  final SidecarCliSpec spec;
  final SidecarPaths paths;
  final ProcessRunner runner;

  @override
  String get id => spec.id;

  @override
  String get displayName => spec.displayName;

  @override
  EngineKind get kind => spec.kind;

  @override
  Future<EngineHealth> probe() async {
    final file = File(paths.executablePath(spec.executableName));
    if (!file.existsSync()) {
      return EngineHealth.unavailable(
        spec.id,
        message:
            'Бинарник ${spec.executableName} не найден в ${paths.enginesDir.path}',
        path: file.path,
      );
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: file.path,
          arguments: spec.versionArguments,
          timeout: const Duration(seconds: 15),
        ),
      );
      final output = '${result.stdout}\n${result.stderr}'.trim();
      String? version;
      final pattern = spec.versionPattern;
      if (pattern != null) {
        final match = RegExp(
          pattern,
          caseSensitive: false,
          multiLine: true,
        ).firstMatch(output);
        if (match != null && match.groupCount >= 1) {
          version = match.group(1)?.trim();
        }
      }
      if (result.exitCode != 0 && version == null && !spec.allowNonZeroExit) {
        return EngineHealth.unavailable(
          spec.id,
          message: 'Проверка версии завершилась с кодом ${result.exitCode}',
          path: file.path,
        );
      }
      final firstLine = output
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .firstWhere((line) => line.isNotEmpty, orElse: () => '');
      final resolvedVersion = (version ?? spec.fixedVersion ?? firstLine)
          .trim();
      return EngineHealth(
        engineId: spec.id,
        available: true,
        version: resolvedVersion.isEmpty ? null : resolvedVersion,
        path: file.path,
        message: 'готов',
        details: <String, Object?>{
          'first_line': firstLine,
          'executable': spec.executableName,
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(
        spec.id,
        message: error.message,
        path: file.path,
      );
    }
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    final file = File(paths.executablePath(spec.executableName));
    if (!file.existsSync()) {
      cancel.throwIfCancelled();
      throw EngineNotFoundException(spec.id, path: file.path);
    }
    final rawArgs = request.options['arguments'];
    if (rawArgs is! List || rawArgs.isEmpty) {
      throw EngineException(
        'Для операции «${request.operation}» движка ${spec.id} не переданы аргументы (options["arguments"]).',
      );
    }
    final arguments = rawArgs
        .map((item) => item.toString())
        .toList(growable: false);
    final parsers = <ProgressParser>[
      if (request.progressParser != null) request.progressParser!,
      if (request.options['progressParser'] is ProgressParser)
        request.options['progressParser']! as ProgressParser,
    ];

    final execution = await runner.start(
      ProcessRequest(
        executable: file.path,
        arguments: arguments,
        workingDirectory: request.outputDir,
        timeout: request.timeout,
        progressParser: parsers.isEmpty
            ? null
            : (line) {
                for (final parser in parsers) {
                  final value = parser(line);
                  if (value != null) return value;
                }
                return null;
              },
        onLine: request.onOutput,
      ),
      cancel: cancel,
    );

    final progressSub = onProgress == null
        ? null
        : execution.progress.listen((percent) {
            onProgress(
              EngineProgress(percent: percent, stage: request.operation),
            );
          });

    try {
      final result = await execution.result;
      if (!result.success) {
        final tail = _tail(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'Движок «${spec.displayName}» завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      return EngineResult(
        exitCode: result.exitCode,
        stdout: result.stdout,
        stderr: result.stderr,
        metrics: <String, Object?>{
          'duration_ms': result.duration.inMilliseconds,
        },
        metadata: <String, Object?>{
          'engine': spec.id,
          'operation': request.operation,
        },
      );
    } finally {
      await progressSub?.cancel();
    }
  }

  String _tail(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) return '';
    return lines.sublist(lines.length > 3 ? lines.length - 3 : 0).join(' | ');
  }

  @override
  Future<void> dispose() async {
    AppLogger.debug('engines', 'Адаптер ${spec.id} освобождён');
  }
}
