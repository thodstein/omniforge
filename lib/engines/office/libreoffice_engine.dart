import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'office_models.dart';

enum _OfficeCategory { text, calc, impress }

/// Таблицы фильтров LibreOffice для Writer/Calc/Impress.
///
/// Фильтры Writer/Calc взяты по мотивам ConvertX (`libreoffice.ts`): фильтр
/// `.wps` намеренно `null` (автоопределение), для цели `pdf` фильтры по
/// умолчанию не передаются — LibreOffice выбирает PDF-экспорт по типу
/// документа (для Impress при необходимости можно явно передать
/// `impress_pdf_Export`).
abstract final class LibreOfficeFilters {
  static const Map<String, String?> text = <String, String?>{
    '602': 'T602Document',
    'abw': 'AbiWord',
    'csv': 'Text',
    'doc': 'MS Word 97',
    'docm': 'MS Word 2007 XML VBA',
    'docx': 'MS Word 2007 XML',
    'dot': 'MS Word 97 Vorlage',
    'dotm': 'MS Word 2007 XML Template',
    'dotx': 'MS Word 2007 XML Template',
    'epub': 'EPUB',
    'fb2': 'Fictionbook 2',
    'fodt': 'OpenDocument Text Flat XML',
    'htm': 'HTML (StarWriter)',
    'html': 'HTML (StarWriter)',
    'hwp': 'writer_MIZI_Hwp_97',
    'lwp': 'LotusWordPro',
    'lrf': 'BroadBand eBook',
    'mcw': 'MacWrite',
    'mw': 'MacWrite',
    'mwd': 'Mariner_Write',
    'odt': 'writer8',
    'ott': 'writer8_template',
    'pages': 'Apple Pages',
    'psw': 'PocketWord File',
    'rtf': 'Rich Text Format',
    'sdw': 'StarOffice_Writer',
    'stw': 'writer_StarOffice_XML_Writer_Template',
    'sxw': 'StarOffice XML (Writer)',
    'tab': 'Text',
    'tsv': 'Text',
    'txt': 'Text',
    'wn': 'WriteNow',
    'wpd': 'WordPerfect',
    'wps': null,
    'wpt': 'MS Word 97 Vorlage',
    'wri': 'MS_Write',
    'xhtml': 'HTML (StarWriter)',
    'xml': 'OpenDocument Text Flat XML',
    'zabw': 'AbiWord',
  };

  static const Map<String, String?> calc = <String, String?>{
    'csv': 'Text - txt - csv (StarCalc)',
    'ods': 'calc8',
    'ots': 'calc8_template',
    'tsv': 'Text - txt - csv (StarCalc)',
    'xls': 'MS Excel 97',
    'xlsm': 'Calc MS Excel 2007 XML VBA',
    'xlsx': 'Calc MS Excel 2007 XML',
    'xlt': 'MS Excel 97 Vorlage',
    'xltm': 'Calc MS Excel 2007 XML Template',
  };

  static const Map<String, String?> impress = <String, String?>{
    'odp': 'impress8',
    'otp': 'impress8_template',
    'pot': 'MS PowerPoint 97',
    'potx': 'Impress MS PowerPoint 2007 XML Template',
    'pps': 'MS PowerPoint 97',
    'ppsx': 'Impress MS PowerPoint 2007 XML',
    'ppt': 'MS PowerPoint 97',
    'pptm': 'Impress MS PowerPoint 2007 XML VBA',
    'pptx': 'Impress MS PowerPoint 2007 XML',
  };

  /// Имя PDF-фильтра Impress для явного `outputFilter`.
  static const String impressPdfExport = 'impress_pdf_Export';
}

/// Sidecar-движок LibreOffice (`soffice.exe`, headless-конвертация документов).
///
/// Доступен только на Windows: ищет `soffice.exe` в
/// `engines/LibreOfficePortable/program/`, `engines/`, переменной
/// `OMNIFORGE_SOFFICE` и `PATH`. Каждый запуск использует изолированный
/// `-env:UserInstallation` и временный каталог, который удаляется в `finally`.
class LibreOfficeEngine implements DocumentConvertEngine {
  LibreOfficeEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.defaultTimeout = const Duration(seconds: 120),
    this.environment,
    this.isWindowsOverride,
    this.searchPath = true,
    this.tempRoot,
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration defaultTimeout;

  /// Переопределение окружения (например, `PATH`/`OMNIFORGE_SOFFICE`) в тестах.
  final Map<String, String>? environment;

  /// Переопределение проверки ОС в тестах.
  final bool? isWindowsOverride;
  final bool searchPath;

  /// Каталог для временных рабочих каталогов (по умолчанию системный temp).
  final Directory? tempRoot;

