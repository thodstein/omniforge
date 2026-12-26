import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'office_models.dart';

/// Sidecar-движок DjVuLibre (`ddjvu.exe`): DjVu → PDF/TIFF.
///
/// `ddjvu --help` печатает баннер `DjVu decompression utility` и возвращает
/// код 1 — это штатное поведение, поэтому `probe()` допускает ненулевой код
/// при наличии баннера.
class DjvuEngine implements DocumentConvertEngine {
  DjvuEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.defaultTimeout = const Duration(seconds: 120),
    this.environment,
    this.isAndroidOverride,
    this.isWindowsOverride,
    this.searchPath = true,
    this.tempRoot,
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration defaultTimeout;
  final Map<String, String>? environment;
  final bool? isAndroidOverride;
  final bool? isWindowsOverride;
  final bool searchPath;
  final Directory? tempRoot;

  static const String fixedVersion = '3.5.29';
  static const List<String> _inputExtensions = <String>['djvu', 'djv'];
  static const List<String> _targetFormats = <String>['pdf', 'tiff'];

  static const Map<String, String> _targetAliases = <String, String>{
    'pdf': 'pdf',
    'tiff': 'tiff',
    'tif': 'tiff',
  };

  @override
  String get id => 'djvulibre';

  @override
  String get displayName => 'DjVuLibre (ddjvu)';

  @override
  EngineKind get kind => EngineKind.office;

  bool get _isAndroid => isAndroidOverride ?? Platform.isAndroid;
  bool get _isWindows => isWindowsOverride ?? Platform.isWindows;

  Map<String, String> get _environment => environment ?? Platform.environment;

  String get _executableName => _isWindows ? 'ddjvu.exe' : 'ddjvu';

  String? get executable {
    if (_isAndroid) return null;
    return resolveSidecarExecutable(
      paths: paths,
      relativePaths: const <String>['ddjvu.exe', 'ddjvu'],
      baseName: 'ddjvu',
      environment: _environment,
      isWindows: _isWindows,
      searchPath: searchPath,
    );
  }

  @override
  bool get isInstalled => !_isAndroid && executable != null;

  @override
  List<String> get supportedInputExtensions => _inputExtensions;

  @override
  List<String> get supportedTargetFormats => _targetFormats;

  @override
  bool supportsTarget(String targetFormat) =>
      _targetAliases.containsKey(normalizeOfficeFormat(targetFormat));

  /// Нормализует цель (`tif` → `tiff`) или возвращает `null`.
  static String? resolveTargetFormat(String formatOrExtension) =>
      _targetAliases[normalizeOfficeFormat(formatOrExtension)];

  /// Строит аргументы `ddjvu -format=<pdf|tiff> <in> <out>`.
  static List<String> buildArguments({
    required String sourcePath,
    required String targetPath,
    required String targetFormat,
  }) {
    final normalized = resolveTargetFormat(targetFormat);
    if (normalized == null) {
      throw EngineException(
        'DjVuLibre поддерживает только целевые форматы pdf и tiff '
        '(получено «$targetFormat»).',
      );
    }
    return <String>['-format=$normalized', sourcePath, targetPath];
  }

