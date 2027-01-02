import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/convert/conversion_registry.dart';
import '../../core/data/rename_template.dart';
import '../../core/data/text_encoding.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../engines/image/image_engine.dart';
import '../../engines/media/media_engine.dart';
import '../../engines/office/office_models.dart';
import '../../engines/pdf/pdf_engine.dart';
import '../shell/shell_tab_provider.dart';

/// Режимы экрана «Документы и данные».
enum DocumentToolMode {
  convert,
  mail,
  comm,
  encoding,
  rename,
  mailMerge,
  xlsxDiff,
  xlsxMerge,
}

extension on DocumentToolMode {
  String get titleKey => switch (this) {
    DocumentToolMode.convert => 'convert.mode.convert',
    DocumentToolMode.mail => 'convert.mode.mail',
    DocumentToolMode.comm => 'convert.mode.comm',
    DocumentToolMode.encoding => 'convert.mode.encoding',
    DocumentToolMode.rename => 'convert.mode.rename',
    DocumentToolMode.mailMerge => 'convert.mode.mailMerge',
    DocumentToolMode.xlsxDiff => 'convert.mode.xlsxDiff',
    DocumentToolMode.xlsxMerge => 'convert.mode.xlsxMerge',
  };

  String get descKey => '$titleKey.desc';

  IconData get icon => switch (this) {
    DocumentToolMode.convert => Icons.sync_alt,
    DocumentToolMode.mail => Icons.mail_outline,
    DocumentToolMode.comm => Icons.contacts_outlined,
    DocumentToolMode.encoding => Icons.translate,
    DocumentToolMode.rename => Icons.drive_file_rename_outline,
    DocumentToolMode.mailMerge => Icons.description_outlined,
    DocumentToolMode.xlsxDiff => Icons.compare_arrows,
    DocumentToolMode.xlsxMerge => Icons.table_chart_outlined,
  };

  String get filesHintKey => switch (this) {
    DocumentToolMode.convert => 'convert.filesHint.convert',
    DocumentToolMode.mail => 'convert.filesHint.mail',
    DocumentToolMode.comm => 'convert.filesHint.comm',
    DocumentToolMode.encoding => 'convert.filesHint.encoding',
    DocumentToolMode.rename => 'convert.filesHint.rename',
    DocumentToolMode.mailMerge => 'convert.filesHint.mailMerge',
    DocumentToolMode.xlsxDiff => 'convert.filesHint.xlsxDiff',
    DocumentToolMode.xlsxMerge => 'convert.filesHint.xlsxMerge',
  };

  String get actionKey => switch (this) {
    DocumentToolMode.convert => 'convert.action.convert',
    DocumentToolMode.mail => 'convert.action.mail',
    DocumentToolMode.comm => 'convert.action.comm',
    DocumentToolMode.encoding => 'convert.action.encoding',
    DocumentToolMode.rename => 'convert.rename.apply',
    DocumentToolMode.mailMerge => 'convert.action.mailMerge',
    DocumentToolMode.xlsxDiff => 'convert.action.xlsxDiff',
    DocumentToolMode.xlsxMerge => 'convert.action.xlsxMerge',
  };
}

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

/// Целевые форматы пакетной конвертации ZIP-архивов (`convert.zip`).
const List<String> kZipConvertTargets = <String>[
  'pdf',
  'docx',
  'md',
  'txt',
  'html',
  'epub',
  'xlsx',
  'csv',
  'json',
  'jpg',
  'png',
  'webp',
  'mp3',
];

typedef _Engines = ({
  DocumentConvertEngine libreOffice,
  DocumentConvertEngine pandoc,
  DocumentConvertEngine djvu,
  MediaEngine media,
  PdfEngine pdf,
  ImageEngine image,
});

/// Экран «Документы и данные» (Этап 5): универсальная конвертация по реестру,
/// почта EML/MSG, контакты VCF/ICS, перекодировка текста, пакетное
/// переименование с предпросмотром, Mail Merge и сравнение/склейка XLSX.
class DocumentToolsScreen extends ConsumerStatefulWidget {
  const DocumentToolsScreen({super.key, this.initialFiles = const <String>[]});

  /// Предзаполненный список файлов (используется тестами и переходами).
  final List<String> initialFiles;

  @override
  ConsumerState<DocumentToolsScreen> createState() =>
      _DocumentToolsScreenState();
}

