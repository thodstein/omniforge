import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'office_models.dart';

/// Sidecar-движок Pandoc (`pandoc.exe`) — конвертация разметки и документов
/// без PDF-движков TeX (PDF через Pandoc запрещён: используйте LibreOffice).
class PandocEngine implements DocumentConvertEngine {
  PandocEngine({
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

  static const Map<String, String> _inputFormats = <String, String>{
    'md': 'markdown',
    'markdown': 'markdown',
    'mdown': 'markdown',
    'mkd': 'markdown',
    'mkdn': 'markdown',
    'markdown_mmd': 'markdown_mmd',
    'markdown_phpextra': 'markdown_phpextra',
    'markdown_strict': 'markdown_strict',
    'commonmark': 'commonmark',
    'commonmark_x': 'commonmark_x',
    'gfm': 'gfm',
    'htm': 'html',
    'html': 'html',
    'xhtml': 'html',
    'docx': 'docx',
    'odt': 'odt',
    'epub': 'epub',
    'fb2': 'fb2',
    'rtf': 'rtf',
    'tex': 'latex',
    'latex': 'latex',
    'rst': 'rst',
    'org': 'org',
    'mediawiki': 'mediawiki',
    'wiki': 'mediawiki',
    'json': 'json',
    'csljson': 'csljson',
    'csv': 'csv',
    'tsv': 'tsv',
    'txt': 'markdown',
    'text': 'markdown',
    'ipynb': 'ipynb',
    'docbook': 'docbook',
    'man': 'man',
    'textile': 'textile',
    'typst': 'typst',
    'asciidoc': 'asciidoc',
    'pptx': 'pptx',
    'xlsx': 'xlsx',
  };

  static const Map<String, String> _outputFormats = <String, String>{
    // Целевой .md пишем в GitHub Flavored Markdown: pipe-таблицы, task lists
    // и предсказуемая разметка для дальнейшей обработки/просмотра.
    'md': 'gfm',
    'markdown': 'markdown',
    'mdown': 'gfm',
    'mkd': 'gfm',
    'markdown_mmd': 'markdown_mmd',
    'markdown_phpextra': 'markdown_phpextra',
    'markdown_strict': 'markdown_strict',
    'commonmark': 'commonmark',
    'commonmark_x': 'commonmark_x',
    'gfm': 'gfm',
    'htm': 'html',
    'html': 'html',
    'html4': 'html4',
    'html5': 'html5',
    'docx': 'docx',
    'odt': 'odt',
    'epub': 'epub',
    'epub2': 'epub2',
    'epub3': 'epub3',
    'fb2': 'fb2',
    'rtf': 'rtf',
    'tex': 'latex',
    'latex': 'latex',
    'beamer': 'beamer',
    'rst': 'rst',
    'org': 'org',
    'mediawiki': 'mediawiki',
    'json': 'json',
    'txt': 'plain',
    'text': 'plain',
    'plain': 'plain',
    'pptx': 'pptx',
    'asciidoc': 'asciidoc',
    'docbook': 'docbook',
    'man': 'man',
    'textile': 'textile',
    'typst': 'typst',
    'context': 'context',
    'opml': 'opml',
    'icml': 'icml',
    'tei': 'tei',
  };

  static const Set<String> _standaloneWriterFormats = <String>{
    'html',
    'html4',
    'html5',
    'latex',
    'beamer',
    'context',
    'rtf',
    'odt',
    'opendocument',
    'docx',
    'epub',
    'epub2',
    'epub3',
    'fb2',
    'docbook',
    'docbook4',
    'docbook5',
    'tei',
    'rst',
    'org',
    'mediawiki',
  };

  static final List<String> _supportedInputExtensions =
      List<String>.unmodifiable(_inputFormats.keys);
  static final List<String> _supportedTargetFormats = List<String>.unmodifiable(
    _outputFormats.keys,
  );

  @override
  String get id => 'pandoc';

  @override
  String get displayName => 'Pandoc';

  @override
  EngineKind get kind => EngineKind.office;

  bool get _isAndroid => isAndroidOverride ?? Platform.isAndroid;
  bool get _isWindows => isWindowsOverride ?? Platform.isWindows;

  Map<String, String> get _environment => environment ?? Platform.environment;

  String get _executableName => _isWindows ? 'pandoc.exe' : 'pandoc';

  String? get executable {
    if (_isAndroid) return null;
    return resolveSidecarExecutable(
      paths: paths,
      relativePaths: const <String>['pandoc.exe', 'pandoc'],
      baseName: 'pandoc',
      environment: _environment,
      isWindows: _isWindows,
      searchPath: searchPath,
    );
  }

  @override
  bool get isInstalled => !_isAndroid && executable != null;

  @override
  List<String> get supportedInputExtensions => _supportedInputExtensions;

  @override
  List<String> get supportedTargetFormats => _supportedTargetFormats;

  /// Канонический формат-читатель Pandoc для расширения/алиаса.
  static String? resolveReader(String formatOrExtension) =>
      _inputFormats[normalizeOfficeFormat(formatOrExtension)];

  /// Канонический формат-писатель Pandoc для расширения/алиаса.
  static String? resolveWriter(String formatOrExtension) =>
      _outputFormats[normalizeOfficeFormat(formatOrExtension)];

  @override
  bool supportsTarget(String targetFormat) {
    final normalized = normalizeOfficeFormat(targetFormat);
    return normalized != 'pdf' && _outputFormats.containsKey(normalized);
  }

  /// Строит аргументы `pandoc <in> -f <from> -t <to> [--standalone] -o <out>`.
  static List<String> buildArguments({
    required String sourcePath,
    required String targetPath,
    required String readerFormat,
    required String writerFormat,
    bool standalone = false,
  }) {
    return <String>[
      sourcePath,
      '-f',
      readerFormat,
      '-t',
      writerFormat,
      if (standalone) '--standalone',
      '-o',
      targetPath,
    ];
  }

  static bool isStandaloneWriter(String writerFormat) =>
      _standaloneWriterFormats.contains(writerFormat);

  @override
  Future<EngineHealth> probe() async {
    if (_isAndroid) {
      return EngineHealth.unavailable(
        id,
        message: 'Pandoc недоступен на Android: sidecar-движок доступен только на Windows.',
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
          arguments: const <String>['--version'],
          timeout: const Duration(seconds: 15),
          maxOutputBytes: 512 * 1024,
        ),
      );
      final combined = '${result.stdout}\n${result.stderr}';
      final match = RegExp(
        r'pandoc\s+([\d.]+)',
        caseSensitive: false,
      ).firstMatch(combined);
      final version = match?.group(1)?.trim();
      if (result.exitCode != 0 || version == null) {
        final tail = outputTail(combined);
        return EngineHealth.unavailable(
          id,
          message:
              'Проверка pandoc --version не удалась (код ${result.exitCode})'
              '${tail.isEmpty ? '' : ': $tail'}.',
          path: exe,
        );
      }
      return EngineHealth(
        engineId: id,
        available: true,
        version: version,
        path: exe,
        message: 'готов',
        details: <String, Object?>{'executable': exe},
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
    final normalizedTarget = normalizeOfficeFormat(targetFormat);
    if (normalizedTarget.isEmpty) {
      throw const EngineException('Не указан целевой формат для Pandoc.');
    }
    if (normalizedTarget == 'pdf') {
      throw const EngineException(
        'PDF через Pandoc требует XeLaTeX — используйте LibreOffice.',
      );
    }
    final writer = resolveWriter(normalizedTarget);
    if (writer == null) {
      throw EngineException(
        'Pandoc не поддерживает целевой формат «$targetFormat».',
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
    final reader = resolveReader(normalizedSource);
    if (reader == null) {
      throw EngineException(
        'Pandoc не поддерживает исходный формат «$normalizedSource».',
      );
    }
    if ((inputFilter?.trim().isNotEmpty ?? false) ||
        (outputFilter?.trim().isNotEmpty ?? false)) {
      throw const EngineException(
        'Pandoc не поддерживает inputFilter/outputFilter.',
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
        'Pandoc недоступен на Android: sidecar-движок доступен только на Windows.',
      );
    }
    final exe = executable;
    if (exe == null) {
      throw EngineNotFoundException(
        id,
        path: p.join(paths.enginesDir.path, _executableName),
      );
    }

    onProgress?.call(0.02, 'Подготовка Pandoc');
    final root = tempRoot ?? Directory.systemTemp;
    await root.create(recursive: true);
    Directory? work;
    try {
      work = await root.createTemp('omniforge_pandoc_');
      final staged = File(
        p.join(
          work.path,
          'output.${normalizedTarget == 'text' ? 'txt' : normalizedTarget}',
        ),
      );
      final arguments = buildArguments(
        sourcePath: source.path,
        targetPath: staged.path,
        readerFormat: reader,
        writerFormat: writer,
        standalone: isStandaloneWriter(writer),
      );
      onProgress?.call(0.1, 'Конвертация Pandoc');
      final result = await runner.run(
        ProcessRequest(
          executable: exe,
          arguments: arguments,
          workingDirectory: work.path,
          timeout: defaultTimeout,
          maxOutputBytes: 4 * 1024 * 1024,
        ),
        cancel: cancel,
      );
      if (result.exitCode != 0) {
        final tail = outputTail(
          result.stderr.isNotEmpty ? result.stderr : result.stdout,
        );
        throw EngineException(
          'Pandoc завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      onProgress?.call(0.85, 'Проверка результата');
      if (!await staged.exists() || await staged.length() == 0) {
        throw const EngineException(
          'Pandoc завершился без ошибки, но файл результата не создан или пуст.',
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
    AppLogger.debug('office', 'Адаптер Pandoc освобождён');
  }
}