  static const List<String> textInputFormats = <String>[
    '602',
    'abw',
    'cwk',
    'doc',
    'docm',
    'docx',
    'dot',
    'dotm',
    'dotx',
    'epub',
    'fb2',
    'fodt',
    'htm',
    'html',
    'hwp',
    'lwp',
    'lrf',
    'mcw',
    'mw',
    'mwd',
    'odt',
    'ott',
    'pages',
    'psw',
    'rtf',
    'sdw',
    'stw',
    'sxw',
    'tab',
    'txt',
    'wn',
    'wpd',
    'wps',
    'wpt',
    'wri',
    'xhtml',
    'xml',
    'zabw',
  ];

  static const List<String> textOutputFormats = <String>[
    'doc',
    'docm',
    'docx',
    'dot',
    'dotm',
    'dotx',
    'epub',
    'fodt',
    'htm',
    'html',
    'odt',
    'ott',
    'pdf',
    'rtf',
    'tab',
    'txt',
    'wps',
    'wpt',
    'xhtml',
    'xml',
  ];

  static const List<String> calcInputFormats = <String>[
    'csv',
    'ods',
    'tsv',
    'xls',
    'xlsm',
    'xlsx',
  ];

  static const List<String> calcOutputFormats = <String>[
    'csv',
    'ods',
    'ots',
    'pdf',
    'tsv',
    'xls',
    'xlsm',
    'xlsx',
    'xlt',
    'xltm',
  ];

  static const List<String> impressInputFormats = <String>[
    'odp',
    'otp',
    'pot',
    'potx',
    'pps',
    'ppsx',
    'ppt',
    'pptm',
    'pptx',
  ];

  static const List<String> impressOutputFormats = <String>[
    'odp',
    'otp',
    'pdf',
    'pot',
    'potx',
    'pps',
    'ppsx',
    'ppt',
    'pptm',
    'pptx',
  ];

  static final List<String> _supportedInputExtensions = _unique(<String>[
    ...textInputFormats,
    ...calcInputFormats,
    ...impressInputFormats,
  ]);

  static final List<String> _supportedTargetFormats = _unique(<String>[
    ...textOutputFormats,
    ...calcOutputFormats,
    ...impressOutputFormats,
  ]);

  static List<String> _unique(List<String> values) =>
      List<String>.unmodifiable(values.toSet().toList(growable: false));

  @override
  String get id => 'libreoffice';

  @override
  String get displayName => 'LibreOffice';

  @override
  EngineKind get kind => EngineKind.office;

  bool get _isWindows => isWindowsOverride ?? Platform.isWindows;

  Map<String, String> get _environment => environment ?? Platform.environment;

  String? get executable {
    if (!_isWindows) return null;
    return resolveSidecarExecutable(
      paths: paths,
      relativePaths: <String>[
        p.join('LibreOfficePortable', 'program', 'soffice.exe'),
        'soffice.exe',
      ],
      baseName: 'soffice',
      environment: _environment,
      isWindows: true,
      executableEnvironmentVariable: 'OMNIFORGE_SOFFICE',
      searchPath: searchPath,
    );
  }

  @override
  bool get isInstalled => _isWindows && executable != null;

  @override
  List<String> get supportedInputExtensions => _supportedInputExtensions;

  @override
  List<String> get supportedTargetFormats => _supportedTargetFormats;

  @override
  bool supportsTarget(String targetFormat) =>
      _supportedTargetFormats.contains(normalizeOfficeFormat(targetFormat));

  static bool _isTextInput(String ext) => textInputFormats.contains(ext);
  static bool _isTextOutput(String ext) => textOutputFormats.contains(ext);
  static bool _isCalcInput(String ext) => calcInputFormats.contains(ext);
  static bool _isCalcOutput(String ext) => calcOutputFormats.contains(ext);
  static bool _isImpressInput(String ext) => impressInputFormats.contains(ext);
  static bool _isImpressOutput(String ext) =>
      impressOutputFormats.contains(ext);

  static _OfficeCategory? _sourceCategory(String ext) {
    if (_isTextInput(ext)) return _OfficeCategory.text;
    if (_isCalcInput(ext)) return _OfficeCategory.calc;
    if (_isImpressInput(ext)) return _OfficeCategory.impress;
    return null;
  }

  static _OfficeCategory? _targetCategory(String ext) {
    if (ext == 'pdf') return null;
    if (_isTextOutput(ext)) return _OfficeCategory.text;
    if (_isCalcOutput(ext)) return _OfficeCategory.calc;
    if (_isImpressOutput(ext)) return _OfficeCategory.impress;
    return null;
  }