  @override
  Future<EngineHealth> probe() async {
    if (_isAndroid) {
      return EngineHealth.unavailable(
        id,
        message: 'DjVuLibre (ddjvu) недоступен на Android: sidecar-движок доступен только на Windows.',
      );
    }
    final exe = executable;
    if (exe == null) {
      return EngineHealth.unavailable(
        id,
        message:
            '$_executableName не найден в ${paths.enginesDir.path} и PATH (запустите scripts/fetch_engines.ps1).',
        path: p.join(paths.enginesDir.path, _executableName),
      );
    }
    try {
      final result = await runner.run(
        ProcessRequest(
          executable: exe,
          arguments: const <String>['--help'],
          timeout: const Duration(seconds: 15),
          maxOutputBytes: 512 * 1024,
        ),
      );
      final combined = '${result.stdout}\n${result.stderr}';
      final banner = combined.toLowerCase().contains(
        'djvu decompression utility',
      );
      if (!banner) {
        final tail = outputTail(combined);
        return EngineHealth.unavailable(
          id,
          message:
              'ddjvu --help не вывел баннер DjVu decompression utility '
              '(код ${result.exitCode})${tail.isEmpty ? '' : ': $tail'}.',
          path: exe,
        );
      }
      final match = RegExp(
        r'DjVuLibre[\s\-]+v?([\d.]+)',
        caseSensitive: false,
      ).firstMatch(combined);
      final version = match?.group(1)?.trim();
      return EngineHealth(
        engineId: id,
        available: true,
        version: version == null || version.isEmpty ? fixedVersion : version,
        path: exe,
        message: 'готов',
        details: <String, Object?>{
          'executable': exe,
          'help_exit_code': result.exitCode,
        },
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(id, message: error.message, path: exe);
    }
  }

  @override
  Future<File> convert(
    File source,
    File target, {
    required String targetFormat,
    String? sourceFormat,
    String? inputFilter,
    String? outputFilter,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final normalizedTarget = resolveTargetFormat(targetFormat);
    if (normalizedTarget == null) {
      throw EngineException(
        'DjVuLibre поддерживает только целевые форматы pdf и tiff '
        '(получено «$targetFormat»).',
      );
    }
    final normalizedSource = normalizeOfficeFormat(
      sourceFormat ?? extensionOfPath(source.path),
    );
    if (normalizedSource.isEmpty) {
      throw EngineException(
        'Не удалось определить формат исходного файла «${source.path}»; '
        'укажите sourceFormat.',
      );
    }
    if (!_inputExtensions.contains(normalizedSource)) {
      throw EngineException(
        'DjVuLibre поддерживает только входные файлы DjVu (.djvu/.djv), '
        'получено «$normalizedSource».',
      );
    }
    if ((inputFilter?.trim().isNotEmpty ?? false) ||
        (outputFilter?.trim().isNotEmpty ?? false)) {
      throw const EngineException(
        'DjVuLibre не поддерживает inputFilter/outputFilter.',
      );
    }
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    if (officePathsEqual(source.path, target.path, isWindows: _isWindows)) {
      throw EngineException(
        'Целевой файл совпадает с исходным (перезапись запрещена): ${source.path}',
      );
    }
    cancel?.throwIfCancelled();
    if (_isAndroid) {
      throw const EngineException(
        'DjVuLibre (ddjvu) недоступен на Android: sidecar-движок доступен только на Windows.',
      );
    }
    final exe = executable;
    if (exe == null) {
      throw EngineNotFoundException(
        id,
        path: p.join(paths.enginesDir.path, _executableName),
      );
    }

    onProgress?.call(0.02, 'Подготовка ddjvu');
    final root = tempRoot ?? Directory.systemTemp;
    await root.create(recursive: true);
    Directory? work;
    try {
      work = await root.createTemp('omniforge_djvu_');
      final staged = File(p.join(work.path, 'output.$normalizedTarget'));
      final arguments = buildArguments(
        sourcePath: source.path,
        targetPath: staged.path,
        targetFormat: normalizedTarget,
      );
      onProgress?.call(0.1, 'Конвертация DjVu');
      final result = await runner.run(
        ProcessRequest(
          executable: exe,
          arguments: arguments,
          workingDirectory: work.path,
          timeout: defaultTimeout,
          maxOutputBytes: 2 * 1024 * 1024,
        ),
        cancel: cancel,
      );
      if (result.exitCode != 0) {
        final tail = outputTail(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'ddjvu завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      onProgress?.call(0.85, 'Проверка результата');
      if (!await staged.exists() || await staged.length() == 0) {
        throw const EngineException(
          'ddjvu завершился без ошибки, но файл результата не создан или пуст.',
        );
      }
      onProgress?.call(0.95, 'Сохранение результата');
      final committed = await commitOfficeOutput(staged, target);
      onProgress?.call(1, 'Готово');
      return committed;
    } finally {
      if (work != null) await removeOfficeTempDir(work);
    }
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) {
    return executeConvertRequest(
      engine: this,
      request: request,
      cancel: cancel,
      onProgress: onProgress,
    );
  }

  @override
  Future<void> dispose() async {
    AppLogger.debug('office', 'Адаптер DjVuLibre освобождён');
  }
}