class _DocumentToolsScreenState extends ConsumerState<DocumentToolsScreen> {
  final TextEditingController _renameTemplateController = TextEditingController(
    text: '{date}_{counter:03d}_{orig_name}',
  );
  final TextEditingController _renameRegexController = TextEditingController();
  final TextEditingController _renameMetadataController =
      TextEditingController();
  final TextEditingController _mailMergeNameController =
      TextEditingController();
  final TextEditingController _mailMergeSheetController =
      TextEditingController();
  final TextEditingController _convertQualityController =
      TextEditingController();
  final TextEditingController _convertWidthController = TextEditingController();
  final TextEditingController _convertHeightController =
      TextEditingController();

  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};

  DocumentToolMode _mode = DocumentToolMode.convert;
  bool _processing = false;
  String? _outputDir;

  String? _convertTarget;
  String? _setAllTarget;
  bool _convertStripMetadata = false;
  bool _convertGrayscale = false;
  bool _convertAutoOrient = true;
  String _mailTarget = 'pdf';
  bool _mailExtractAttachments = true;
  String _commTarget = 'csv';
  String _sourceEncoding = 'auto';
  TextEncodingKind _targetEncoding = TextEncodingKind.utf8;
  String _lineEnding = 'keep';
  bool _transliterate = false;
  RenamePlan? _renamePlan;
  String _mergeStrategy = 'appendRows';

  @override
  void initState() {
    super.initState();
    _appendPaths(widget.initialFiles);
  }

  @override
  void dispose() {
    _renameTemplateController.dispose();
    _renameRegexController.dispose();
    _renameMetadataController.dispose();
    _mailMergeNameController.dispose();
    _mailMergeSheetController.dispose();
    _convertQualityController.dispose();
    _convertWidthController.dispose();
    _convertHeightController.dispose();
    super.dispose();
  }

  bool get _canPickDir =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  String _keyFor(String path) {
    final normalized = p.normalize(File(path.trim()).absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  int _appendPaths(Iterable<String> paths) {
    var added = 0;
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (_fileKeys.add(_keyFor(path))) {
        _files.add(path);
        added++;
      }
    }
    if (added > 0) _setAllTarget = null;
    return added;
  }

  void _showSnack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  void _openJobs() {
    final tabController = ref.read(selectedTabProvider.notifier);
    Navigator.of(context).popUntil((route) => route.isFirst);
    tabController.select(2);
  }

  void _selectMode(DocumentToolMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _renamePlan = null;
    });
  }

  Future<void> _pickFiles() async {
    final l10n = AppLocalizations.of(context);
    try {
      final List<String>? allowed;
      final FileType type;
      switch (_mode) {
        case DocumentToolMode.convert:
          type = FileType.custom;
          allowed = <String>[...ConversionRegistry.inputExtensions, 'zip'];
        case DocumentToolMode.mail:
          type = FileType.custom;
          allowed = const <String>['eml', 'msg'];
        case DocumentToolMode.comm:
          type = FileType.custom;
          allowed = const <String>['vcf', 'ics'];
        case DocumentToolMode.encoding:
        case DocumentToolMode.rename:
          type = FileType.any;
          allowed = null;
        case DocumentToolMode.mailMerge:
          type = FileType.custom;
          allowed = const <String>['docx', 'xlsx'];
        case DocumentToolMode.xlsxDiff:
        case DocumentToolMode.xlsxMerge:
          type = FileType.custom;
          allowed = const <String>['xlsx', 'csv', 'tsv'];
      }
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('convert.addFiles'),
        type: type,
        allowedExtensions: allowed,
      );
      final paths = selected
          .map((file) => file.path)
          .whereType<String>()
          .toList(growable: false);
      if (!mounted) return;
      final added = _appendPaths(paths);
      if (added > 0) {
        setState(() => _renamePlan = null);
        _showSnack(
          l10n.tr(
            'convert.addedFiles',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _chooseOutputDir() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('imageTools.chooseDir'),
      );
      if (uri == null || !mounted) return;
      if (uri.scheme != 'file') {
        _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        if (mounted) _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      if (!mounted) return;
      setState(() => _outputDir = directory.path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.pickFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _clearFiles() {
    if (_files.isEmpty) return;
    setState(() {
      _files.clear();
      _fileKeys.clear();
      _renamePlan = null;
      _setAllTarget = null;
    });
  }

  void _removeFile(String path) {
    setState(() {
      _files.remove(path);
      _fileKeys.remove(_keyFor(path));
      _renamePlan = null;
      _setAllTarget = null;
    });
  }

  Map<String, Object?> _outputInput() {
    final dir = _outputDir;
    if (dir == null || dir.trim().isEmpty) return const <String, Object?>{};
    return <String, Object?>{'outputDir': dir.trim()};
  }

  bool _allFilesAre(String extension) => _files.every(
    (path) => ConversionRegistry.extensionOfPath(path) == extension,
  );

  /* ------------------------------------------------------------ движки */

  _Engines _watchEngines() => (
    libreOffice: ref.watch(libreOfficeEngineProvider),
    pandoc: ref.watch(pandocEngineProvider),
    djvu: ref.watch(djvuEngineProvider),
    media: ref.watch(mediaEngineProvider),
    pdf: ref.watch(pdfEngineProvider),
    image: ref.watch(imageEngineProvider),
  );

  _Engines _readEngines() => (
    libreOffice: ref.read(libreOfficeEngineProvider),
    pandoc: ref.read(pandocEngineProvider),
    djvu: ref.read(djvuEngineProvider),
    media: ref.read(mediaEngineProvider),
    pdf: ref.read(pdfEngineProvider),
    image: ref.read(imageEngineProvider),
  );

  bool _converterAvailable(
    String converterId,
    String targetFormat,
    _Engines engines, {
    String? inputExtension,
  }) {
    if (converterId == ConverterIds.libreOffice) {
      return engines.libreOffice.isInstalled &&
          engines.libreOffice.supportsTarget(targetFormat);
    }
    if (converterId == ConverterIds.pandoc) {
      return engines.pandoc.isInstalled &&
          engines.pandoc.supportsTarget(targetFormat);
    }
    if (converterId == ConverterIds.djvuLibre) {
      return engines.djvu.isInstalled &&
          engines.djvu.supportsTarget(targetFormat);
    }
    if (converterId == ConverterIds.ffmpeg) {
      return engines.media.isInstalled;
    }
    if (converterId == ConverterIds.image) {
      return engines.image.isInstalled &&
          (inputExtension == null ||
              engines.image.supportedInputExtensions.contains(
                inputExtension,
              )) &&
          engines.image.canEncode(targetFormat);
    }
    if (converterId == ConverterIds.pdfText) {
      return engines.pdf.isInstalled;
    }
    if (converterId == ConverterIds.libreOfficeMarkdown) {
      return engines.libreOffice.isInstalled;
    }
    if (converterId == ConverterIds.markdown ||
        converterId == ConverterIds.book ||
        converterId == ConverterIds.data ||
        converterId == ConverterIds.email ||
        converterId == ConverterIds.vcard ||
        converterId == ConverterIds.ics ||
        converterId == ConverterIds.imagePdf) {
      return true;
    }
    return false;
  }

  ConversionRoute? _availableRoute(
    String inputExtension,
    String targetFormat,
    _Engines engines,
  ) {
    for (final route in ConversionRegistry.routesFor(
      inputExtension,
      targetFormat,
    )) {
      if (_converterAvailable(
        route.converterId,
        targetFormat,
        engines,
        inputExtension: inputExtension,
      )) {
        return route;
      }
    }
    return null;
  }

  String _converterName(String converterId, AppLocalizations l10n) {
    const known = <String>{
      ConverterIds.libreOffice,
      ConverterIds.pandoc,
      ConverterIds.djvuLibre,
      ConverterIds.ffmpeg,
      ConverterIds.image,
      ConverterIds.book,
      ConverterIds.data,
      ConverterIds.email,
      ConverterIds.vcard,
      ConverterIds.ics,
      ConverterIds.pdfText,
      ConverterIds.imagePdf,
      ConverterIds.markdown,
      ConverterIds.libreOfficeMarkdown,
    };
    if (!known.contains(converterId)) {
      return l10n.tr('convert.converter.unknown');
    }
    return l10n.tr('convert.converter.$converterId');
  }

  /* -------------------------------------------------- цели конвертации */

  bool _isZipPath(String path) =>
      ConversionRegistry.extensionOfPath(path) == 'zip';

  bool get _hasZipFiles => _files.any(_isZipPath);

  bool get _hasRegularFiles => _files.any((path) => !_isZipPath(path));

  List<String> _commonConvertTargets() {
    if (_files.isEmpty) return const <String>[];
    final regular = _files.where((path) => !_isZipPath(path)).toList();
    if (regular.isEmpty) return const <String>[];
    Set<String>? common;
    for (final path in regular) {
      final ext = ConversionRegistry.extensionOfPath(path);
      final targets = ConversionRegistry.targetsFor(ext).toSet();
      common = common == null ? targets : common.intersection(targets);
      if (common.isEmpty) return const <String>[];
    }
    if (common == null || common.isEmpty) return const <String>[];
    final ordered = ConversionRegistry.targetsFor(
      ConversionRegistry.extensionOfPath(regular.first),
    );
    return <String>[
      for (final target in ordered)
        if (common.contains(target)) target,
    ];
  }

  /// Все целевые форматы, доступные хотя бы одному выбранному файлу (для
  /// пакетной панели «Применить ко всем»).
  List<String> _allConvertTargets() {
    final result = <String>[];
    final seen = <String>{};
    for (final path in _files) {
      if (_isZipPath(path)) {
        for (final target in kZipConvertTargets) {
          if (seen.add(target)) result.add(target);
        }
        continue;
      }
      final ext = ConversionRegistry.extensionOfPath(path);
      for (final target in ConversionRegistry.targetsFor(ext)) {
        if (seen.add(target)) result.add(target);
      }
    }
    return result;
  }

  /// Целевые форматы основного селектора: общие цели обычных файлов,
  /// фиксированный набор для ZIP-режима или выбранная пакетная цель.
  List<String> _convertTargets() {
    if (_files.isEmpty) return const <String>[];
    final hasZip = _hasZipFiles;
    final hasRegular = _hasRegularFiles;
    if (hasZip && hasRegular) return const <String>[];
    final base = hasZip ? kZipConvertTargets : _commonConvertTargets();
    final chosen = _convertTarget;
    if (chosen == null || base.contains(chosen)) return base;
    if (!hasZip && _allConvertTargets().contains(chosen)) {
      return <String>[chosen, ...base];
    }
    return base;
  }

  String? _effectiveConvertTarget(List<String> targets) {
    if (targets.isEmpty) return null;
    final chosen = _convertTarget;
    if (chosen != null && targets.contains(chosen)) return chosen;
    return targets.first;
  }

  String _selectedConvertersLabel(
    String target,
    _Engines engines,
    AppLocalizations l10n,
  ) {
    final names = <String>[];
    for (final path in _files) {
      final route = _availableRoute(
        ConversionRegistry.extensionOfPath(path),
        target,
        engines,
      );
      if (route == null) continue;
      final name = _converterName(route.converterId, l10n);
      if (!names.contains(name)) names.add(name);
    }
    return names.join(', ');
  }

  bool _isImageConvert(String target, _Engines engines) {
    if (_files.isEmpty) return false;
    for (final path in _files) {
      final ext = ConversionRegistry.extensionOfPath(path);
      final route = _availableRoute(ext, target, engines);
      if (route == null || route.converterId != ConverterIds.image) {
        return false;
      }
    }
    return true;
  }

  int? _parseOptionalImageInt(
    TextEditingController controller,
    String message, {
    int? max,
  }) {
    final raw = controller.text.trim();
    if (raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null || value <= 0 || (max != null && value > max)) {
      throw _ValidationError(message);
    }
    return value;
  }

  Map<String, Object?> _imageConvertInput(AppLocalizations l10n) {
    final quality = _parseOptionalImageInt(
      _convertQualityController,
      l10n.tr('convert.image.invalidQuality'),
      max: 100,
    );
    final width = _parseOptionalImageInt(
      _convertWidthController,
      l10n.tr('convert.image.invalidSize'),
    );
    final height = _parseOptionalImageInt(
      _convertHeightController,
      l10n.tr('convert.image.invalidSize'),
    );
    return <String, Object?>{
      'quality': ?quality,
      'maxWidth': ?width,
      'maxHeight': ?height,
      'stripMetadata': _convertStripMetadata,
      'grayscale': _convertGrayscale,
      'autoOrient': _convertAutoOrient,
    };
  }

  /* ------------------------------------------------------ запросы jobs */

  List<JobRequest> _buildRequests(AppLocalizations l10n) {
    if (_files.isEmpty) {
      throw _ValidationError(l10n.tr('convert.needFiles'));
    }
    switch (_mode) {
      case DocumentToolMode.convert:
        final hasZip = _hasZipFiles;
        final hasRegular = _hasRegularFiles;
        if (hasZip && hasRegular) {
          throw _ValidationError(l10n.tr('convert.zip.mixed'));
        }
        if (hasZip) {
          final targets = _convertTargets();
          if (targets.isEmpty) {
            throw _ValidationError(l10n.tr('convert.noCommonTargets'));
          }
          final target = _effectiveConvertTarget(targets)!;
          if (!kZipConvertTargets.contains(target)) {
            throw _ValidationError(
              l10n.tr(
                'convert.zip.invalidTarget',
                params: <String, String>{'target': target.toUpperCase()},
              ),
            );
          }
          return <JobRequest>[
            for (final path in _files)
              JobRequest(
                kind: 'convert.zip',
                input: <String, Object?>{
                  'source': path,
                  'targetFormat': target,
                  ..._outputInput(),
                },
              ),
          ];
        }
        final targets = _convertTargets();
        if (targets.isEmpty) {
          throw _ValidationError(l10n.tr('convert.noCommonTargets'));
        }
        final target = _effectiveConvertTarget(targets)!;
        final engines = _readEngines();
        for (final path in _files) {
          final ext = ConversionRegistry.extensionOfPath(path);
          final route = _availableRoute(ext, target, engines);
          if (route == null) {
            final required = ConversionRegistry.routesFor(ext, target)
                .map((item) => _converterName(item.converterId, l10n))
                .toSet()
                .join(', ');
            throw _ValidationError(
              l10n.tr(
                'convert.routeUnavailable',
                params: <String, String>{
                  'file': p.basename(path),
                  'target': target.toUpperCase(),
                  'converters': required.isEmpty
                      ? l10n.tr('convert.converter.unknown')
                      : required,
                },
              ),
            );
          }
        }
        final imageInput = _isImageConvert(target, engines)
            ? _imageConvertInput(l10n)
            : const <String, Object?>{};
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'convert.file',
              input: <String, Object?>{
                'source': path,
                'targetFormat': target,
                'extractAttachments': true,
                ...imageInput,
                ..._outputInput(),
              },
            ),
        ];
      case DocumentToolMode.mail:
        for (final path in _files) {
          final ext = ConversionRegistry.extensionOfPath(path);
          if (ext != 'eml' && ext != 'msg') {
            throw _ValidationError(l10n.tr('convert.mail.needTypes'));
          }
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'convert.file',
              input: <String, Object?>{
                'source': path,
                'targetFormat': _mailTarget,
                'extractAttachments': _mailExtractAttachments,
                ..._outputInput(),
              },
            ),
        ];
      case DocumentToolMode.comm:
        for (final path in _files) {
          final ext = ConversionRegistry.extensionOfPath(path);
          if (ext != 'vcf' && ext != 'ics') {
            throw _ValidationError(l10n.tr('convert.comm.needTypes'));
          }
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'convert.file',
              input: <String, Object?>{
                'source': path,
                'targetFormat': _commTarget,
                ..._outputInput(),
              },
            ),
        ];
      case DocumentToolMode.encoding:
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'text.encoding',
              input: <String, Object?>{
                'source': path,
                'targetEncoding': _targetEncoding.name,
                'sourceEncoding': _sourceEncoding,
                'lineEnding': _lineEnding,
                ..._outputInput(),
              },
            ),
        ];
      case DocumentToolMode.rename:
        return const <JobRequest>[];
      case DocumentToolMode.mailMerge:
        final pair = _resolveMailMergePair(l10n);
        final fileNameTemplate = _mailMergeNameController.text.trim();
        final sheetName = _mailMergeSheetController.text.trim();
        return <JobRequest>[
          JobRequest(
            kind: 'spreadsheet.mailMerge',
            input: <String, Object?>{
              'template': pair.template,
              'data': pair.data,
              ..._outputInput(),
              if (fileNameTemplate.isNotEmpty)
                'fileNameTemplate': fileNameTemplate,
              if (sheetName.isNotEmpty) 'sheetName': sheetName,
            },
          ),
        ];
      case DocumentToolMode.xlsxDiff:
        if (_files.length != 2 || !_allFilesAre('xlsx')) {
          throw _ValidationError(l10n.tr('convert.xlsxDiff.needTwo'));
        }
        return <JobRequest>[
          JobRequest(
            kind: 'spreadsheet.diff',
            input: <String, Object?>{
              'left': _files[0],
              'right': _files[1],
              ..._outputInput(),
            },
          ),
        ];
      case DocumentToolMode.xlsxMerge:
        if (_files.length < 2 || !_allFilesAre('xlsx')) {
          throw _ValidationError(l10n.tr('convert.xlsxMerge.needTwo'));
        }
        return <JobRequest>[
          JobRequest(
            kind: 'spreadsheet.merge',
            input: <String, Object?>{
              'inputs': List<String>.of(_files),
              'strategy': _mergeStrategy,
              ..._outputInput(),
            },
          ),
        ];
    }
  }

  ({String template, String data}) _resolveMailMergePair(
    AppLocalizations l10n,
  ) {
    if (_files.length != 2) {
      throw _ValidationError(l10n.tr('convert.mailMerge.needTwo'));
    }
    String? template;
    String? data;
    for (final path in _files) {
      final ext = ConversionRegistry.extensionOfPath(path);
      if (ext == 'docx') {
        if (template != null) {
          throw _ValidationError(l10n.tr('convert.mailMerge.needTwo'));
        }
        template = path;
      } else if (ext == 'xlsx') {
        if (data != null) {
          throw _ValidationError(l10n.tr('convert.mailMerge.needTwo'));
        }
        data = path;
      } else {
        throw _ValidationError(l10n.tr('convert.mailMerge.needTwo'));
      }
    }
    final templatePath = template;
    final dataPath = data;
    if (templatePath == null || dataPath == null) {
      throw _ValidationError(l10n.tr('convert.mailMerge.needTwo'));
    }
    return (template: templatePath, data: dataPath);
  }

  Future<void> _submit() async {
    if (_processing) return;
    final l10n = AppLocalizations.of(context);
    final List<JobRequest> requests;
    try {
      requests = _buildRequests(l10n);
    } on _ValidationError catch (error) {
      _showSnack(error.message);
      return;
    }
    if (requests.isEmpty) return;
    setState(() => _processing = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      for (final request in requests) {
        await queue.enqueue(request);
      }
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.queued',
          params: <String, String>{'count': '${requests.length}'},
        ),
        action: SnackBarAction(
          label: l10n.tr('convert.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  /* ------------------------------------------------- переименование */

  Map<String, String> _parseRenameMetadata(AppLocalizations l10n) {
    final result = <String, String>{};
    for (final segment in _renameMetadataController.text.split(';')) {
      final entry = segment.trim();
      if (entry.isEmpty) continue;
      final eq = entry.indexOf('=');
      final key = eq > 0 ? entry.substring(0, eq).trim() : '';
      if (eq <= 0 || key.isEmpty) {
        throw _ValidationError(
          l10n.tr(
            'convert.rename.metadataInvalid',
            params: <String, String>{'entry': entry},
          ),
        );
      }
      result[key] = entry.substring(eq + 1).trim();
    }
    return result;
  }

  void _invalidateRenamePreview() {
    if (_renamePlan == null) return;
    setState(() => _renamePlan = null);
  }

  void _previewRename() {
    if (_processing) return;
    final l10n = AppLocalizations.of(context);
    if (_files.isEmpty) {
      _showSnack(l10n.tr('convert.needFiles'));
      return;
    }
    final template = _renameTemplateController.text.trim();
    if (template.isEmpty) {
      _showSnack(l10n.tr('convert.rename.emptyTemplate'));
      return;
    }
    try {
      final metadata = _parseRenameMetadata(l10n);
      final regex = _renameRegexController.text.trim();
      final plan = RenameTemplate.plan(
        _files,
        template,
        metadata: metadata,
        transliterate: _transliterate,
        regexPattern: regex.isEmpty ? null : regex,
      );
      setState(() => _renamePlan = plan);
    } on _ValidationError catch (error) {
      setState(() => _renamePlan = null);
      _showSnack(error.message);
    } on RenameTemplateException catch (error) {
      setState(() => _renamePlan = null);
      _showSnack(
        l10n.tr(
          'convert.rename.error',
          params: <String, String>{'error': error.message},
        ),
      );
    } on Object catch (error) {
      setState(() => _renamePlan = null);
      _showSnack(
        l10n.tr(
          'convert.rename.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _applyRename() async {
    final l10n = AppLocalizations.of(context);
    final plan = _renamePlan;
    if (_processing || plan == null) return;
    final pendingCount = plan.items
        .where((item) => item.originalPath != item.targetPath)
        .length;
    if (pendingCount == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(l10n.tr('convert.rename.confirmTitle')),
          content: Text(
            l10n.tr(
              'convert.rename.confirm',
              params: <String, String>{'count': '$pendingCount'},
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.tr('common.cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.tr('convert.rename.apply')),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _processing = true);
    try {
      final done = RenameTemplate.apply(plan, dryRun: false);
      if (!mounted) return;
      final moved = <String, String>{
        for (final item in done) item.originalPath: item.targetPath,
      };
      setState(() {
        for (var i = 0; i < _files.length; i++) {
          final replacement = moved[_files[i]];
          if (replacement != null) _files[i] = replacement;
        }
        _fileKeys
          ..clear()
          ..addAll(_files.map(_keyFor));
        _renamePlan = null;
        _setAllTarget = null;
      });
      _showSnack(
        l10n.tr(
          'convert.rename.done',
          params: <String, String>{'count': '${done.length}'},
        ),
      );
    } on RenameTemplateException catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.rename.error',
          params: <String, String>{'error': error.message},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'convert.rename.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  /* -------------------------------------------------------------- UI */

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final queueAsync = ref.watch(jobQueueProvider);
    final engines = _watchEngines();
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('convert.title')),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openJobs,
            icon: const Icon(Icons.queue_outlined),
            label: Text(l10n.tr('convert.openJobs')),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: <Widget>[
                Text(
                  l10n.tr('convert.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('convert.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                _buildModeCard(l10n, theme),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.tr(_mode.descKey),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildFilesCard(l10n, theme),
                const SizedBox(height: 12),
                _buildOptionsCard(l10n, theme, queueAsync, engines),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModeCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final mode in DocumentToolMode.values)
              ChoiceChip(
                avatar: Icon(mode.icon, size: 18),
                label: Text(l10n.tr(mode.titleKey)),
                selected: _mode == mode,
                showCheckmark: false,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                onSelected: _processing ? null : (_) => _selectMode(mode),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilesCard(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.tr('convert.filesTitle'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Text(
                  l10n.tr(
                    'convert.filesSelected',
                    params: <String, String>{'count': '${_files.length}'},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              l10n.tr(_mode.filesHintKey),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _processing ? null : _pickFiles,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('convert.addFiles')),
                ),
                if (_files.isNotEmpty)
                  TextButton.icon(
                    onPressed: _processing ? null : _clearFiles,
                    icon: const Icon(Icons.clear_all),
                    label: Text(l10n.tr('convert.clearFiles')),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l10n.tr('convert.noFiles'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final path in _files)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(_iconForPath(path)),
                  title: Text(
                    p.basename(path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: l10n.tr('imageTools.removeFile'),
                    onPressed: _processing ? null : () => _removeFile(path),
                    icon: const Icon(Icons.close),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  IconData _iconForPath(String path) {
    final ext = ConversionRegistry.extensionOfPath(path);
    switch (ext) {
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'docx':
      case 'doc':
      case 'odt':
      case 'rtf':
      case 'md':
        return Icons.description_outlined;
      case 'xlsx':
      case 'xls':
      case 'csv':
      case 'tsv':
        return Icons.table_chart_outlined;
      case 'eml':
      case 'msg':
        return Icons.mail_outline;
      case 'vcf':
      case 'ics':
        return Icons.contacts_outlined;
      case 'epub':
      case 'fb2':
      case 'djvu':
        return Icons.menu_book_outlined;
      case 'json':
      case 'yaml':
      case 'xml':
        return Icons.data_object;
      case 'txt':
        return Icons.text_snippet_outlined;
      case 'zip':
        return Icons.folder_zip_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  Widget _buildOptionsCard(
    AppLocalizations l10n,
    ThemeData theme,
    AsyncValue<JobQueueService> queueAsync,
    _Engines engines,
  ) {
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final baseCanRun = !_processing && queueAsync.hasValue && _files.isNotEmpty;
    var canRun = baseCanRun;
    List<Widget> content;

    switch (_mode) {
      case DocumentToolMode.convert:
        final hasZip = _hasZipFiles;
        final hasRegular = _hasRegularFiles;
        final mixedZip = hasZip && hasRegular;
        final allTargets = _allConvertTargets();
        final targets = _convertTargets();
        final target = mixedZip ? null : _effectiveConvertTarget(targets);
        final missingFiles = <String>[];
        final requiredNames = <String>{};
        if (target != null && !hasZip) {
          for (final path in _files) {
            final ext = ConversionRegistry.extensionOfPath(path);
            final route = _availableRoute(ext, target, engines);
            if (route == null) {
              missingFiles.add(path);
              for (final item in ConversionRegistry.routesFor(ext, target)) {
                requiredNames.add(_converterName(item.converterId, l10n));
              }
            }
          }
        }
        canRun =
            baseCanRun &&
            !mixedZip &&
            targets.isNotEmpty &&
            target != null &&
            missingFiles.isEmpty;
        final fields = <Widget>[];
        if (_files.isEmpty) {
          fields.add(
            Text(l10n.tr('convert.selectFilesForTargets'), style: hintStyle),
          );
        } else if (mixedZip) {
          fields.add(
            _NoticeBanner(
              key: const ValueKey<String>('document-tools-zip-mixed'),
              icon: Icons.info_outline,
              background: theme.colorScheme.secondaryContainer,
              foreground: theme.colorScheme.onSecondaryContainer,
              title: l10n.tr('convert.zip.mixedTitle'),
              message: l10n.tr('convert.zip.mixed'),
            ),
          );
        } else if (target == null) {
          fields.add(
            _NoticeBanner(
              icon: Icons.info_outline,
              background: theme.colorScheme.secondaryContainer,
              foreground: theme.colorScheme.onSecondaryContainer,
              title: l10n.tr('convert.noCommonTargets'),
              message: l10n.tr('convert.noCommonTargetsHint'),
            ),
          );
        } else {
          final activeTarget = target;
          fields.add(
            _dropdown<String>(
              label: l10n.tr('convert.target'),
              value: activeTarget,
              items: targets,
              labelBuilder: (value) => value.toUpperCase(),
              onChanged: (value) => setState(() => _convertTarget = value),
            ),
          );
          if (hasZip) {
            fields.add(const SizedBox(height: 12));
            fields.add(
              _NoticeBanner(
                key: const ValueKey<String>('document-tools-zip-hint'),
                icon: Icons.folder_zip_outlined,
                background: theme.colorScheme.secondaryContainer,
                foreground: theme.colorScheme.onSecondaryContainer,
                title: l10n.tr('convert.zip.title'),
                message: l10n.tr('convert.zip.hint'),
              ),
            );
          } else {
            final converters = _selectedConvertersLabel(
              activeTarget,
              engines,
              l10n,
            );
            if (converters.isNotEmpty) {
              fields.add(
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.tr(
                      'convert.converterHint',
                      params: <String, String>{'converter': converters},
                    ),
                    style: hintStyle,
                  ),
                ),
              );
            }
            if (missingFiles.isNotEmpty) {
              final names = requiredNames.isEmpty
                  ? l10n.tr('convert.converter.unknown')
                  : requiredNames.join(', ');
              fields.add(const SizedBox(height: 12));
              fields.add(
                _NoticeBanner(
                  icon: Icons.warning_amber_rounded,
                  background: theme.colorScheme.errorContainer,
                  foreground: theme.colorScheme.onErrorContainer,
                  title: l10n.tr('convert.engineUnavailable'),
                  message:
                      '${l10n.tr('convert.routeUnavailable', params: <String, String>{'file': p.basename(missingFiles.first), 'target': activeTarget.toUpperCase(), 'converters': names})} '
                      '${l10n.tr('convert.engineUnavailableHint')}',
                ),
              );
            } else if (_isImageConvert(activeTarget, engines)) {
              fields.add(const SizedBox(height: 16));
              fields.addAll(_buildImageConvertOptions(l10n, theme));
            }
          }
        }
        if (_files.length >= 2 && !mixedZip && allTargets.isNotEmpty) {
          fields.add(const SizedBox(height: 16));
          fields.add(_buildBatchPanel(l10n, theme, target, allTargets));
        }
        fields.add(const SizedBox(height: 12));
        fields.add(Text(l10n.tr('convert.hint.convert'), style: hintStyle));
        content = fields;
      case DocumentToolMode.mail:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('convert.mail.target'),
            value: _mailTarget,
            items: const <String>['pdf', 'html', 'txt', 'md'],
            labelBuilder: (value) => l10n.tr('convert.mail.format.$value'),
            onChanged: (value) => setState(() => _mailTarget = value),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('convert.mail.extractAttachments')),
            value: _mailExtractAttachments,
            onChanged: _processing
                ? null
                : (value) => setState(() => _mailExtractAttachments = value),
          ),
          Text(l10n.tr('convert.mail.hint'), style: hintStyle),
        ]);
      case DocumentToolMode.comm:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('convert.comm.target'),
            value: _commTarget,
            items: const <String>['csv', 'xlsx'],
            labelBuilder: (value) => value.toUpperCase(),
            onChanged: (value) => setState(() => _commTarget = value),
          ),
          Text(l10n.tr('convert.comm.hint'), style: hintStyle),
        ]);
      case DocumentToolMode.encoding:
        final sourceItems = <String>[
          'auto',
          for (final kind in TextEncodingKind.values) kind.name,
        ];
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('convert.encoding.source'),
            value: _sourceEncoding,
            items: sourceItems,
            labelBuilder: (value) {
              if (value == 'auto') return l10n.tr('convert.encoding.auto');
              for (final kind in TextEncodingKind.values) {
                if (kind.name == value) return kind.displayName;
              }
              return value;
            },
            onChanged: (value) => setState(() => _sourceEncoding = value),
          ),
          _dropdown<TextEncodingKind>(
            label: l10n.tr('convert.encoding.target'),
            value: _targetEncoding,
            items: TextEncodingKind.values,
            labelBuilder: (value) => value.displayName,
            onChanged: (value) => setState(() => _targetEncoding = value),
          ),
          _dropdown<String>(
            label: l10n.tr('convert.encoding.lineEnding'),
            value: _lineEnding,
            items: const <String>['keep', 'lf', 'crlf'],
            labelBuilder: (value) => l10n.tr('convert.encoding.$value'),
            onChanged: (value) => setState(() => _lineEnding = value),
          ),
          Text(l10n.tr('convert.encoding.hint'), style: hintStyle),
        ]);
      case DocumentToolMode.rename:
        content = _withSpacing(<Widget>[
          _textField(
            controller: _renameTemplateController,
            label: l10n.tr('convert.rename.template'),
            enabled: !_processing,
            helper: l10n.tr('convert.rename.templateHint'),
            onChanged: (_) => _invalidateRenamePreview(),
          ),
          _textField(
            controller: _renameRegexController,
            label: l10n.tr('convert.rename.regex'),
            enabled: !_processing,
            helper: l10n.tr('convert.rename.regexHint'),
            onChanged: (_) => _invalidateRenamePreview(),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('convert.rename.transliterate')),
            value: _transliterate,
            onChanged: _processing
                ? null
                : (value) => setState(() {
                    _transliterate = value;
                    _renamePlan = null;
                  }),
          ),
          _textField(
            controller: _renameMetadataController,
            label: l10n.tr('convert.rename.metadata'),
            enabled: !_processing,
            helper: l10n.tr('convert.rename.metadataHint'),
            onChanged: (_) => _invalidateRenamePreview(),
          ),
        ]);
      case DocumentToolMode.mailMerge:
        content = _withSpacing(<Widget>[
          _textField(
            controller: _mailMergeNameController,
            label: l10n.tr('convert.mailMerge.fileNameTemplate'),
            enabled: !_processing,
            hint: l10n.tr('convert.mailMerge.fileNameHint'),
          ),
          _textField(
            controller: _mailMergeSheetController,
            label: l10n.tr('convert.mailMerge.sheet'),
            enabled: !_processing,
          ),
          Text(l10n.tr('convert.mailMerge.hint'), style: hintStyle),
        ]);
      case DocumentToolMode.xlsxDiff:
        content = <Widget>[
          Text(l10n.tr('convert.xlsxDiff.hint'), style: hintStyle),
        ];
      case DocumentToolMode.xlsxMerge:
        content = _withSpacing(<Widget>[
          _dropdown<String>(
            label: l10n.tr('convert.xlsxMerge.strategy'),
            value: _mergeStrategy,
            items: const <String>['appendRows', 'separateSheets', 'replace'],
            labelBuilder: (value) =>
                l10n.tr('convert.xlsxMerge.strategy.$value'),
            onChanged: (value) => setState(() => _mergeStrategy = value),
          ),
          Text(l10n.tr('convert.xlsxMerge.hint'), style: hintStyle),
        ]);
    }

    final children = <Widget>[...content];
    if (_mode == DocumentToolMode.rename) {
      children.add(const SizedBox(height: 12));
      children.add(_buildRenameActions(l10n, theme));
    } else {
      children.add(const SizedBox(height: 16));
      children.add(_buildOutputDirSection(l10n, theme));
      if (queueAsync.hasError) {
        children.add(const SizedBox(height: 12));
        children.add(
          Text(
            l10n.tr(
              'convert.enqueueError',
              params: <String, String>{'error': '${queueAsync.error}'},
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        );
      }
      children.add(const SizedBox(height: 16));
      children.add(_buildRunButton(l10n, canRun, l10n.tr(_mode.actionKey)));
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  List<Widget> _withSpacing(List<Widget> widgets) {
    final result = <Widget>[];
    for (var i = 0; i < widgets.length; i++) {
      if (i > 0) result.add(const SizedBox(height: 12));
      result.add(widgets[i]);
    }
    return result;
  }

  List<Widget> _buildImageConvertOptions(
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    return <Widget>[
      Text(l10n.tr('convert.image.section'), style: theme.textTheme.titleSmall),
      const SizedBox(height: 8),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: <Widget>[
          SizedBox(
            width: 200,
            child: _textField(
              controller: _convertQualityController,
              label: l10n.tr('convert.image.quality'),
              enabled: !_processing,
            ),
          ),
          SizedBox(
            width: 200,
            child: _textField(
              controller: _convertWidthController,
              label: l10n.tr('convert.image.maxWidth'),
              enabled: !_processing,
            ),
          ),
          SizedBox(
            width: 200,
            child: _textField(
              controller: _convertHeightController,
              label: l10n.tr('convert.image.maxHeight'),
              enabled: !_processing,
            ),
          ),
        ],
      ),
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.tr('convert.image.stripMetadata')),
        value: _convertStripMetadata,
        onChanged: _processing
            ? null
            : (value) => setState(() => _convertStripMetadata = value),
      ),
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.tr('convert.image.grayscale')),
        value: _convertGrayscale,
        onChanged: _processing
            ? null
            : (value) => setState(() => _convertGrayscale = value),
      ),
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.tr('convert.image.autoOrient')),
        value: _convertAutoOrient,
        onChanged: _processing
            ? null
            : (value) => setState(() => _convertAutoOrient = value),
      ),
    ];
  }

  Widget _buildBatchPanel(
    AppLocalizations l10n,
    ThemeData theme,
    String? currentTarget,
    List<String> allTargets,
  ) {
    final selected = _setAllTarget != null && allTargets.contains(_setAllTarget)
        ? _setAllTarget!
        : (currentTarget != null && allTargets.contains(currentTarget)
              ? currentTarget
              : allTargets.first);
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SizedBox(
                width: 220,
                child: DropdownButtonFormField<String>(
                  key: const ValueKey<String>('document-tools-set-all-target'),
                  initialValue: selected,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.tr('convert.setAll.title'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: <DropdownMenuItem<String>>[
                    for (final item in allTargets)
                      DropdownMenuItem<String>(
                        value: item,
                        child: Text(
                          item.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _processing
                      ? null
                      : (value) => setState(() => _setAllTarget = value),
                ),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey<String>('document-tools-set-all-apply'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: _processing
                    ? null
                    : () => setState(() {
                        _convertTarget = selected;
                        _setAllTarget = selected;
                      }),
                icon: const Icon(Icons.done_all),
                label: Text(l10n.tr('convert.setAll.apply')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(l10n.tr('convert.setAll.hint'), style: hintStyle),
        ],
      ),
    );
  }

  Widget _buildRunButton(AppLocalizations l10n, bool canRun, String label) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: canRun ? _submit : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
        icon: Icon(
          _processing ? Icons.hourglass_top : Icons.play_arrow_rounded,
        ),
        label: Text(_processing ? l10n.tr('convert.processing') : label),
      ),
    );
  }

  Widget _buildOutputDirSection(AppLocalizations l10n, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Divider(height: 24),
        Text(
          l10n.tr('imageTools.outputDir'),
          style: theme.textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        Text(
          _outputDir ?? l10n.tr('common.outputNearby'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (_canPickDir)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: _processing ? null : _chooseOutputDir,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('imageTools.chooseDir')),
              ),
              if (_outputDir != null)
                TextButton(
                  onPressed: _processing
                      ? null
                      : () => setState(() => _outputDir = null),
                  child: Text(l10n.tr('imageTools.resetDir')),
                ),
            ],
          )
        else
          Text(
            l10n.tr('imageTools.dirUnsupported'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _buildRenameActions(AppLocalizations l10n, ThemeData theme) {
    final plan = _renamePlan;
    final pendingCount = plan == null
        ? 0
        : plan.items
              .where((item) => item.originalPath != item.targetPath)
              .length;
    final canPreview = !_processing && _files.isNotEmpty;
    final canApply = !_processing && plan != null && pendingCount > 0;
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: canPreview ? _previewRename : null,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            icon: const Icon(Icons.visibility_outlined),
            label: Text(l10n.tr('convert.rename.preview')),
          ),
        ),
        if (plan != null) ...<Widget>[
          const SizedBox(height: 16),
          Text(
            l10n.tr('convert.rename.previewTitle'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            l10n.tr(
              'convert.rename.previewCount',
              params: <String, String>{
                'count': '$pendingCount',
                'total': '${plan.items.length}',
              },
            ),
            style: hintStyle,
          ),
          const SizedBox(height: 8),
          for (final item in plan.items) _buildPlanItem(l10n, theme, item),
          const SizedBox(height: 4),
          Text(l10n.tr('convert.rename.previewNote'), style: hintStyle),
        ],
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: canApply ? _applyRename : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            icon: Icon(
              _processing
                  ? Icons.hourglass_top
                  : Icons.drive_file_rename_outline,
            ),
            label: Text(l10n.tr('convert.rename.apply')),
          ),
        ),
      ],
    );
  }

  Widget _buildPlanItem(
    AppLocalizations l10n,
    ThemeData theme,
    RenamePlanItem item,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  item.originalName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.arrow_forward, size: 16),
              ),
              Expanded(
                child: Text(
                  item.newName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: item.changed ? FontWeight.w600 : null,
                  ),
                ),
              ),
            ],
          ),
          if (item.conflict || !item.changed)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                item.conflict
                    ? l10n.tr('convert.rename.conflict')
                    : l10n.tr('convert.rename.unchanged'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: item.conflict
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                l10n.tr('convert.rename.changed'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    String? hint,
    String? helper,
    bool enabled = true,
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<T> items,
    required String Function(T value) labelBuilder,
    required ValueChanged<T> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      key: ValueKey<String>('$label-$value-${items.length}'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      items: <DropdownMenuItem<T>>[
        for (final item in items)
          DropdownMenuItem<T>(
            value: item,
            child: Text(
              labelBuilder(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _processing || items.length <= 1
          ? null
          : (selected) {
              if (selected != null) onChanged(selected);
            },
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    super.key,
    required this.icon,
    required this.background,
    required this.foreground,
    required this.title,
    this.message,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: foreground),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
