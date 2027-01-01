import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/dedup/dhash.dart';
import '../../core/dedup/duplicate_finder.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/ocr/ocr_regions.dart';
import '../../core/ocr/text_layout.dart';
import '../../core/providers.dart';
import '../../core/qr/qr_codec.dart';
import '../../core/search/ocr_models.dart';
import '../../core/storage/app_database.dart';
import '../../engines/ocr/ocr_engine.dart';
import '../../platform/windows_quick_capture.dart';
import '../shell/shell_tab_provider.dart';

/// Режимы OCR-студии.
enum OcrToolMode {
  recognize,
  searchable,
  tables,
  requisites,
  search,
  duplicates,
}

extension on OcrToolMode {
  String get titleKey => switch (this) {
    OcrToolMode.recognize => 'ocr.mode.recognize',
    OcrToolMode.searchable => 'ocr.mode.searchable',
    OcrToolMode.tables => 'ocr.mode.tables',
    OcrToolMode.requisites => 'ocr.mode.requisites',
    OcrToolMode.search => 'ocr.mode.search',
    OcrToolMode.duplicates => 'ocr.mode.duplicates',
  };

  String get descKey => switch (this) {
    OcrToolMode.recognize => 'ocr.mode.recognize.desc',
    OcrToolMode.searchable => 'ocr.mode.searchable.desc',
    OcrToolMode.tables => 'ocr.mode.tables.desc',
    OcrToolMode.requisites => 'ocr.mode.requisites.desc',
    OcrToolMode.search => 'ocr.mode.search.desc',
    OcrToolMode.duplicates => 'ocr.mode.duplicates.desc',
  };

  IconData get icon => switch (this) {
    OcrToolMode.recognize => Icons.text_fields,
    OcrToolMode.searchable => Icons.picture_as_pdf_outlined,
    OcrToolMode.tables => Icons.table_chart_outlined,
    OcrToolMode.requisites => Icons.receipt_long_outlined,
    OcrToolMode.search => Icons.manage_search,
    OcrToolMode.duplicates => Icons.collections_outlined,
  };

  String? get actionKey => switch (this) {
    OcrToolMode.recognize => 'ocr.action.recognize',
    OcrToolMode.searchable => 'ocr.action.searchable',
    OcrToolMode.tables => 'ocr.action.tables',
    OcrToolMode.requisites => 'ocr.action.requisites',
    _ => null,
  };

  String? get jobKind => switch (this) {
    OcrToolMode.recognize => 'ocr.recognize',
    OcrToolMode.searchable => 'ocr.searchablePdf',
    OcrToolMode.tables => 'ocr.tables',
    OcrToolMode.requisites => 'ocr.requisites',
    _ => null,
  };

  bool get showsExtractRequisites =>
      this == OcrToolMode.recognize || this == OcrToolMode.searchable;

  bool get showsIndex =>
      this == OcrToolMode.recognize || this == OcrToolMode.searchable;
}

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

const List<String> _imageExtensions = <String>[
  'png',
  'jpg',
  'jpeg',
  'webp',
  'bmp',
  'tif',
  'tiff',
  'gif',
];

bool _isImagePath(String path) => _imageExtensions.contains(
  p.extension(path).replaceFirst('.', '').toLowerCase(),
);

bool _isPdfPath(String path) => p.extension(path).toLowerCase() == '.pdf';

/// OCR-студия OmniForge (SPEC Этап 4): распознавание текста, Searchable PDF,
/// таблицы XLSX/CSV, реквизиты `.omniforge.json`, полнотекстовый поиск FTS5,
/// поиск визуальных дубликатов по dHash и быстрый захват экрана/буфера Windows.
class OcrToolsScreen extends ConsumerStatefulWidget {
  const OcrToolsScreen({super.key, this.initialFiles = const <String>[]});

  /// Предзаполненный список файлов (используется тестами и переходами).
  final List<String> initialFiles;

  @override
  ConsumerState<OcrToolsScreen> createState() => _OcrToolsScreenState();
}