  /// Определяет фильтры импорта/экспорта для пары форматов.
  ///
  /// Для цели `pdf` фильтры по умолчанию не передаются (если не заданы явно).
  /// Для `.wps` значение фильтра `null` означает автоопределение.
  static OfficeFilterPair resolveFilters(
    String? sourceFormat,
    String targetFormat, {
    String? inputFilter,
    String? outputFilter,
  }) {
    final source = normalizeOfficeFormat(sourceFormat ?? '');
    final target = normalizeOfficeFormat(targetFormat);
    String? inferredInput;
    String? inferredOutput;
    if (target.isNotEmpty && target != 'pdf') {
      final sourceCategory = _sourceCategory(source);
      final targetCategory = _targetCategory(target);
      if (sourceCategory != null && sourceCategory == targetCategory) {
        switch (sourceCategory) {
          case _OfficeCategory.text:
            inferredInput = LibreOfficeFilters.text[source];
            inferredOutput = LibreOfficeFilters.text[target];
          case _OfficeCategory.calc:
            inferredInput = LibreOfficeFilters.calc[source];
            inferredOutput = LibreOfficeFilters.calc[target];
          case _OfficeCategory.impress:
            inferredInput = LibreOfficeFilters.impress[source];
            inferredOutput = LibreOfficeFilters.impress[target];
        }
      }
    }
    final explicitInput = inputFilter?.trim();
    final explicitOutput = outputFilter?.trim();
    return OfficeFilterPair(
      input: explicitInput != null && explicitInput.isNotEmpty
          ? explicitInput
          : inferredInput,
      output: explicitOutput != null && explicitOutput.isNotEmpty
          ? explicitOutput
          : inferredOutput,
    );
  }

  /// Строит список аргументов `soffice` для headless-конвертации.
  static List<String> buildArguments({
    required String sourcePath,
    required String targetFormat,
    required String outDir,
    required String profileUri,
    String? sourceFormat,
    String? inputFilter,
    String? outputFilter,
  }) {
    final format = normalizeOfficeFormat(targetFormat);
    final pair = resolveFilters(
      sourceFormat ?? extensionOfPath(sourcePath),
      format,
      inputFilter: inputFilter,
      outputFilter: outputFilter,
    );
    return <String>[
      '--headless',
      '--norestore',
      '--nolockcheck',
      '--nodefault',
      '--nofirststartwizard',
      '-env:UserInstallation=$profileUri',
      if (pair.input != null && pair.input!.isNotEmpty)
        '--infilter=${pair.input}',
      '--convert-to',
      pair.output != null && pair.output!.isNotEmpty
          ? '$format:${pair.output}'
          : format,
      '--outdir',
      outDir,
      sourcePath,
    ];
  }