class _OcrToolsScreenState extends ConsumerState<OcrToolsScreen> {
  final TextEditingController _maxSideLenController = TextEditingController(
    text: '2048',
  );
  final TextEditingController _dpiController = TextEditingController(
    text: '200',
  );
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _screenHotkeyController = TextEditingController(
    text: 'Ctrl+Shift+O',
  );
  final TextEditingController _clipboardHotkeyController =
      TextEditingController(text: 'Ctrl+Shift+I');
  final TextEditingController _ignoreTopController = TextEditingController(
    text: '0',
  );
  final TextEditingController _ignoreBottomController = TextEditingController(
    text: '0',
  );
  final TextEditingController _ignoreRegionsController =
      TextEditingController();

  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};

  OcrToolMode _mode = OcrToolMode.recognize;
  OcrLanguage _language = OcrLanguage.mixed;
  String? _customModelPath;
  String? _customKeysPath;
  bool _customPicking = false;
  bool _doAngle = false;
  bool _preprocess = false;
  bool _forceOcr = false;
  bool _skipPagesWithText = true;
  bool _exportJsonl = false;
  bool _txtPerFile = false;
  String _layout = OcrTextLayoutMode.autoId;
  bool _extractRequisites = true;
  bool _index = true;
  bool _exportDocx = false;
  String? _outputDir;
  bool _processing = false;

  bool _searching = false;
  List<OcrSearchHit>? _searchResults;
  String? _searchError;
  String? _searchNote;

  bool _findingDuplicates = false;
  int _sensitivity = DHash.defaultSensitivity;
  List<List<DHashEntry>>? _duplicateGroups;
  String? _duplicatesErrors;

  bool _quickBusy = false;
  String _quickStatus = '';
  String _hotkeysStatus = '';
  StreamSubscription<String>? _hotkeySubscription;
  StreamSubscription<Job>? _terminalSubscription;
  JobQueueService? _terminalQueue;

  @override
  void initState() {
    super.initState();
    _appendPaths(widget.initialFiles);
    final capture = ref.read(windowsQuickCaptureProvider);
    if (capture.isSupported) {
      _hotkeySubscription = capture.hotkeys.listen(_handleHotkey);
    }
  }

  @override
  void dispose() {
    unawaited(_hotkeySubscription?.cancel());
    unawaited(_terminalSubscription?.cancel());
    _terminalSubscription = null;
    _terminalQueue = null;
    _maxSideLenController.dispose();
    _dpiController.dispose();
    _searchController.dispose();
    _screenHotkeyController.dispose();
    _clipboardHotkeyController.dispose();
    _ignoreTopController.dispose();
    _ignoreBottomController.dispose();
    _ignoreRegionsController.dispose();
    super.dispose();
  }

  String _keyFor(String path) {
    final normalized = p.normalize(File(path).absolute.path);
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

  void _selectMode(OcrToolMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _searchError = null;
    });
  }

  Future<void> _pickFiles() async {
    final l10n = AppLocalizations.of(context);
    try {
      final allowed = _mode == OcrToolMode.duplicates
          ? _imageExtensions
          : <String>[..._imageExtensions, 'pdf'];
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('ocr.filesTitle'),
        type: FileType.custom,
        allowedExtensions: allowed,
      );
      final paths = selected
          .map((file) => file.path)
          .whereType<String>()
          .toList(growable: false);
      if (!mounted) return;
      final added = _appendPaths(paths);
      if (added > 0) {
        setState(() {});
        _showSnack(
          l10n.tr(
            'ocr.addedFiles',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr('ocr.pickError', params: <String, String>{'error': '$error'}),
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
        l10n.tr('ocr.pickError', params: <String, String>{'error': '$error'}),
      );
    }
  }

  void _clearFiles() {
    if (_files.isEmpty) return;
    setState(() {
      _files.clear();
      _fileKeys.clear();
      _duplicateGroups = null;
      _duplicatesErrors = null;
    });
  }

  void _removeFile(String path) {
    setState(() {
      _files.remove(path);
      _fileKeys.remove(_keyFor(path));
      _duplicateGroups = null;
      _duplicatesErrors = null;
    });
  }

  int _readInt(
    TextEditingController controller,
    String label,
    int min,
    int max,
  ) {
    final raw = controller.text.trim();
    final value = int.tryParse(raw);
    if (value == null || value < min || value > max) {
      throw _ValidationError('$label: $min…$max');
    }
    return value;
  }

  ({int maxSideLen, int dpi}) _readNumericSettings(AppLocalizations l10n) {
    return (
      maxSideLen: _readInt(
        _maxSideLenController,
        l10n.tr('ocr.maxSideLen'),
        640,
        4096,
      ),
      dpi: _readInt(_dpiController, l10n.tr('ocr.dpi'), 72, 600),
    );
  }

  ({
    String layout,
    List<Map<String, Object?>> ignoreRegions,
    double ignoreTop,
    double ignoreBottom,
  })
  _readAdvancedOcrSettings(AppLocalizations l10n) {
    try {
      final top = parseOcrIgnorePercent(
        _ignoreTopController.text,
        name: 'ignoreTopPercent',
      );
      final bottom = parseOcrIgnorePercent(
        _ignoreBottomController.text,
        name: 'ignoreBottomPercent',
      );
      final regions = parseOcrIgnoreRegions(_ignoreRegionsController.text);
      return (
        layout: _layout,
        ignoreRegions: <Map<String, Object?>>[
          for (final region in regions) region.toJson(),
        ],
        ignoreTop: top,
        ignoreBottom: bottom,
      );
    } on FormatException catch (error) {
      throw _ValidationError(
        l10n.tr(
          'ocr.ignore.invalid',
          params: <String, String>{'error': error.message},
        ),
      );
    }
  }

  OcrOptions _buildOptions(AppLocalizations l10n) {
    final settings = _readNumericSettings(l10n);
    return OcrOptions(
      language: _language,
      maxSideLen: settings.maxSideLen,
      doAngle: _doAngle,
      timeout: const Duration(seconds: 60),
      customModelPath: _language == OcrLanguage.custom
          ? _customModelPath
          : null,
      customKeysPath: _language == OcrLanguage.custom ? _customKeysPath : null,
    );
  }

  String _languageCode(OcrLanguage language) => switch (language) {
    OcrLanguage.cyrillic => 'cyrillic',
    OcrLanguage.english => 'english',
    OcrLanguage.mixed => 'mixed',
    OcrLanguage.custom => 'custom',
  };

  Future<void> _pickCustomOcrFile({required bool model}) async {
    if (_customPicking) return;
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr(
          model ? 'ocr.customPickModel' : 'ocr.customPickKeys',
        ),
        type: FileType.custom,
        allowedExtensions: <String>[model ? 'onnx' : 'txt'],
      );
      String? path;
      for (final file in selected) {
        final candidate = file.path?.trim();
        if (candidate != null && candidate.isNotEmpty) {
          path = candidate;
          break;
        }
      }
      if (path == null || !mounted) return;
      final source = File(path);
      if (!await source.exists()) {
        _showSnack(l10n.tr('ocr.customFileMissing'));
        return;
      }
      final stat = await source.stat();
      final maxMb = model ? 512 : 10;
      if (stat.size <= 0) {
        _showSnack(l10n.tr('ocr.customEmptyFile'));
        return;
      }
      if (stat.size > maxMb * 1024 * 1024) {
        _showSnack(
          l10n.tr(
            'ocr.customTooLarge',
            params: <String, String>{'max': '$maxMb'},
          ),
        );
        return;
      }
      setState(() => _customPicking = true);
      final appPaths = ref.read(appPathsProvider);
      final dir = Directory(p.join(appPaths.dataDir.path, 'custom_ocr'));
      await dir.create(recursive: true);
      final target = File(
        p.join(dir.path, model ? 'custom_rec.onnx' : 'custom_keys.txt'),
      );
      final temp = File(
        '${target.path}.tmp_${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        await source.copy(temp.path);
        if (await target.exists()) await target.delete();
        await temp.rename(target.path);
      } finally {
        if (await temp.exists()) {
          try {
            await temp.delete();
          } on Object catch (error) {
            AppLogger.debug('ocr', 'Очистка временного файла OCR: $error');
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _customPicking = false;
        if (model) {
          _customModelPath = target.path;
        } else {
          _customKeysPath = target.path;
        }
      });
      _showSnack(
        l10n.tr(
          'ocr.customPicked',
          params: <String, String>{'name': p.basename(path)},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _customPicking = false);
      _showSnack(
        l10n.tr('ocr.pickError', params: <String, String>{'error': '$error'}),
      );
    }
  }

  void _ensureTerminalListener(JobQueueService queue) {
    if (identical(_terminalQueue, queue) && _terminalSubscription != null) {
      return;
    }
    unawaited(_terminalSubscription?.cancel());
    _terminalQueue = queue;
    _terminalSubscription = queue.terminalJobs.listen(_handleTerminalJob);
  }

  void _handleTerminalJob(Job job) {
    if (!mounted) return;
    if (job.kind != 'ocr.searchablePdf' || job.status != JobStatus.done) {
      return;
    }
    final raw = job.outputJson;
    if (raw == null || raw.trim().isEmpty) return;
    final Map<String, Object?> metrics;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final rawMetrics = decoded['metrics'];
      if (rawMetrics is! Map) return;
      metrics = rawMetrics.map((key, value) => MapEntry('$key', value));
    } on Object catch (error) {
      AppLogger.debug(
        'ocr',
        'Не удалось разобрать метрики Searchable PDF: $error',
      );
      return;
    }
    final mode = metrics['searchable_pdf_mode'];
    if (mode is! String || mode.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final modeLabel = const <String>['copy', 'overlay', 'raster'].contains(mode)
        ? l10n.tr('ocr.searchable.mode.$mode')
        : mode;
    final summary = l10n.tr(
      'ocr.searchable.summary',
      params: <String, String>{
        'mode': modeLabel,
        'preserved': '${metrics['preserved_pages'] ?? 0}',
        'rasterized': '${metrics['rasterized_pages'] ?? 0}',
      },
    );
    final fullyRasterized = metrics['searchablePdfRasterized'] == true;
    _showSnack(
      fullyRasterized
          ? '$summary ${l10n.tr('ocr.searchable.rasterWarning')}'
          : summary,
    );
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    if (_files.isEmpty) {
      _showSnack(l10n.tr('ocr.needFiles'));
      return;
    }
    if (_language == OcrLanguage.custom &&
        (_customModelPath == null || _customKeysPath == null)) {
      _showSnack(l10n.tr('ocr.customNeedFiles'));
      return;
    }
    final kind = _mode.jobKind;
    if (kind == null) return;
    final ({int maxSideLen, int dpi}) settings;
    final ({
      String layout,
      List<Map<String, Object?>> ignoreRegions,
      double ignoreTop,
      double ignoreBottom,
    })
    advanced;
    try {
      settings = _readNumericSettings(l10n);
      advanced = _readAdvancedOcrSettings(l10n);
    } on _ValidationError catch (error) {
      _showSnack(
        l10n.tr(
          'ocr.validation',
          params: <String, String>{'error': error.message},
        ),
      );
      return;
    }
    setState(() => _processing = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      _ensureTerminalListener(queue);
      var queued = 0;
      for (final path in _files) {
        final input = <String, Object?>{
          'source': path,
          if (_outputDir != null) 'outputDir': _outputDir,
          'language': _languageCode(_language),
          if (_language == OcrLanguage.custom) ...<String, Object?>{
            'customModel': _customModelPath,
            'customKeys': _customKeysPath,
          },
          'maxSideLen': settings.maxSideLen,
          'doAngle': _doAngle,
          'preprocess': _preprocess,
          'dpi': settings.dpi,
          'forceOcr': _forceOcr,
          'skipPagesWithText': _skipPagesWithText,
          if (_mode == OcrToolMode.recognize) ...<String, Object?>{
            'jsonl': _exportJsonl,
            'txtPerFile': _txtPerFile,
          },
          if (_mode.showsExtractRequisites)
            'extractRequisites': _extractRequisites,
          if (_mode.showsIndex) 'index': _index,
          'docx': _exportDocx,
          if (advanced.layout != OcrTextLayoutMode.autoId)
            'layout': advanced.layout,
          if (advanced.ignoreRegions.isNotEmpty)
            'ignoreRegions': advanced.ignoreRegions,
          if (advanced.ignoreTop > 0) 'ignoreTopPercent': advanced.ignoreTop,
          if (advanced.ignoreBottom > 0)
            'ignoreBottomPercent': advanced.ignoreBottom,
        };
        await queue.enqueue(JobRequest(kind: kind, input: input));
        queued++;
      }
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'ocr.batchQueued',
          params: <String, String>{'count': '$queued'},
        ),
        action: SnackBarAction(
          label: l10n.tr('ocr.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'ocr.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  /* --------------------------------------------------------- поиск по FTS5 */

  Future<void> _runSearch() async {
    final l10n = AppLocalizations.of(context);
    final query = _searchController.text.trim();
    if (_searching) return;
    if (query.isEmpty) {
      setState(() {
        _searchResults = const <OcrSearchHit>[];
        _searchError = null;
        _searchNote = l10n.tr('ocr.search.empty');
      });
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
      _searchNote = null;
    });
    try {
      final database = await ref.read(databaseProvider.future);
      final results = await database.searchOcrDocuments(query, limit: 50);
      if (!mounted) return;
      setState(() {
        _searchResults = results;
        _searchNote = results.isEmpty ? l10n.tr('ocr.search.empty') : null;
        _searching = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _searchError = l10n.tr(
          'ocr.search.error',
          params: <String, String>{'error': '$error'},
        );
        _searching = false;
      });
    }
  }

  /* ------------------------------------------------------- дубликаты dHash */

  Future<void> _findDuplicates() async {
    final l10n = AppLocalizations.of(context);
    final paths = _files.where(_isImagePath).toList(growable: false);
    if (paths.length < 2) {
      _showSnack(l10n.tr('ocr.duplicates.needFiles'));
      return;
    }
    setState(() {
      _findingDuplicates = true;
      _duplicateGroups = null;
      _duplicatesErrors = null;
    });
    final entries = <DHashEntry>[];
    final errors = <String>[];
    try {
      final database = await ref.read(databaseProvider.future);
      for (final path in paths) {
        final name = p.basename(path);
        final file = File(path);
        try {
          final bytes = await file.readAsBytes();
          final image = img.decodeImage(bytes);
          if (image == null) {
            errors.add(
              l10n.tr(
                'ocr.duplicates.readError',
                params: <String, String>{
                  'path': name,
                  'error': 'декодирование не удалось',
                },
              ),
            );
            continue;
          }
          final entry = DuplicateFinder.entryFromImage(
            path: path,
            image: image,
          );
          entries.add(entry);
          final stat = await file.stat();
          final sha256 = await ref
              .read(tempFileManagerProvider)
              .sha256OfFile(file);
          await database.putCachedHash(
            path: p.normalize(file.absolute.path),
            size: stat.size,
            mtimeMs: stat.modified.millisecondsSinceEpoch,
            sha256: sha256,
            phash: DHash.toHex(entry.hash),
          );
        } on Object catch (error) {
          errors.add(
            l10n.tr(
              'ocr.duplicates.readError',
              params: <String, String>{'path': name, 'error': '$error'},
            ),
          );
        }
      }
      final finder = DuplicateFinder(sensitivity: _sensitivity);
      final groups = finder.findSimilarGroups(entries);
      if (!mounted) return;
      setState(() {
        _findingDuplicates = false;
        _duplicateGroups = groups;
        _duplicatesErrors = errors.isEmpty ? null : errors.join('\n');
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _findingDuplicates = false;
        _duplicatesErrors = l10n.tr(
          'ocr.duplicates.readError',
          params: <String, String>{'path': _files.first, 'error': '$error'},
        );
      });
    }
  }

  /* ---------------------------------------------------------- быстрый захват */

  void _handleHotkey(String id) {
    if (!mounted) return;
    if (id == 'screenOcr') {
      unawaited(_captureScreen());
    } else if (id == 'clipboardOcr') {
      unawaited(_clipboardFromClipboard());
    }
  }

  Future<void> _captureScreen() async {
    final capture = ref.read(windowsQuickCaptureProvider);
    final l10n = AppLocalizations.of(context);
    if (!capture.isSupported) {
      _showSnack(l10n.tr('ocr.quick.windowsOnly'));
      return;
    }
    await _runQuickCapture(() async {
      final shot = await capture.captureRegion();
      if (shot == null || shot.isEmpty) return;
      await _recognizeQuickBytes(shot.toPng(), 'screen');
    });
  }

  Future<void> _clipboardFromClipboard() async {
    final capture = ref.read(windowsQuickCaptureProvider);
    final l10n = AppLocalizations.of(context);
    if (!capture.isSupported) {
      _showSnack(l10n.tr('ocr.quick.windowsOnly'));
      return;
    }
    await _runQuickCapture(() async {
      QuickCapturedImage? image;
      try {
        image = await capture.readClipboardImage();
      } on QuickCaptureException catch (error) {
        if (error.code != 'UNSUPPORTED_CLIPBOARD_IMAGE') rethrow;
      }
      if (image != null && image.isNotEmpty) {
        await _recognizeQuickBytes(image.toPng(), 'clipboard');
        return;
      }
      final files = await capture.readClipboardFiles();
      final images = files.where(_isImagePath).toList(growable: false);
      if (images.isEmpty) {
        if (mounted) {
          setState(() => _quickStatus = l10n.tr('ocr.quick.noImageFiles'));
        }
        return;
      }
      await _recognizeQuickFile(File(images.first));
    });
  }

  Future<void> _runQuickCapture(Future<void> Function() action) async {
    if (_quickBusy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _quickBusy = true;
      _quickStatus = l10n.tr('ocr.quick.recognizing');
    });
    try {
      await action();
      if (mounted && _quickStatus == l10n.tr('ocr.quick.recognizing')) {
        setState(() => _quickStatus = '');
      }
    } on _ValidationError catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'ocr.validation',
        params: <String, String>{'error': error.message},
      );
      setState(() => _quickStatus = message);
      _showSnack(message);
    } on QuickCaptureException catch (error) {
      if (!mounted) return;
      setState(() {
        _quickStatus = l10n.tr(
          'ocr.quick.captureError',
          params: <String, String>{'error': error.message},
        );
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _quickStatus = l10n.tr(
          'ocr.quick.captureError',
          params: <String, String>{'error': '$error'},
        );
      });
    } finally {
      if (mounted) setState(() => _quickBusy = false);
    }
  }

  Future<void> _recognizeQuickBytes(Uint8List bytes, String key) async {
    final l10n = AppLocalizations.of(context);
    final engine = ref.read(ocrEngineProvider);
    if (!engine.isInstalled) {
      if (mounted) {
        setState(() => _quickStatus = l10n.tr('ocr.engineUnavailable'));
      }
      return;
    }
    final options = _buildOptions(l10n);
    final temp = ref.read(tempFileManagerProvider);
    final workspace = await temp.createJob(
      'quick_${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      final file = File(p.join(workspace.inputDir.path, '$key.png'));
      await file.writeAsBytes(bytes, flush: true);
      await _recognizeQuickFile(file, options: options);
    } finally {
      await temp.wipeJob(workspace);
    }
  }

  Future<void> _recognizeQuickFile(File file, {OcrOptions? options}) async {
    final l10n = AppLocalizations.of(context);
    final engine = ref.read(ocrEngineProvider);
    if (!engine.isInstalled) {
      if (mounted) {
        setState(() => _quickStatus = l10n.tr('ocr.engineUnavailable'));
      }
      return;
    }
    // Быстрый захват поддерживает и QR-коды (декодирование без OCR).
    String? qrText;
    try {
      qrText = await QrCodec.decodeImageFile(file);
    } on Object catch (error) {
      AppLogger.debug('ocr', 'QR при быстром захвате: $error');
    }
    if (qrText != null && qrText.trim().isNotEmpty) {
      if (!mounted) return;
      setState(() => _quickStatus = '');
      await _showQuickResult(qrText.trim());
      return;
    }
    final result = await engine.recognizeImage(
      file,
      options: options ?? _buildOptions(l10n),
    );
    final text = TextLayoutEngine.reflow(result);
    if (!mounted) return;
    setState(() => _quickStatus = '');
    await _showQuickResult(text);
  }

  Future<void> _showQuickResult(String text) async {
    final l10n = AppLocalizations.of(context);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(l10n.tr('ocr.quick.resultTitle')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 380),
            child: SingleChildScrollView(
              child: SelectableText(
                text.trim().isEmpty ? l10n.tr('ocr.quick.emptyText') : text,
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.tr('common.close')),
            ),
            FilledButton.icon(
              onPressed: text.trim().isEmpty
                  ? null
                  : () async {
                      try {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (mounted) {
                          messenger
                            ..removeCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(l10n.tr('ocr.quick.copied')),
                              ),
                            );
                        }
                      } on Object catch (error) {
                        if (mounted) {
                          messenger
                            ..removeCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n.tr(
                                    'ocr.quick.copyError',
                                    params: <String, String>{'error': '$error'},
                                  ),
                                ),
                              ),
                            );
                        }
                      }
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    },
              icon: const Icon(Icons.copy_all_outlined),
              label: Text(l10n.tr('ocr.quick.copy')),
            ),
          ],
        );
      },
    );
  }

  Future<void> _applyHotkeys() async {
    final l10n = AppLocalizations.of(context);
    final capture = ref.read(windowsQuickCaptureProvider);
    if (!capture.isSupported) {
      _showSnack(l10n.tr('ocr.quick.windowsOnly'));
      return;
    }
    QuickCaptureHotkey? screen;
    QuickCaptureHotkey? clipboard;
    try {
      final screenText = _screenHotkeyController.text.trim();
      final clipboardText = _clipboardHotkeyController.text.trim();
      if (screenText.isNotEmpty) screen = QuickCaptureHotkey.parse(screenText);
      if (clipboardText.isNotEmpty) {
        clipboard = QuickCaptureHotkey.parse(clipboardText);
      }
    } on FormatException catch (error) {
      final message = l10n.tr(
        'ocr.quick.hotkeysInvalid',
        params: <String, String>{'error': '$error'},
      );
      setState(() => _hotkeysStatus = message);
      _showSnack(message);
      return;
    }
    if (screen == null && clipboard == null) {
      final message = l10n.tr(
        'ocr.quick.hotkeysInvalid',
        params: <String, String>{'error': l10n.tr('ocr.quick.hotkeysFormat')},
      );
      setState(() => _hotkeysStatus = message);
      _showSnack(message);
      return;
    }
    try {
      final result = await capture.configureHotkeys(
        screenOcr: screen,
        clipboardOcr: clipboard,
      );
      if (!mounted) return;
      if (result.ok) {
        final labels = <String>[
          if (screen != null) screen.displayLabel,
          if (clipboard != null) clipboard.displayLabel,
        ];
        setState(() {
          _hotkeysStatus = l10n.tr(
            'ocr.quick.hotkeysOn',
            params: <String, String>{'list': labels.join(', ')},
          );
        });
        _showSnack(l10n.tr('ocr.quick.hotkeysApplied'));
      } else {
        final failedName = switch (result.failed) {
          'screenOcr' => l10n.tr('ocr.quick.screenHotkey'),
          'clipboardOcr' => l10n.tr('ocr.quick.clipboardHotkey'),
          _ => result.failed ?? '?',
        };
        final message = l10n.tr(
          'ocr.quick.hotkeysError',
          params: <String, String>{
            'failed': failedName,
            'code': '${result.error ?? 0}',
          },
        );
        setState(() => _hotkeysStatus = message);
        _showSnack(message);
      }
    } on QuickCaptureException catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'ocr.quick.hotkeysInvalid',
        params: <String, String>{'error': error.message},
      );
      setState(() => _hotkeysStatus = message);
      _showSnack(message);
    }
  }

  Future<void> _clearHotkeys() async {
    final l10n = AppLocalizations.of(context);
    final capture = ref.read(windowsQuickCaptureProvider);
    if (!capture.isSupported) return;
    try {
      await capture.clearHotkeys();
      if (!mounted) return;
      setState(() => _hotkeysStatus = l10n.tr('ocr.quick.hotkeysCleared'));
      _showSnack(l10n.tr('ocr.quick.hotkeysCleared'));
    } on QuickCaptureException catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'ocr.quick.captureError',
          params: <String, String>{'error': error.message},
        ),
      );
    }
  }

  /* ------------------------------------------------------------------ build */

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final engine = ref.watch(ocrEngineProvider);
    final queueAsync = ref.watch(jobQueueProvider);
    final capture = ref.watch(windowsQuickCaptureProvider);
    final canRun =
        engine.isInstalled &&
        !_processing &&
        queueAsync.hasValue &&
        _files.isNotEmpty &&
        _mode.jobKind != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('ocr.title')),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openJobs,
            icon: const Icon(Icons.queue_outlined),
            label: Text(l10n.tr('ocr.openJobs')),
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
                  l10n.tr('ocr.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('ocr.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                _buildQuickCaptureCard(l10n, theme, capture),
                const SizedBox(height: 12),
                _buildModeSelector(l10n, theme),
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
                if (_mode == OcrToolMode.search)
                  _buildSearchCard(l10n, theme)
                else ...<Widget>[
                  _buildFilesCard(l10n, theme),
                  const SizedBox(height: 12),
                  if (_mode == OcrToolMode.duplicates)
                    _buildDuplicatesCard(l10n, theme)
                  else ...<Widget>[
                    _buildOptionsCard(l10n, theme, engine, queueAsync),
                    const SizedBox(height: 12),
                    _buildRunRow(l10n, theme, canRun, queueAsync),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickCaptureCard(
    AppLocalizations l10n,
    ThemeData theme,
    WindowsQuickCapture capture,
  ) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        leading: const Icon(Icons.bolt_outlined),
        title: Text(l10n.tr('ocr.quick.title')),
        subtitle: Text(
          capture.isSupported
              ? l10n.tr('ocr.quick.hotkeysFormat')
              : l10n.tr('ocr.quick.windowsOnly'),
          style: theme.textTheme.bodySmall,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!capture.isSupported)
            Text(
              l10n.tr('ocr.quick.windowsOnly'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else ...<Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _quickBusy ? null : _captureScreen,
                  icon: const Icon(Icons.crop_free),
                  label: Text(l10n.tr('ocr.quick.screen')),
                ),
                FilledButton.tonalIcon(
                  onPressed: _quickBusy ? null : _clipboardFromClipboard,
                  icon: const Icon(Icons.content_paste_go_outlined),
                  label: Text(l10n.tr('ocr.quick.clipboard')),
                ),
              ],
            ),
            if (_quickBusy) ...<Widget>[
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_top, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('ocr.quick.recognizing')),
                ],
              ),
            ],
            if (_quickStatus.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _quickStatus,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              l10n.tr('ocr.quick.hotkeys'),
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final fields = <Widget>[
                  TextField(
                    controller: _screenHotkeyController,
                    enabled: !_quickBusy,
                    decoration: InputDecoration(
                      labelText: l10n.tr('ocr.quick.screenHotkey'),
                      helperText: l10n.tr('ocr.quick.hotkeysFormat'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  TextField(
                    controller: _clipboardHotkeyController,
                    enabled: !_quickBusy,
                    decoration: InputDecoration(
                      labelText: l10n.tr('ocr.quick.clipboardHotkey'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ];
                if (constraints.maxWidth >= 560) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: fields[0]),
                      const SizedBox(width: 12),
                      Expanded(child: fields[1]),
                    ],
                  );
                }
                return Column(
                  children: <Widget>[
                    fields[0],
                    const SizedBox(height: 12),
                    fields[1],
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: _quickBusy ? null : _applyHotkeys,
                  icon: const Icon(Icons.keyboard_outlined),
                  label: Text(l10n.tr('ocr.quick.applyHotkeys')),
                ),
                OutlinedButton.icon(
                  onPressed: _quickBusy ? null : _clearHotkeys,
                  icon: const Icon(Icons.keyboard_hide_outlined),
                  label: Text(l10n.tr('ocr.quick.clearHotkeys')),
                ),
              ],
            ),
            if (_hotkeysStatus.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _hotkeysStatus,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildModeSelector(AppLocalizations l10n, ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final mode in OcrToolMode.values)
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
    final acceptLabel = _mode == OcrToolMode.duplicates
        ? l10n.tr('ocr.duplicates.manual')
        : l10n.tr('ocr.filesHint');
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
                    l10n.tr('ocr.filesTitle'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Text(
                  l10n.tr(
                    'ocr.filesSelected',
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
              acceptLabel,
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
                  onPressed: _processing || _findingDuplicates
                      ? null
                      : _pickFiles,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(l10n.tr('ocr.addFiles')),
                ),
                if (_files.isNotEmpty)
                  TextButton.icon(
                    onPressed: _processing || _findingDuplicates
                        ? null
                        : _clearFiles,
                    icon: const Icon(Icons.clear_all),
                    label: Text(l10n.tr('ocr.clearFiles')),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l10n.tr('ocr.noFiles'),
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
                  leading: Icon(
                    _isPdfPath(path)
                        ? Icons.picture_as_pdf_outlined
                        : Icons.image_outlined,
                  ),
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
                    tooltip: l10n.tr('ocr.removeFile'),
                    onPressed: _processing || _findingDuplicates
                        ? null
                        : () => _removeFile(path),
                    icon: const Icon(Icons.close),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionsCard(
    AppLocalizations l10n,
    ThemeData theme,
    OcrEngine engine,
    AsyncValue<JobQueueService> queueAsync,
  ) {
    final showDpi = _mode == OcrToolMode.searchable || _files.any(_isPdfPath);
    final disabled = _processing;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (!engine.isInstalled) ...<Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.warning_amber_rounded,
                      color: theme.colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            l10n.tr('ocr.engineUnavailable'),
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.tr('ocr.engineUnavailableHint'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            DropdownButtonFormField<OcrLanguage>(
              key: ValueKey<String>('ocr-language-$_language'),
              initialValue: _language,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: l10n.tr('ocr.language'),
                border: const OutlineInputBorder(),
              ),
              items: <DropdownMenuItem<OcrLanguage>>[
                for (final language in OcrLanguage.values)
                  DropdownMenuItem<OcrLanguage>(
                    value: language,
                    child: Text(
                      l10n.tr(switch (language) {
                        OcrLanguage.mixed => 'ocr.lang.mixed',
                        OcrLanguage.cyrillic => 'ocr.lang.cyrillic',
                        OcrLanguage.english => 'ocr.lang.english',
                        OcrLanguage.custom => 'ocr.lang.custom',
                      }),
                    ),
                  ),
              ],
              onChanged: disabled
                  ? null
                  : (value) {
                      if (value != null) setState(() => _language = value);
                    },
            ),
            if (_language == OcrLanguage.custom) ...<Widget>[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr('ocr.customModel'),
                      style: theme.textTheme.labelLarge,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _customModelPath == null
                          ? l10n.tr('ocr.customNotSelected')
                          : p.basename(_customModelPath!),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: const ValueKey<String>('ocr-pick-custom-model'),
                      onPressed: disabled || _customPicking
                          ? null
                          : () => _pickCustomOcrFile(model: true),
                      icon: const Icon(Icons.upload_file_outlined),
                      label: Text(l10n.tr('ocr.customPickModel')),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.tr('ocr.customKeys'),
                      style: theme.textTheme.labelLarge,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _customKeysPath == null
                          ? l10n.tr('ocr.customNotSelected')
                          : p.basename(_customKeysPath!),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: const ValueKey<String>('ocr-pick-custom-keys'),
                      onPressed: disabled || _customPicking
                          ? null
                          : () => _pickCustomOcrFile(model: false),
                      icon: const Icon(Icons.text_snippet_outlined),
                      label: Text(l10n.tr('ocr.customPickKeys')),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final maxSideField = TextField(
                  controller: _maxSideLenController,
                  enabled: !disabled,
                  keyboardType: TextInputType.number,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    labelText: l10n.tr('ocr.maxSideLen'),
                    helperText: '640…4096',
                    border: const OutlineInputBorder(),
                  ),
                );
                final dpiField = TextField(
                  controller: _dpiController,
                  enabled: !disabled,
                  keyboardType: TextInputType.number,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    labelText: l10n.tr('ocr.dpi'),
                    helperText: '72…600',
                    border: const OutlineInputBorder(),
                  ),
                );
                if (constraints.maxWidth >= 480) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: maxSideField),
                      if (showDpi) ...<Widget>[
                        const SizedBox(width: 12),
                        Expanded(child: dpiField),
                      ],
                    ],
                  );
                }
                return Column(
                  children: <Widget>[
                    maxSideField,
                    if (showDpi) ...<Widget>[
                      const SizedBox(height: 12),
                      dpiField,
                    ],
                  ],
                );
              },
            ),
            if (_mode.jobKind != null) ...<Widget>[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey<String>('ocr-layout-$_layout'),
                initialValue: _layout,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('ocr.layout.label'),
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final id in <String>[
                    OcrTextLayoutMode.autoId,
                    ...OcrTextLayoutMode.values.map((mode) => mode.id),
                  ])
                    DropdownMenuItem<String>(
                      value: id,
                      child: Text(l10n.tr('ocr.layout.$id')),
                    ),
                ],
                onChanged: disabled
                    ? null
                    : (value) {
                        if (value != null) setState(() => _layout = value);
                      },
              ),
            ],
            const SizedBox(height: 8),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('ocr.doAngle')),
              value: _doAngle,
              onChanged: disabled
                  ? null
                  : (value) => setState(() => _doAngle = value),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('ocr.preprocess')),
              value: _preprocess,
              onChanged: disabled
                  ? null
                  : (value) => setState(() => _preprocess = value),
            ),
            if (_mode.jobKind != null) ...<Widget>[
              SwitchListTile(
                key: const ValueKey<String>('ocr-force-all-pages'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('ocr.forceOcr')),
                subtitle: Text(l10n.tr('ocr.forceOcrHint')),
                value: _forceOcr,
                onChanged: disabled
                    ? null
                    : (value) => setState(() => _forceOcr = value),
              ),
              SwitchListTile(
                key: const ValueKey<String>('ocr-skip-text-pages'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('ocr.skipPagesWithText')),
                subtitle: Text(
                  l10n.tr(
                    _forceOcr
                        ? 'ocr.skipPagesWithTextDisabledHint'
                        : 'ocr.skipPagesWithTextHint',
                  ),
                ),
                value: _skipPagesWithText,
                onChanged: disabled || _forceOcr
                    ? null
                    : (value) => setState(() => _skipPagesWithText = value),
              ),
              if (_mode == OcrToolMode.recognize) ...<Widget>[
                SwitchListTile(
                  key: const ValueKey<String>('ocr-export-jsonl'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.tr('ocr.exportJsonl')),
                  subtitle: Text(l10n.tr('ocr.exportJsonlHint')),
                  value: _exportJsonl,
                  onChanged: disabled
                      ? null
                      : (value) => setState(() => _exportJsonl = value),
                ),
                SwitchListTile(
                  key: const ValueKey<String>('ocr-txt-per-page'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.tr('ocr.txtPerFile')),
                  subtitle: Text(l10n.tr('ocr.txtPerFileHint')),
                  value: _txtPerFile,
                  onChanged: disabled
                      ? null
                      : (value) => setState(() => _txtPerFile = value),
                ),
              ],
              SwitchListTile(
                key: const ValueKey<String>('ocr-export-docx'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('ocr.exportDocx')),
                value: _exportDocx,
                onChanged: disabled
                    ? null
                    : (value) => setState(() => _exportDocx = value),
              ),
            ],
            if (_mode.showsExtractRequisites)
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('ocr.extractRequisites')),
                value: _extractRequisites,
                onChanged: disabled
                    ? null
                    : (value) => setState(() => _extractRequisites = value),
              ),
            if (_mode.showsIndex)
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('ocr.index')),
                value: _index,
                onChanged: disabled
                    ? null
                    : (value) => setState(() => _index = value),
              ),
            if (_mode.jobKind != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                l10n.tr('ocr.ignore.title'),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 2),
              Text(
                l10n.tr('ocr.ignore.hint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: <Widget>[
                  SizedBox(
                    width: 220,
                    child: TextField(
                      key: const ValueKey<String>('ocr-ignore-top'),
                      controller: _ignoreTopController,
                      enabled: !disabled,
                      keyboardType: TextInputType.number,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      decoration: InputDecoration(
                        labelText: l10n.tr('ocr.ignore.topPercent'),
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: TextField(
                      key: const ValueKey<String>('ocr-ignore-bottom'),
                      controller: _ignoreBottomController,
                      enabled: !disabled,
                      keyboardType: TextInputType.number,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      decoration: InputDecoration(
                        labelText: l10n.tr('ocr.ignore.bottomPercent'),
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey<String>('ocr-ignore-regions'),
                controller: _ignoreRegionsController,
                enabled: !disabled,
                decoration: InputDecoration(
                  labelText: l10n.tr('ocr.ignore.regions'),
                  helperText: l10n.tr('ocr.ignore.regionsHint'),
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            const Divider(height: 24),
            Text(
              l10n.tr('imageTools.outputDir'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            Text(
              _outputDir ?? l10n.tr('imageTools.outputNearby'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: disabled ? null : _chooseOutputDir,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(l10n.tr('imageTools.chooseDir')),
                ),
                if (_outputDir != null)
                  TextButton(
                    onPressed: disabled
                        ? null
                        : () => setState(() => _outputDir = null),
                    child: Text(l10n.tr('imageTools.resetDir')),
                  ),
              ],
            ),
            if (queueAsync.hasError) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                l10n.tr(
                  'ocr.enqueueError',
                  params: <String, String>{'error': '${queueAsync.error}'},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRunRow(
    AppLocalizations l10n,
    ThemeData theme,
    bool canRun,
    AsyncValue<JobQueueService> queueAsync,
  ) {
    final actionKey = _mode.actionKey;
    if (actionKey == null) return const SizedBox.shrink();
    return FilledButton.icon(
      onPressed: canRun ? _submit : null,
      icon: Icon(_processing ? Icons.hourglass_top : Icons.play_arrow_rounded),
      label: Text('${l10n.tr(actionKey)} (${_files.length})'),
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
    );
  }

  Widget _buildSearchCard(AppLocalizations l10n, ThemeData theme) {
    final results = _searchResults;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.manage_search),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('ocr.search.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _searchController,
              enabled: !_searching,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _runSearch(),
              decoration: InputDecoration(
                labelText: l10n.tr('ocr.search.query'),
                hintText: l10n.tr('ocr.search.hint'),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: l10n.tr('ocr.search.find'),
                  onPressed: _searching ? null : _runSearch,
                  icon: const Icon(Icons.search),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _searching ? null : _runSearch,
              icon: const Icon(Icons.search),
              label: Text(l10n.tr('ocr.search.find')),
            ),
            if (_searching) ...<Widget>[
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_top, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('common.checking')),
                ],
              ),
            ],
            if (_searchError != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _searchError!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ] else if (!_searching && results == null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                l10n.tr('ocr.search.noIndex'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.tr('ocr.search.idle'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ] else if (!_searching && results != null) ...<Widget>[
              const SizedBox(height: 12),
              if (results.isEmpty)
                Text(
                  _searchNote ?? l10n.tr('ocr.search.empty'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              else ...<Widget>[
                Text(
                  l10n.tr(
                    'ocr.search.results',
                    params: <String, String>{'count': '${results.length}'},
                  ),
                  style: theme.textTheme.titleSmall,
                ),
                for (final hit in results)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Icon(
                            _isPdfPath(hit.path)
                                ? Icons.picture_as_pdf_outlined
                                : Icons.image_outlined,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  hit.title ?? p.basename(hit.path),
                                  style: theme.textTheme.titleSmall,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  hit.path,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  hit.snippet
                                      .replaceAll('[', '«')
                                      .replaceAll(']', '»'),
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDuplicatesCard(AppLocalizations l10n, ThemeData theme) {
    final groups = _duplicateGroups;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.collections_outlined),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('ocr.mode.duplicates'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              l10n.tr(
                'ocr.duplicates.hint',
                params: <String, String>{'threshold': '$_sensitivity'},
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    l10n.tr('ocr.duplicates.sensitivity'),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Slider(
                    value: _sensitivity.toDouble(),
                    min: DHash.minSensitivity.toDouble(),
                    max: DHash.maxSensitivity.toDouble(),
                    divisions: DHash.maxSensitivity - DHash.minSensitivity,
                    label: '$_sensitivity',
                    onChanged: _findingDuplicates
                        ? null
                        : (value) {
                            setState(() => _sensitivity = value.round());
                          },
                  ),
                ),
                SizedBox(
                  width: 28,
                  child: Text(
                    '$_sensitivity',
                    textAlign: TextAlign.end,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _findingDuplicates || _files.length < 2
                  ? null
                  : _findDuplicates,
              icon: const Icon(Icons.compare_arrows),
              label: Text(l10n.tr('ocr.duplicates.find')),
            ),
            if (_findingDuplicates) ...<Widget>[
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_top, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('common.checking')),
                ],
              ),
            ],
            if (_duplicatesErrors != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _duplicatesErrors!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (groups != null && !_findingDuplicates) ...<Widget>[
              const SizedBox(height: 12),
              if (groups.isEmpty)
                Text(
                  l10n.tr('ocr.duplicates.none'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              else ...<Widget>[
                Text(
                  l10n.tr(
                    'ocr.duplicates.groups',
                    params: <String, String>{'count': '${groups.length}'},
                  ),
                  style: theme.textTheme.titleSmall,
                ),
                for (var i = 0; i < groups.length; i++)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          l10n.tr(
                            'ocr.duplicates.group',
                            params: <String, String>{'index': '${i + 1}'},
                          ),
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        for (final entry in groups[i])
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: <Widget>[
                                const Icon(Icons.image_outlined, size: 16),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Tooltip(
                                    message: entry.path,
                                    child: Text(
                                      p.basename(entry.path),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  DHash.toHex(entry.hash),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