  @override
  Future<EngineHealth> probe() async {
    if (!_isWindows) {
      return EngineHealth.unavailable(
        id,
        message: 'LibreOffice доступен только на Windows x64.',
      );
    }
    final exe = executable;
    if (exe == null) {
      return EngineHealth.unavailable(
        id,
        message: 'soffice.exe не найден (проверьте engines/LibreOfficePortable/program/soffice.exe или OMNIFORGE_SOFFICE).',
        path: p.join(
          paths.enginesDir.path,
          'LibreOfficePortable',
          'program',
          'soffice.exe',
        ),
      );
    }
    // На Windows `soffice.exe` — GUI-приложение: без `--headless` вызов
    // `--version` может открыть окно и не завершиться, а stdout не наследуется.
    // Соседний консольный `soffice.com` (если есть) отдаёт версию в stdout;
    // изолированный профиль исключает блокировку уже запущенным офисом.
    final probeExe = _consoleProbeExecutable(exe);
    Directory? probeProfile;
    try {
      probeProfile = await Directory.systemTemp.createTemp(
        'omniforge_soffice_probe_',
      );
      final profileUri = Uri.directory(probeProfile.path).toString();
      final result = await runner.run(
        ProcessRequest(
          executable: probeExe,
          arguments: <String>[
            '--headless',
            '--norestore',
            '--nolockcheck',
            '--nofirststartwizard',
            '-env:UserInstallation=$profileUri',
            '--version',
          ],
          timeout: const Duration(seconds: 20),
          maxOutputBytes: 256 * 1024,
        ),
      );
      final combined = '${result.stdout}\n${result.stderr}';
      final match = RegExp(
        r'LibreOffice\s+([\w.\-]+)',
        caseSensitive: false,
      ).firstMatch(combined);
      final version = match?.group(1)?.trim();
      if (version == null) {
        final tail = outputTail(combined);
        return EngineHealth.unavailable(
          id,
          message:
              'Не удалось определить версию LibreOffice (код ${result.exitCode})'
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
    } finally {
      if (probeProfile != null) {
        try {
          if (await probeProfile.exists()) {
            await probeProfile.delete(recursive: true);
          }
        } on Object {
          // Временный профиль probe не критичен для работы.
        }
      }
    }
  }

  /// Консольный `soffice.com` рядом с `soffice.exe` на Windows (если есть).
  String _consoleProbeExecutable(String exe) {
    if (p.extension(exe).toLowerCase() != '.exe') return exe;
    final console = p.setExtension(exe, '.com');
    try {
      if (File(console).existsSync()) return console;
    } on Object {
      // При недоступной ФС используем исходный soffice.exe.
    }
    return exe;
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
    final format = normalizeOfficeFormat(targetFormat);
    if (format.isEmpty) {
      throw const EngineException('Не указан целевой формат для LibreOffice.');
    }
    if (!supportsTarget(format)) {
      throw EngineException(
        'LibreOffice не поддерживает целевой формат «$targetFormat».',
      );
    }
    final sourceExt = normalizeOfficeFormat(
      sourceFormat ?? extensionOfPath(source.path),
    );
    if (sourceExt.isEmpty) {
      throw EngineException(
        'Не удалось определить формат исходного файла «${source.path}»; '
        'укажите sourceFormat.',
      );
    }
    if (!supportedInputExtensions.contains(sourceExt)) {
      throw EngineException(
        'LibreOffice не поддерживает исходный формат «$sourceExt».',
      );
    }
    final sourceCategory = _sourceCategory(sourceExt);
    final targetCategory = _targetCategory(format);
    if (sourceCategory != null &&
        targetCategory != null &&
        sourceCategory != targetCategory) {
      throw EngineException(
        'LibreOffice не поддерживает конвертацию $sourceExt → $format: '
        'разные категории документов (text/calc/impress).',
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
    if (!_isWindows) {
      throw const EngineException(
        'LibreOffice доступен только на Windows x64.',
      );
    }
    final exe = executable;
    if (exe == null) {
      throw EngineNotFoundException(
        id,
        path: p.join(
          paths.enginesDir.path,
          'LibreOfficePortable',
          'program',
          'soffice.exe',
        ),
      );
    }

    onProgress?.call(0.02, 'Подготовка LibreOffice');
    final root = tempRoot ?? Directory.systemTemp;
    await root.create(recursive: true);
    Directory? work;
    try {
      work = await root.createTemp('omniforge_libreoffice_');
      final profile = Directory(p.join(work.path, 'profile'));
      final outDir = Directory(p.join(work.path, 'out'));
      await profile.create(recursive: true);
      await outDir.create(recursive: true);
      final profileUri = Uri.directory(profile.absolute.path).toString();
      final arguments = buildArguments(
        sourcePath: source.path,
        targetFormat: format,
        outDir: outDir.path,
        profileUri: profileUri,
        sourceFormat: sourceExt,
        inputFilter: inputFilter,
        outputFilter: outputFilter,
      );
      onProgress?.call(0.1, 'Конвертация LibreOffice');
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
          'LibreOffice завершился с кодом ${result.exitCode}'
          '${tail.isEmpty ? '' : ': $tail'}',
          exitCode: result.exitCode,
        );
      }
      onProgress?.call(0.85, 'Проверка результата');
      final produced = await _findResult(outDir, source, format);
      if (produced == null) {
        final tail = outputTail('${result.stdout}\n${result.stderr}');
        throw EngineException(
          'LibreOffice завершился без ошибки, но файл результата не создан'
          '${tail.isEmpty ? '' : ' ($tail)'}.',
        );
      }
      onProgress?.call(0.95, 'Сохранение результата');
      final committed = await commitOfficeOutput(produced, target);
      onProgress?.call(1, 'Готово');
      return committed;
    } finally {
      if (work != null) await removeOfficeTempDir(work);
    }
  }

  Future<File?> _findResult(
    Directory outDir,
    File source,
    String targetFormat,
  ) async {
    final files = <File>[];
    await for (final entity in outDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) files.add(entity);
    }
    if (files.isEmpty) return null;
    final expectedName =
        '${p.basenameWithoutExtension(source.path)}.$targetFormat'
            .toLowerCase();
    final exact = <File>[];
    final byExtension = <File>[];
    final others = <File>[];
    for (final file in files) {
      final name = p.basename(file.path).toLowerCase();
      if (name == expectedName) {
        exact.add(file);
      } else if (extensionOfPath(file.path) == targetFormat) {
        byExtension.add(file);
      } else {
        others.add(file);
      }
    }
    final ordered = <File>[...exact, ...byExtension, ...others];
    File? emptyCandidate;
    for (final file in ordered) {
      if (await file.length() > 0) return file;
      emptyCandidate ??= file;
    }
    if (emptyCandidate != null) {
      throw EngineException(
        'LibreOffice создал пустой файл результата '
        '«${p.basename(emptyCandidate.path)}».',
      );
    }
    return null;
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
    AppLogger.debug('office', 'Адаптер LibreOffice освобождён');
  }
}
