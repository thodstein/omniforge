import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide ImageInfo;
import 'package:path/path.dart' as p;

import '../../core/error/app_exception.dart';
import '../../core/image/jpeg_exif_editor.dart';
import '../../core/io/output_planner.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/process/cancellation.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import '../../engines/image/image_engine.dart';
import '../shell/shell_tab_provider.dart';

/// Режимы экрана обработки изображений.
enum ImageToolMode {
  compress,
  convert,
  resize,
  crop,
  rotate,
  split,
  adjust,
  strip,
  preprocess,
  stitch,
  contactSheet,
}

extension on ImageToolMode {
  String get labelKey {
    switch (this) {
      case ImageToolMode.compress:
        return 'imageTools.mode.compress';
      case ImageToolMode.convert:
        return 'imageTools.mode.convert';
      case ImageToolMode.resize:
        return 'imageTools.mode.resize';
      case ImageToolMode.crop:
        return 'imageTools.mode.crop';
      case ImageToolMode.rotate:
        return 'imageTools.mode.rotate';
      case ImageToolMode.split:
        return 'imageTools.mode.split';
      case ImageToolMode.adjust:
        return 'imageTools.mode.adjust';
      case ImageToolMode.strip:
        return 'imageTools.mode.strip';
      case ImageToolMode.preprocess:
        return 'imageTools.mode.preprocess';
      case ImageToolMode.stitch:
        return 'imageTools.mode.stitch';
      case ImageToolMode.contactSheet:
        return 'imageTools.mode.contactSheet';
    }
  }

  IconData get icon {
    switch (this) {
      case ImageToolMode.compress:
        return Icons.compress;
      case ImageToolMode.convert:
        return Icons.sync_alt;
      case ImageToolMode.resize:
        return Icons.photo_size_select_large_outlined;
      case ImageToolMode.crop:
        return Icons.crop;
      case ImageToolMode.rotate:
        return Icons.rotate_right;
      case ImageToolMode.split:
        return Icons.grid_on_outlined;
      case ImageToolMode.adjust:
        return Icons.tune;
      case ImageToolMode.strip:
        return Icons.location_off_outlined;
      case ImageToolMode.preprocess:
        return Icons.auto_fix_high_outlined;
      case ImageToolMode.stitch:
        return Icons.view_agenda_outlined;
      case ImageToolMode.contactSheet:
        return Icons.grid_view;
    }
  }

  bool get isBatchFileMode =>
      this != ImageToolMode.stitch && this != ImageToolMode.contactSheet;
}

const List<String> _adjustPresets = <String>[
  'none',
  'grayscale',
  'invert',
  'sepia',
  'blur',
  'pixelate',
  'vignette',
  'solarize',
  'threshold',
  'sketch',
  'sobel',
  'emboss',
  'auto',
  'normalize',
];

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

/// Экран инструментов обработки изображений: сжатие до целевого веса,
/// конвертация, ресайз, удаление EXIF/GPS, предобработка сканов, склейка и
/// контактные листы. Исходные файлы не изменяются: задания ставятся в очередь
/// и сохраняют результаты через `.omniforge/temp/` с проверкой SHA-256.
class ImageToolsScreen extends ConsumerStatefulWidget {
  const ImageToolsScreen({super.key, this.initialFiles = const <String>[]});

  /// Предзаполненный список файлов (используется тестами и переходами).
  final List<String> initialFiles;

  @override
  ConsumerState<ImageToolsScreen> createState() => _ImageToolsScreenState();
}

class _ImageToolsScreenState extends ConsumerState<ImageToolsScreen> {
  final TextEditingController _targetSizeController = TextEditingController(
    text: '500',
  );
  final TextEditingController _convertWidthController = TextEditingController();
  final TextEditingController _convertHeightController =
      TextEditingController();
  final TextEditingController _convertQualityController = TextEditingController(
    text: '90',
  );
  final TextEditingController _resizeWidthController = TextEditingController();
  final TextEditingController _resizeHeightController = TextEditingController();
  final TextEditingController _resizePercentController =
      TextEditingController();
  final TextEditingController _columnsController = TextEditingController(
    text: '4',
  );
  final TextEditingController _tileSizeController = TextEditingController(
    text: '240',
  );
  final TextEditingController _splitRowsController = TextEditingController(
    text: '2',
  );
  final TextEditingController _splitColumnsController = TextEditingController(
    text: '2',
  );
  final TextEditingController _splitRowPercentagesController =
      TextEditingController();
  final TextEditingController _splitColumnPercentagesController =
      TextEditingController();
  final TextEditingController _splitQualityController = TextEditingController();
  final TextEditingController _adjustBrightnessController =
      TextEditingController();
  final TextEditingController _adjustContrastController =
      TextEditingController();
  final TextEditingController _adjustSaturationController =
      TextEditingController();
  final TextEditingController _adjustGammaController = TextEditingController();
  final TextEditingController _adjustExposureController =
      TextEditingController();
  final TextEditingController _adjustHueController = TextEditingController();
  final TextEditingController _adjustQualityController =
      TextEditingController();
  final TextEditingController _cropXController = TextEditingController(
    text: '0',
  );
  final TextEditingController _cropYController = TextEditingController(
    text: '0',
  );
  final TextEditingController _cropWidthController = TextEditingController(
    text: '100',
  );
  final TextEditingController _cropHeightController = TextEditingController(
    text: '100',
  );
  final TextEditingController _rotateCustomController = TextEditingController();

  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};
  ImageToolMode _mode = ImageToolMode.compress;
  bool _sizeInMb = false;
  String _compressFormat = 'jpg';
  String _convertFormat = 'jpg';
  String _resizeFormat = 'keep';
  String _resizeMode = 'fit';
  String _splitFormat = 'keep';
  String _adjustPreset = 'none';
  String _adjustFormat = 'keep';
  int _rotateDegrees = 90;
  bool _stripOnConvert = true;
  bool _grayscale = false;
  bool _allowEnlarge = false;
  bool _horizontal = false;
  bool _deskew = true;
  bool _binarize = true;
  String? _outputDir;
  bool _processing = false;

  bool get _supportsFolderPick =>
      !Platform.isAndroid &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  @override
  void initState() {
    super.initState();
    _appendPaths(widget.initialFiles);
  }

  @override
  void dispose() {
    _targetSizeController.dispose();
    _convertWidthController.dispose();
    _convertHeightController.dispose();
    _convertQualityController.dispose();
    _resizeWidthController.dispose();
    _resizeHeightController.dispose();
    _resizePercentController.dispose();
    _columnsController.dispose();
    _tileSizeController.dispose();
    _splitRowsController.dispose();
    _splitColumnsController.dispose();
    _splitRowPercentagesController.dispose();
    _splitColumnPercentagesController.dispose();
    _splitQualityController.dispose();
    _adjustBrightnessController.dispose();
    _adjustContrastController.dispose();
    _adjustSaturationController.dispose();
    _adjustGammaController.dispose();
    _adjustExposureController.dispose();
    _adjustHueController.dispose();
    _adjustQualityController.dispose();
    _cropXController.dispose();
    _cropYController.dispose();
    _cropWidthController.dispose();
    _cropHeightController.dispose();
    _rotateCustomController.dispose();
    super.dispose();
  }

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
    return added;
  }

  void _showSnack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  void _openJobs() {
    final tabController = ref.read(selectedTabProvider.notifier);
    Navigator.of(context).popUntil((route) => route.isFirst);
    tabController.select(2);
  }

  Future<void> _pickFiles() async {
    final l10n = AppLocalizations.of(context);
    final engine = ref.read(imageEngineProvider);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('imageTools.chooseFilesTitle'),
        type: FileType.custom,
        allowedExtensions: engine.supportedInputExtensions,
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
            'imageTools.addedCount',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickFolder() async {
    final l10n = AppLocalizations.of(context);
    final engine = ref.read(imageEngineProvider);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('imageTools.chooseFolderTitle'),
      );
      if (uri == null) return;
      if (uri.scheme != 'file') {
        if (!mounted) return;
        _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        if (!mounted) return;
        _showSnack(l10n.tr('imageTools.folderEmpty'));
        return;
      }
      final allowed = engine.supportedInputExtensions
          .map((ext) => ext.toLowerCase())
          .toSet();
      final found = <String>[];
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final ext = p
            .extension(entity.path)
            .replaceFirst('.', '')
            .toLowerCase();
        if (allowed.contains(ext)) found.add(entity.path);
      }
      found.sort();
      if (!mounted) return;
      if (found.isEmpty) {
        _showSnack(l10n.tr('imageTools.folderEmpty'));
        return;
      }
      final added = _appendPaths(found);
      if (added > 0) {
        setState(() {});
        _showSnack(
          l10n.tr(
            'imageTools.addedCount',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickOutputDir() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('imageTools.chooseDir'),
      );
      if (uri == null) return;
      if (uri.scheme != 'file') {
        if (!mounted) return;
        _showSnack(l10n.tr('imageTools.dirUnsupported'));
        return;
      }
      final dir = uri.toFilePath();
      if (!mounted) return;
      setState(() => _outputDir = dir);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _clearFiles() {
    setState(() {
      _files.clear();
      _fileKeys.clear();
    });
  }

  void _removeFile(String path) {
    setState(() {
      _files.remove(path);
      _fileKeys.remove(_keyFor(path));
    });
  }

  Future<void> _openMetadataForSingle() async {
    final l10n = AppLocalizations.of(context);
    if (_files.isEmpty) {
      _showSnack(l10n.tr('imageTools.nothingSelected'));
      return;
    }
    if (_files.length != 1) {
      _showSnack(l10n.tr('imageTools.metadataNeedOne'));
      return;
    }
    await _showMetadataFor(_files.first);
  }

  Future<void> _showMetadataFor(String path) async {
    final engine = ref.read(imageEngineProvider);
    final result = await showDialog<_MetadataDialogResult>(
      context: context,
      builder: (_) => _MetadataDialog(
        path: path,
        engine: engine,
        onExportJson: (info) => _exportMetadataJson(path, info),
      ),
    );
    if (result == null || !mounted) return;
    switch (result.action) {
      case _MetadataAction.strip:
        await _enqueueSingle(
          JobRequest(
            kind: 'image.stripMetadata',
            input: <String, Object?>{
              'source': path,
              ..._outputInput(_outputDir),
            },
          ),
        );
      case _MetadataAction.edit:
        final request = result.editRequest;
        if (request == null) return;
        await _enqueueSingle(
          JobRequest(
            kind: 'image.updateMetadata',
            input: <String, Object?>{
              'source': path,
              ..._outputInput(_outputDir),
              ..._editInput(request),
            },
          ),
        );
    }
  }

  Map<String, Object?> _editInput(ExifEditRequest request) {
    return <String, Object?>{
      'description': request.imageDescription ?? '',
      'artist': request.artist ?? '',
      'copyright': request.copyright ?? '',
      'software': request.software ?? '',
      'dateTime': request.dateTime ?? '',
      'latitude': ?request.latitude,
      'longitude': ?request.longitude,
      'removeGps': request.removeGps,
    };
  }

  Future<void> _exportMetadataJson(String path, ImageInfo info) async {
    final l10n = AppLocalizations.of(context);
    try {
      final target = planOutputPath(
        sourcePath: path,
        outputDir: _outputDir,
        extension: '.json',
        suffix: '_metadata',
      );
      final payload = <String, Object?>{
        'source': p.basename(path),
        'format': info.format,
        'width': info.width,
        'height': info.height,
        'depth': info.depth,
        'colorspace': info.colorspace,
        'resolution': <String, Object?>{
          'x': info.resolutionX,
          'y': info.resolutionY,
          'unit': info.resolutionUnit,
        },
        'has_gps': info.hasGps,
        'metadata': info.metadata,
      };
      await ref
          .read(tempFileManagerProvider)
          .writeTextAtomically(
            targetPath: target,
            contents: const JsonEncoder.withIndent('  ').convert(payload),
            overwrite: false,
          );
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.metadataExported',
          params: <String, String>{'path': target},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.metadataExportError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _enqueueSingle(JobRequest request) async {
    final l10n = AppLocalizations.of(context);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      await queue.enqueue(request);
      if (!mounted) return;
      _showSnack(
        l10n.tr('imageTools.enqueued', params: <String, String>{'count': '1'}),
        action: SnackBarAction(
          label: l10n.tr('imageTools.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.queueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  int? _optionalInt(
    TextEditingController controller,
    String labelKey,
    AppLocalizations l10n, {
    int? min,
    int? max,
  }) {
    final text = controller.text.trim();
    if (text.isEmpty) return null;
    final value = int.tryParse(text);
    if (value == null ||
        (min != null && value < min) ||
        (max != null && value > max)) {
      if (labelKey == 'imageTools.quality') {
        throw _ValidationError(l10n.tr('imageTools.invalidQuality'));
      }
      throw _ValidationError(l10n.tr('imageTools.invalidSizeDimensions'));
    }
    return value;
  }

  List<double>? _splitPercentages(
    String raw,
    int expectedCount,
    String errorMessage,
  ) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final values = <double>[];
    for (final part in text.split(RegExp(r'[/;,\s]+'))) {
      final token = part.trim();
      if (token.isEmpty) continue;
      final parsed = double.tryParse(token.replaceAll(',', '.'));
      if (parsed == null || !parsed.isFinite || parsed <= 0) {
        throw _ValidationError(errorMessage);
      }
      values.add(parsed);
    }
    if (values.length != expectedCount) {
      throw _ValidationError(errorMessage);
    }
    return values;
  }

  double? _adjustNumber(
    TextEditingController controller,
    double min,
    double max,
    String errorMessage,
  ) {
    final raw = controller.text.trim();
    if (raw.isEmpty) return null;
    final value = double.tryParse(raw.replaceAll(',', '.'));
    if (value == null || !value.isFinite || value < min || value > max) {
      throw _ValidationError(errorMessage);
    }
    return value;
  }

  ({double x, double y, double width, double height})? _cropRegion() {
    double? parse(TextEditingController controller) {
      final raw = controller.text.trim().replaceAll(',', '.');
      if (raw.isEmpty) return null;
      final value = double.tryParse(raw);
      return value != null && value.isFinite ? value : null;
    }

    final x = parse(_cropXController);
    final y = parse(_cropYController);
    final width = parse(_cropWidthController);
    final height = parse(_cropHeightController);
    if (x == null || y == null || width == null || height == null) {
      return null;
    }
    if (x < 0 ||
        y < 0 ||
        x > 100 ||
        y > 100 ||
        width <= 0 ||
        height <= 0 ||
        width > 100 ||
        height > 100) {
      return null;
    }
    if (x + width > 100 + 1e-9 || y + height > 100 + 1e-9) return null;
    return (x: x, y: y, width: width, height: height);
  }

  int? _rotateAngle() {
    final raw = _rotateCustomController.text.trim();
    if (raw.isEmpty) return _rotateDegrees;
    final value = int.tryParse(raw);
    if (value == null || value < -360 || value > 360) return null;
    return value;
  }

  bool _modeParametersValid() {
    if (_mode == ImageToolMode.crop) return _cropRegion() != null;
    if (_mode == ImageToolMode.rotate) return _rotateAngle() != null;
    return true;
  }

  /// Размеры изображения после применения EXIF-ориентации: движки обрезки
  /// работают с уже ориентированным кадром, поэтому для ориентаций 5–8
  /// ширина и высота меняются местами.
  ({int width, int height}) _orientedSize(ImageInfo info) {
    const swappedValues = <String>{
      '5',
      '6',
      '7',
      '8',
      'lefttop',
      'righttop',
      'rightbottom',
      'leftbottom',
    };
    var swapped = false;
    for (final entry in info.metadata.entries) {
      if (!entry.key.trim().toLowerCase().endsWith('orientation')) continue;
      if (swappedValues.contains(entry.value.trim().toLowerCase())) {
        swapped = true;
        break;
      }
    }
    if (swapped) return (width: info.height, height: info.width);
    return (width: info.width, height: info.height);
  }

  String _currentNote(AppLocalizations l10n) {
    switch (_mode) {
      case ImageToolMode.compress:
        return l10n.tr('imageTools.compressNote');
      case ImageToolMode.strip:
        return l10n.tr('imageTools.stripNote');
      case ImageToolMode.preprocess:
        return l10n.tr('imageTools.preprocessNote');
      case ImageToolMode.stitch:
        return l10n.tr('imageTools.stitchNote');
      case ImageToolMode.contactSheet:
        return l10n.tr('imageTools.sheetNote');
      case ImageToolMode.convert:
        return l10n.tr('imageTools.overwriteHint');
      case ImageToolMode.resize:
        return l10n.tr('imageTools.resizeNote');
      case ImageToolMode.crop:
        return l10n.tr('imageTools.cropNote');
      case ImageToolMode.rotate:
        return l10n.tr('imageTools.rotateNote');
      case ImageToolMode.split:
        return l10n.tr('imageTools.splitNote');
      case ImageToolMode.adjust:
        return l10n.tr('imageTools.adjustNote');
    }
  }

  int _runCount() {
    if (_mode.isBatchFileMode) return _files.length;
    return 1;
  }

  Future<List<JobRequest>> _buildRequests(
    ImageEngine engine,
    AppLocalizations l10n,
  ) async {
    if (_files.isEmpty) {
      throw _ValidationError(l10n.tr('imageTools.nothingSelected'));
    }
    final outputDir = _outputDir;

    switch (_mode) {
      case ImageToolMode.compress:
        final raw = _targetSizeController.text.trim().replaceAll(',', '.');
        final value = double.tryParse(raw);
        final unit = _sizeInMb ? 1024 * 1024 : 1024;
        final bytes = value == null ? null : (value * unit).round();
        if (bytes == null || bytes < 1024) {
          throw _ValidationError(l10n.tr('imageTools.invalidSize'));
        }
        final formats = engine.compressFormats;
        final format = formats.contains(_compressFormat)
            ? _compressFormat
            : (formats.contains('jpg') ? 'jpg' : formats.first);
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.toSize',
              input: <String, Object?>{
                'source': path,
                'maxBytes': bytes,
                'format': format,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.convert:
        final formats = engine.outputFormats;
        final format = formats.contains(_convertFormat)
            ? _convertFormat
            : formats.first;
        final width = _optionalInt(
          _convertWidthController,
          'imageTools.width',
          l10n,
          min: 1,
        );
        final height = _optionalInt(
          _convertHeightController,
          'imageTools.height',
          l10n,
          min: 1,
        );
        final quality = _optionalInt(
          _convertQualityController,
          'imageTools.quality',
          l10n,
          min: 1,
          max: 100,
        );
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.convert',
              input: <String, Object?>{
                'source': path,
                'format': format,
                'width': ?width,
                'height': ?height,
                'quality': ?quality,
                'strip': _stripOnConvert,
                'grayscale': _grayscale,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.resize:
        final width = _optionalInt(
          _resizeWidthController,
          'imageTools.width',
          l10n,
          min: 1,
        );
        final height = _optionalInt(
          _resizeHeightController,
          'imageTools.height',
          l10n,
          min: 1,
        );
        final percent = _optionalInt(
          _resizePercentController,
          'imageTools.scalePercent',
          l10n,
          min: 1,
          max: 1000,
        );
        final isSideMode =
            _resizeMode == 'longSide' || _resizeMode == 'shortSide';
        if (isSideMode) {
          if (percent != null || (width == null && height == null)) {
            throw _ValidationError(l10n.tr('imageTools.resizeNeedSide'));
          }
        } else {
          if (percent == null && width == null && height == null) {
            throw _ValidationError(l10n.tr('imageTools.invalidSizeDimensions'));
          }
          if (percent == null &&
              _resizeMode != 'fit' &&
              (width == null || height == null)) {
            throw _ValidationError(l10n.tr('imageTools.resizeNeedBoth'));
          }
        }
        final formats = engine.outputFormats;
        final format =
            _resizeFormat != 'keep' && formats.contains(_resizeFormat)
            ? _resizeFormat
            : null;
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.resize',
              input: <String, Object?>{
                'source': path,
                'width': ?width,
                'height': ?height,
                'format': ?format,
                'percent': ?percent,
                'mode': _resizeMode,
                'allowEnlarge': _allowEnlarge,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.crop:
        final region = _cropRegion();
        if (region == null) {
          throw _ValidationError(l10n.tr('imageTools.crop.invalid'));
        }
        final requests = <JobRequest>[];
        for (final path in _files) {
          final ImageInfo info;
          try {
            info = await engine.identify(File(path));
          } on Object catch (error) {
            throw _ValidationError(
              l10n.tr(
                'imageTools.crop.identifyError',
                params: <String, String>{
                  'name': p.basename(path),
                  'error': '$error',
                },
              ),
            );
          }
          final size = _orientedSize(info);
          if (size.width <= 0 || size.height <= 0) {
            throw _ValidationError(
              l10n.tr(
                'imageTools.crop.identifyError',
                params: <String, String>{
                  'name': p.basename(path),
                  'error': 'нулевой размер кадра',
                },
              ),
            );
          }
          final xPx = (size.width * region.x / 100)
              .round()
              .clamp(0, size.width - 1)
              .toInt();
          final yPx = (size.height * region.y / 100)
              .round()
              .clamp(0, size.height - 1)
              .toInt();
          final widthPx = (size.width * region.width / 100)
              .round()
              .clamp(1, size.width - xPx)
              .toInt();
          final heightPx = (size.height * region.height / 100)
              .round()
              .clamp(1, size.height - yPx)
              .toInt();
          requests.add(
            JobRequest(
              kind: 'image.crop',
              input: <String, Object?>{
                'source': path,
                'x': xPx,
                'y': yPx,
                'width': widthPx,
                'height': heightPx,
                ..._outputInput(outputDir),
              },
            ),
          );
        }
        return requests;
      case ImageToolMode.rotate:
        final angle = _rotateAngle();
        if (angle == null) {
          throw _ValidationError(l10n.tr('imageTools.rotate.invalid'));
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.rotate',
              input: <String, Object?>{
                'source': path,
                'degrees': angle,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.split:
        final rows = int.tryParse(_splitRowsController.text.trim());
        final columns = int.tryParse(_splitColumnsController.text.trim());
        if (rows == null ||
            columns == null ||
            rows < 1 ||
            rows > 20 ||
            columns < 1 ||
            columns > 20 ||
            (rows == 1 && columns == 1)) {
          throw _ValidationError(l10n.tr('imageTools.split.invalidGrid'));
        }
        final rowPercentages = _splitPercentages(
          _splitRowPercentagesController.text,
          rows,
          l10n.tr('imageTools.split.invalidRowPercentages'),
        );
        final columnPercentages = _splitPercentages(
          _splitColumnPercentagesController.text,
          columns,
          l10n.tr('imageTools.split.invalidColumnPercentages'),
        );
        final qualityRaw = _splitQualityController.text.trim();
        int? quality;
        if (qualityRaw.isNotEmpty) {
          quality = int.tryParse(qualityRaw);
          if (quality == null || quality < 1 || quality > 100) {
            throw _ValidationError(l10n.tr('imageTools.invalidQuality'));
          }
        }
        final formats = engine.outputFormats
            .where(
              (item) => const <String>{'jpg', 'png', 'webp'}.contains(item),
            )
            .toList(growable: false);
        final format = _splitFormat == 'keep' || formats.contains(_splitFormat)
            ? _splitFormat
            : 'keep';
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.split',
              input: <String, Object?>{
                'source': path,
                'rows': rows,
                'columns': columns,
                'rowPercentages': ?rowPercentages,
                'columnPercentages': ?columnPercentages,
                'format': format,
                'quality': ?quality,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.adjust:
        final invalid = l10n.tr('imageTools.adjust.invalidParams');
        final brightness = _adjustNumber(
          _adjustBrightnessController,
          -100,
          100,
          invalid,
        );
        final contrast = _adjustNumber(
          _adjustContrastController,
          -100,
          100,
          invalid,
        );
        final saturation = _adjustNumber(
          _adjustSaturationController,
          0,
          2,
          invalid,
        );
        final gamma = _adjustNumber(_adjustGammaController, 0.1, 5, invalid);
        final exposure = _adjustNumber(
          _adjustExposureController,
          0,
          2,
          invalid,
        );
        final hue = _adjustNumber(_adjustHueController, -180, 180, invalid);
        final hasManual =
            brightness != null ||
            contrast != null ||
            saturation != null ||
            gamma != null ||
            exposure != null ||
            hue != null;
        if (_adjustPreset == 'none' && !hasManual) {
          throw _ValidationError(l10n.tr('imageTools.adjust.needParams'));
        }
        final qualityRaw = _adjustQualityController.text.trim();
        int? quality;
        if (qualityRaw.isNotEmpty) {
          quality = int.tryParse(qualityRaw);
          if (quality == null || quality < 1 || quality > 100) {
            throw _ValidationError(l10n.tr('imageTools.invalidQuality'));
          }
        }
        final formats = engine.outputFormats
            .where(
              (item) => const <String>{'jpg', 'png', 'webp'}.contains(item),
            )
            .toList(growable: false);
        final format =
            _adjustFormat == 'keep' || formats.contains(_adjustFormat)
            ? _adjustFormat
            : 'keep';
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.adjust',
              input: <String, Object?>{
                'source': path,
                'preset': _adjustPreset,
                'brightness': ?brightness,
                'contrast': ?contrast,
                'saturation': ?saturation,
                'gamma': ?gamma,
                'exposure': ?exposure,
                'hue': ?hue,
                'format': format,
                'quality': ?quality,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.strip:
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.stripMetadata',
              input: <String, Object?>{
                'source': path,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.preprocess:
        if (!_deskew && !_binarize) {
          throw _ValidationError(l10n.tr('imageTools.preprocessNeedStep'));
        }
        return <JobRequest>[
          for (final path in _files)
            JobRequest(
              kind: 'image.preprocess',
              input: <String, Object?>{
                'source': path,
                'deskew': _deskew,
                'binarize': _binarize,
                ..._outputInput(outputDir),
              },
            ),
        ];
      case ImageToolMode.stitch:
        if (_files.length < 2) {
          throw _ValidationError(l10n.tr('imageTools.minTwoFiles'));
        }
        return <JobRequest>[
          JobRequest(
            kind: 'image.stitch',
            input: <String, Object?>{
              'inputs': List<String>.of(_files),
              'horizontal': _horizontal,
              ..._outputInput(outputDir),
            },
          ),
        ];
      case ImageToolMode.contactSheet:
        if (_files.length < 2) {
          throw _ValidationError(l10n.tr('imageTools.minTwoFiles'));
        }
        final columns = _optionalInt(
          _columnsController,
          'imageTools.columns',
          l10n,
          min: 1,
          max: 20,
        );
        final tileSize = _optionalInt(
          _tileSizeController,
          'imageTools.tileSize',
          l10n,
          min: 48,
          max: 1024,
        );
        return <JobRequest>[
          JobRequest(
            kind: 'image.contactSheet',
            input: <String, Object?>{
              'inputs': List<String>.of(_files),
              'columns': ?columns,
              'tileSize': ?tileSize,
              ..._outputInput(outputDir),
            },
          ),
        ];
    }
  }

  Map<String, Object?> _outputInput(String? outputDir) {
    if (outputDir == null || outputDir.trim().isEmpty) {
      return const <String, Object?>{};
    }
    return <String, Object?>{'outputDir': outputDir.trim()};
  }

  Future<void> _run(ImageEngine engine) async {
    if (_processing) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _processing = true);
    try {
      final List<JobRequest> requests;
      try {
        requests = await _buildRequests(engine, l10n);
      } on _ValidationError catch (error) {
        _showSnack(error.message);
        return;
      }
      if (!mounted) return;
      final queue = await ref.read(jobQueueProvider.future);
      for (final request in requests) {
        await queue.enqueue(request);
      }
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.enqueued',
          params: <String, String>{'count': '${requests.length}'},
        ),
        action: SnackBarAction(
          label: l10n.tr('imageTools.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'imageTools.queueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final engine = ref.watch(imageEngineProvider);
    final queueAsync = ref.watch(jobQueueProvider);

    final filesCard = _buildFilesCard(context, l10n, engine);
    final settingsCard = _buildSettingsCard(context, l10n, engine, queueAsync);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('imageTools.title')),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _openJobs,
            icon: const Icon(Icons.history),
            label: Text(l10n.tr('imageTools.openJobs')),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 960;
          if (wide) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(flex: 5, child: filesCard),
                  const SizedBox(width: 16),
                  Expanded(flex: 4, child: settingsCard),
                ],
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              filesCard,
              const SizedBox(height: 12),
              settingsCard,
            ],
          );
        },
      ),
    );
  }

  Widget _buildFilesCard(
    BuildContext context,
    AppLocalizations l10n,
    ImageEngine engine,
  ) {
    final theme = Theme.of(context);
    final listHeight = math.min(_files.length * 62.0, 320.0);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.photo_library_outlined,
              title: l10n.tr(
                'imageTools.fileCount',
                params: <String, String>{'count': '${_files.length}'},
              ),
              subtitle: l10n.tr('imageTools.overwriteHint'),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: _processing ? null : _pickFiles,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(l10n.tr('imageTools.addFiles')),
                ),
                if (_supportsFolderPick)
                  OutlinedButton.icon(
                    onPressed: _processing ? null : _pickFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text(l10n.tr('imageTools.addFolder')),
                  ),
                OutlinedButton.icon(
                  onPressed: _files.isEmpty || _processing
                      ? null
                      : _openMetadataForSingle,
                  icon: const Icon(Icons.info_outline),
                  label: Text(l10n.tr('imageTools.metadata')),
                ),
                TextButton.icon(
                  onPressed: _files.isEmpty || _processing ? null : _clearFiles,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: Text(l10n.tr('imageTools.clear')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_files.isEmpty)
              EmptyState(
                icon: Icons.add_photo_alternate_outlined,
                title: l10n.tr('imageTools.empty'),
                message: l10n.tr('imageTools.emptyHint'),
              )
            else
              SizedBox(
                height: listHeight,
                child: ListView.separated(
                  shrinkWrap: false,
                  itemCount: _files.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (context, index) {
                    final path = _files[index];
                    return ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(
                        _iconFor(path),
                        color: theme.colorScheme.primary,
                      ),
                      title: Text(
                        p.basename(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        p.dirname(path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      trailing: IconButton(
                        tooltip: l10n.tr('imageTools.removeFile'),
                        onPressed: _processing ? null : () => _removeFile(path),
                        icon: const Icon(Icons.close),
                      ),
                      onTap: _processing ? null : () => _showMetadataFor(path),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  IconData _iconFor(String path) {
    final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
    switch (ext) {
      case 'gif':
        return Icons.gif_box_outlined;
      case 'svg':
        return Icons.gesture;
      default:
        return Icons.image_outlined;
    }
  }

  Widget _buildSettingsCard(
    BuildContext context,
    AppLocalizations l10n,
    ImageEngine engine,
    AsyncValue<JobQueueService> queueAsync,
  ) {
    final theme = Theme.of(context);
    final note = _currentNote(l10n);
    final queueError = queueAsync.hasError ? '${queueAsync.error}' : null;
    final canRun =
        !_processing &&
        queueAsync.hasValue &&
        engine.isInstalled &&
        _files.isNotEmpty &&
        _modeParametersValid();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.tune,
              title: l10n.tr('imageTools.optionsTitle'),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final mode in ImageToolMode.values)
                  ChoiceChip(
                    key: ValueKey<String>('image-tools-mode-${mode.name}'),
                    avatar: Icon(mode.icon, size: 18),
                    label: Text(l10n.tr(mode.labelKey)),
                    selected: _mode == mode,
                    onSelected: _processing
                        ? null
                        : (_) => setState(() => _mode = mode),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            ..._buildModeOptions(context, l10n, engine, theme),
            if (note.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                note,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 12),
            Text(
              l10n.tr('imageTools.outputDir'),
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              _outputDir ?? l10n.tr('imageTools.outputNearby'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            if (!Platform.isAndroid)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _processing ? null : _pickOutputDir,
                    icon: const Icon(Icons.drive_folder_upload_outlined),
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
            if (!engine.isInstalled) ...<Widget>[
              const SizedBox(height: 12),
              _NoticeBanner(
                icon: Icons.warning_amber_rounded,
                background: theme.colorScheme.errorContainer,
                foreground: theme.colorScheme.onErrorContainer,
                title: l10n.tr(
                  'imageTools.engineUnavailable',
                  params: <String, String>{'error': engine.displayName},
                ),
                message: l10n.tr('imageTools.engineUnavailableHint'),
              ),
            ],
            if (queueError != null) ...<Widget>[
              const SizedBox(height: 12),
              _NoticeBanner(
                icon: Icons.error_outline,
                background: theme.colorScheme.errorContainer,
                foreground: theme.colorScheme.onErrorContainer,
                title: l10n.tr(
                  'imageTools.queueError',
                  params: <String, String>{'error': queueError},
                ),
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey<String>('image-tools-run'),
                onPressed: canRun ? () => _run(engine) : null,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: _processing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow_rounded),
                label: Text(
                  _processing
                      ? l10n.tr('imageTools.processing')
                      : l10n.tr(
                          'imageTools.run',
                          params: <String, String>{'count': '${_runCount()}'},
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildModeOptions(
    BuildContext context,
    AppLocalizations l10n,
    ImageEngine engine,
    ThemeData theme,
  ) {
    switch (_mode) {
      case ImageToolMode.compress:
        final formats = engine.compressFormats;
        final selected = formats.contains(_compressFormat)
            ? _compressFormat
            : (formats.contains('jpg') ? 'jpg' : formats.first);
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SizedBox(
                width: 170,
                child: TextField(
                  controller: _targetSizeController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                  ],
                  decoration: _inputDecoration(
                    l10n.tr('imageTools.targetSize'),
                  ),
                ),
              ),
              SegmentedButton<bool>(
                segments: <ButtonSegment<bool>>[
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(l10n.tr('imageTools.kb')),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    label: Text(l10n.tr('imageTools.mb')),
                  ),
                ],
                selected: <bool>{_sizeInMb},
                onSelectionChanged: _processing
                    ? null
                    : (selection) =>
                          setState(() => _sizeInMb = selection.first),
              ),
              SizedBox(
                width: 150,
                child: _formatDropdown(
                  l10n: l10n,
                  value: selected,
                  formats: formats,
                  onChanged: (value) => setState(() => _compressFormat = value),
                ),
              ),
            ],
          ),
        ];
      case ImageToolMode.convert:
        final formats = engine.outputFormats;
        final selected = formats.contains(_convertFormat)
            ? _convertFormat
            : formats.first;
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 150,
                child: _formatDropdown(
                  l10n: l10n,
                  value: selected,
                  formats: formats,
                  onChanged: (value) => setState(() => _convertFormat = value),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _convertWidthController,
                  label: l10n.tr('imageTools.width'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _convertHeightController,
                  label: l10n.tr('imageTools.height'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _convertQualityController,
                  label: l10n.tr('imageTools.quality'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(l10n.tr('imageTools.stripOnConvert')),
            value: _stripOnConvert,
            onChanged: _processing
                ? null
                : (value) => setState(() => _stripOnConvert = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(l10n.tr('imageTools.grayscale')),
            value: _grayscale,
            onChanged: _processing
                ? null
                : (value) => setState(() => _grayscale = value),
          ),
        ];
      case ImageToolMode.resize:
        final formats = engine.outputFormats;
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 150,
                child: _dropdown<String>(
                  label: l10n.tr('imageTools.resizeMode'),
                  value: _resizeMode,
                  items: const <String>[
                    'fit',
                    'fill',
                    'pad',
                    'longSide',
                    'shortSide',
                  ],
                  labelBuilder: (value) => l10n.tr('imageTools.resize.$value'),
                  onChanged: (value) => setState(() => _resizeMode = value),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _resizeWidthController,
                  label: l10n.tr('imageTools.width'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _resizeHeightController,
                  label: l10n.tr('imageTools.height'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _resizePercentController,
                  label: l10n.tr('imageTools.scalePercent'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 170,
                child: _dropdown<String>(
                  label: l10n.tr('imageTools.format'),
                  value:
                      _resizeFormat == 'keep' || formats.contains(_resizeFormat)
                      ? _resizeFormat
                      : 'keep',
                  items: <String>['keep', ...formats],
                  labelBuilder: (value) => value == 'keep'
                      ? l10n.tr('imageTools.keepFormat')
                      : value.toUpperCase(),
                  onChanged: (value) => setState(() => _resizeFormat = value),
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(l10n.tr('imageTools.allowEnlarge')),
            value: _allowEnlarge,
            onChanged: _processing
                ? null
                : (value) => setState(() => _allowEnlarge = value),
          ),
          if (_resizeMode == 'longSide' || _resizeMode == 'shortSide')
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                l10n.tr('imageTools.resizeSideHint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ];
      case ImageToolMode.crop:
        final region = _cropRegion();
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 130,
                child: _percentField(
                  keyName: 'image-tools-crop-x',
                  controller: _cropXController,
                  label: l10n.tr('imageTools.crop.x'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _percentField(
                  keyName: 'image-tools-crop-y',
                  controller: _cropYController,
                  label: l10n.tr('imageTools.crop.y'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _percentField(
                  keyName: 'image-tools-crop-width',
                  controller: _cropWidthController,
                  label: l10n.tr('imageTools.crop.width'),
                ),
              ),
              SizedBox(
                width: 130,
                child: _percentField(
                  keyName: 'image-tools-crop-height',
                  controller: _cropHeightController,
                  label: l10n.tr('imageTools.crop.height'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            l10n.tr('imageTools.crop.hint'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          if (region == null)
            Text(
              l10n.tr('imageTools.crop.invalid'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            )
          else ...<Widget>[
            _CropPreview(
              region: region,
              semanticsLabel: l10n.tr('imageTools.crop.previewSemantics'),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.tr(
                'imageTools.crop.preview',
                params: <String, String>{
                  'x': _formatPercent(region.x),
                  'y': _formatPercent(region.y),
                  'width': _formatPercent(region.width),
                  'height': _formatPercent(region.height),
                },
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ];
      case ImageToolMode.rotate:
        final angle = _rotateAngle();
        return <Widget>[
          Text(
            l10n.tr('imageTools.rotate.degrees'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final degrees in const <int>[90, 180, 270])
                ChoiceChip(
                  key: ValueKey<String>('image-tools-rotate-$degrees'),
                  label: Text('$degrees°'),
                  selected: _rotateDegrees == degrees,
                  onSelected: _processing
                      ? null
                      : (_) => setState(() => _rotateDegrees = degrees),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 260,
            child: TextField(
              key: const ValueKey<String>('image-tools-rotate-custom'),
              controller: _rotateCustomController,
              enabled: !_processing,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.allow(RegExp(r'[0-9\-]')),
              ],
              decoration: _inputDecoration(
                l10n.tr('imageTools.rotate.customAngle'),
                hint: l10n.tr('imageTools.rotate.customHint'),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (angle == null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              l10n.tr('imageTools.rotate.invalid'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ];
      case ImageToolMode.split:
        final formats = engine.outputFormats
            .where(
              (item) => const <String>{'jpg', 'png', 'webp'}.contains(item),
            )
            .toList(growable: false);
        final formatValue =
            _splitFormat == 'keep' || formats.contains(_splitFormat)
            ? _splitFormat
            : 'keep';
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 120,
                child: _numberField(
                  controller: _splitRowsController,
                  label: l10n.tr('imageTools.split.rows'),
                ),
              ),
              SizedBox(
                width: 120,
                child: _numberField(
                  controller: _splitColumnsController,
                  label: l10n.tr('imageTools.split.columns'),
                ),
              ),
              SizedBox(
                width: 150,
                child: _dropdown<String>(
                  label: l10n.tr('imageTools.format'),
                  value: formatValue,
                  items: <String>['keep', ...formats],
                  labelBuilder: (value) => value == 'keep'
                      ? l10n.tr('imageTools.keepFormat')
                      : value.toUpperCase(),
                  onChanged: (value) => setState(() => _splitFormat = value),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _splitQualityController,
                  label: l10n.tr('imageTools.quality'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
              SizedBox(
                width: 230,
                child: TextField(
                  controller: _splitRowPercentagesController,
                  keyboardType: TextInputType.text,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,/\s]')),
                  ],
                  decoration: _inputDecoration(
                    l10n.tr('imageTools.split.rowPercentages'),
                    hint: l10n.tr('imageTools.split.percentHint'),
                  ),
                ),
              ),
              SizedBox(
                width: 230,
                child: TextField(
                  controller: _splitColumnPercentagesController,
                  keyboardType: TextInputType.text,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,/\s]')),
                  ],
                  decoration: _inputDecoration(
                    l10n.tr('imageTools.split.columnPercentages'),
                    hint: l10n.tr('imageTools.split.percentHint'),
                  ),
                ),
              ),
            ],
          ),
        ];
      case ImageToolMode.adjust:
        final formats = engine.outputFormats
            .where(
              (item) => const <String>{'jpg', 'png', 'webp'}.contains(item),
            )
            .toList(growable: false);
        final formatValue =
            _adjustFormat == 'keep' || formats.contains(_adjustFormat)
            ? _adjustFormat
            : 'keep';
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 230,
                child: _dropdown<String>(
                  label: l10n.tr('imageTools.adjust.preset'),
                  value: _adjustPreset,
                  items: _adjustPresets,
                  labelBuilder: (value) =>
                      l10n.tr('imageTools.adjust.preset.$value'),
                  onChanged: (value) => setState(() => _adjustPreset = value),
                ),
              ),
              SizedBox(
                width: 150,
                child: _dropdown<String>(
                  label: l10n.tr('imageTools.format'),
                  value: formatValue,
                  items: <String>['keep', ...formats],
                  labelBuilder: (value) => value == 'keep'
                      ? l10n.tr('imageTools.keepFormat')
                      : value.toUpperCase(),
                  onChanged: (value) => setState(() => _adjustFormat = value),
                ),
              ),
              SizedBox(
                width: 130,
                child: _numberField(
                  controller: _adjustQualityController,
                  label: l10n.tr('imageTools.quality'),
                  hint: l10n.tr('imageTools.auto'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustBrightnessController,
                  label: l10n.tr('imageTools.adjust.brightness'),
                ),
              ),
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustContrastController,
                  label: l10n.tr('imageTools.adjust.contrast'),
                ),
              ),
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustSaturationController,
                  label: l10n.tr('imageTools.adjust.saturation'),
                ),
              ),
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustGammaController,
                  label: l10n.tr('imageTools.adjust.gamma'),
                ),
              ),
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustExposureController,
                  label: l10n.tr('imageTools.adjust.exposure'),
                ),
              ),
              SizedBox(
                width: 190,
                child: _decimalField(
                  controller: _adjustHueController,
                  label: l10n.tr('imageTools.adjust.hue'),
                ),
              ),
            ],
          ),
        ];
      case ImageToolMode.strip:
        return const <Widget>[];
      case ImageToolMode.preprocess:
        return <Widget>[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(l10n.tr('imageTools.deskew')),
            value: _deskew,
            onChanged: _processing
                ? null
                : (value) => setState(() => _deskew = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(l10n.tr('imageTools.binarize')),
            value: _binarize,
            onChanged: _processing
                ? null
                : (value) => setState(() => _binarize = value),
          ),
        ];
      case ImageToolMode.stitch:
        return <Widget>[
          SegmentedButton<bool>(
            segments: <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: false,
                icon: const Icon(Icons.swap_vert),
                label: Text(l10n.tr('imageTools.vertical')),
              ),
              ButtonSegment<bool>(
                value: true,
                icon: const Icon(Icons.swap_horiz),
                label: Text(l10n.tr('imageTools.horizontal')),
              ),
            ],
            selected: <bool>{_horizontal},
            onSelectionChanged: _processing
                ? null
                : (selection) => setState(() => _horizontal = selection.first),
          ),
        ];
      case ImageToolMode.contactSheet:
        return <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              SizedBox(
                width: 170,
                child: _numberField(
                  controller: _columnsController,
                  label: l10n.tr('imageTools.columns'),
                ),
              ),
              SizedBox(
                width: 170,
                child: _numberField(
                  controller: _tileSizeController,
                  label: l10n.tr('imageTools.tileSize'),
                ),
              ),
            ],
          ),
        ];
    }
  }

  InputDecoration _inputDecoration(String label, {String? hint}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      isDense: true,
      border: const OutlineInputBorder(),
    );
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    String? hint,
  }) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
      ],
      decoration: _inputDecoration(label, hint: hint),
    );
  }

  Widget _decimalField({
    required TextEditingController controller,
    required String label,
  }) {
    return TextField(
      controller: controller,
      enabled: !_processing,
      keyboardType: const TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
      ),
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-]')),
      ],
      decoration: _inputDecoration(label),
    );
  }

  Widget _percentField({
    required String keyName,
    required TextEditingController controller,
    required String label,
  }) {
    return TextField(
      key: ValueKey<String>(keyName),
      controller: controller,
      enabled: !_processing,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
      ],
      decoration: _inputDecoration(label),
      onChanged: (_) => setState(() {}),
    );
  }

  String _formatPercent(double value) {
    final rounded = (value * 10).round() / 10;
    if (rounded == rounded.roundToDouble()) return '${rounded.round()}';
    return rounded.toStringAsFixed(1);
  }

  Widget _formatDropdown({
    required AppLocalizations l10n,
    required String value,
    required List<String> formats,
    required ValueChanged<String> onChanged,
  }) {
    return _dropdown<String>(
      label: l10n.tr('imageTools.format'),
      value: value,
      items: formats,
      labelBuilder: (item) => item.toUpperCase(),
      onChanged: onChanged,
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
      key: ValueKey<String>('$label-$value'),
      initialValue: value,
      isExpanded: true,
      decoration: _inputDecoration(label),
      items: <DropdownMenuItem<T>>[
        for (final item in items)
          DropdownMenuItem<T>(value: item, child: Text(labelBuilder(item))),
      ],
      onChanged: _processing || items.length <= 1
          ? null
          : (selected) {
              if (selected != null) onChanged(selected);
            },
    );
  }
}

class _CropPreview extends StatelessWidget {
  const _CropPreview({required this.region, required this.semanticsLabel});

  final ({double x, double y, double width, double height}) region;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      image: true,
      label: semanticsLabel,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Container(
          key: const ValueKey<String>('image-tools-crop-preview'),
          height: 96,
          width: double.infinity,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final canvasWidth = constraints.maxWidth;
              final canvasHeight = constraints.maxHeight;
              return Stack(
                children: <Widget>[
                  Positioned(
                    left: canvasWidth * region.x / 100,
                    top: canvasHeight * region.y / 100,
                    width: math.max(1, canvasWidth * region.width / 100),
                    height: math.max(1, canvasHeight * region.height / 100),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(alpha: 0.2),
                        border: Border.all(
                          color: theme.colorScheme.primary,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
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

class _MetadataDialog extends StatefulWidget {
  const _MetadataDialog({
    required this.path,
    required this.engine,
    required this.onExportJson,
  });

  final String path;
  final ImageEngine engine;
  final Future<void> Function(ImageInfo info) onExportJson;

  @override
  State<_MetadataDialog> createState() => _MetadataDialogState();
}

class _MetadataDialogState extends State<_MetadataDialog> {
  final CancellationToken _cancel = CancellationToken();
  late Future<ImageInfo> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<ImageInfo> _load() =>
      widget.engine.identify(File(widget.path), cancel: _cancel);

  void _retry() {
    setState(() {
      _future = _load();
    });
  }

  @override
  void dispose() {
    _cancel.cancel('Диалог закрыт');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        l10n.tr(
          'imageTools.metadataTitle',
          params: <String, String>{'name': p.basename(widget.path)},
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: FutureBuilder<ImageInfo>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(l10n.tr('imageTools.metadataLoading')),
                    ),
                  ],
                ),
              );
            }
            if (snapshot.hasError) {
              final error = snapshot.error;
              final message = error is AppException ? error.message : '$error';
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.tr(
                      'imageTools.metadataError',
                      params: <String, String>{'error': message},
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.tr('common.retry')),
                  ),
                ],
              );
            }
            final info = snapshot.data!;
            final entries = info.metadata.entries.toList()
              ..sort((a, b) => a.key.compareTo(b.key));
            final resolution =
                info.resolutionX != null && info.resolutionY != null
                ? '${_fmtNum(info.resolutionX!)} × ${_fmtNum(info.resolutionY!)}'
                      ' ${info.resolutionUnit ?? 'px'}'
                : null;
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr('imageTools.metadataBase'),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _MetaRow(
                      label: l10n.tr('imageTools.format'),
                      value: info.format,
                    ),
                    _MetaRow(
                      label: l10n.tr('imageTools.metadataDimensions'),
                      value: '${info.width} × ${info.height} px',
                    ),
                    if (info.depth != null)
                      _MetaRow(
                        label: l10n.tr('imageTools.metadataDepth'),
                        value: '${info.depth}',
                      ),
                    _MetaRow(
                      label: l10n.tr('imageTools.metadataColorspace'),
                      value: info.colorspace,
                    ),
                    if (resolution != null)
                      _MetaRow(
                        label: l10n.tr('imageTools.metadataResolution'),
                        value: resolution,
                      ),
                    const SizedBox(height: 12),
                    _NoticeBanner(
                      icon: info.hasGps
                          ? Icons.location_on_outlined
                          : Icons.location_off_outlined,
                      background: info.hasGps
                          ? theme.colorScheme.errorContainer
                          : theme.colorScheme.surfaceContainerHighest,
                      foreground: info.hasGps
                          ? theme.colorScheme.onErrorContainer
                          : theme.colorScheme.onSurfaceVariant,
                      title: info.hasGps
                          ? l10n.tr('imageTools.metadataGps')
                          : l10n.tr('imageTools.metadataNoGps'),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.tr(
                        'imageTools.metadataTags',
                        params: <String, String>{'count': '${entries.length}'},
                      ),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    if (entries.isEmpty)
                      Text(
                        l10n.tr('imageTools.metadataEmpty'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      for (final entry in entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              SelectableText(
                                entry.key,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              SelectableText(
                                entry.value,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.close')),
        ),
        TextButton.icon(
          onPressed: _exportJson,
          icon: const Icon(Icons.data_object),
          label: Text(l10n.tr('imageTools.metadataExportJson')),
        ),
        if (_isJpegPath(widget.path))
          TextButton.icon(
            onPressed: _editExif,
            icon: const Icon(Icons.edit_outlined),
            label: Text(l10n.tr('imageTools.metadataEdit')),
          ),
        FilledButton.tonalIcon(
          onPressed: () =>
              Navigator.of(context)
                  .pop(const _MetadataDialogResult(_MetadataAction.strip)),
          icon: const Icon(Icons.auto_fix_off_outlined),
          label: Text(l10n.tr('imageTools.metadataStripAction')),
        ),
      ],
    );
  }

  bool _isJpegPath(String path) {
    final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
    return const <String>{'jpg', 'jpeg', 'jpe', 'jfif'}.contains(ext);
  }

  Future<void> _exportJson() async {
    ImageInfo info;
    try {
      info = await _future;
    } on Object {
      return;
    }
    if (!mounted) return;
    await widget.onExportJson(info);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _editExif() async {
    ImageInfo info;
    try {
      info = await _future;
    } on Object {
      return;
    }
    if (!mounted) return;
    final request = await showDialog<ExifEditRequest>(
      context: context,
      builder: (_) => _EditMetadataDialog(path: widget.path, info: info),
    );
    if (request != null && mounted) {
      Navigator.of(
        context,
      ).pop(_MetadataDialogResult(_MetadataAction.edit, editRequest: request));
    }
  }

  String _fmtNum(double value) {
    if (value == value.roundToDouble()) return value.round().toString();
    return value.toStringAsFixed(2);
  }
}

enum _MetadataAction { strip, edit }

class _MetadataDialogResult {
  const _MetadataDialogResult(this.action, {this.editRequest});

  final _MetadataAction action;
  final ExifEditRequest? editRequest;
}

class _EditMetadataDialog extends StatefulWidget {
  const _EditMetadataDialog({required this.path, required this.info});

  final String path;
  final ImageInfo info;

  @override
  State<_EditMetadataDialog> createState() => _EditMetadataDialogState();
}

class _EditMetadataDialogState extends State<_EditMetadataDialog> {
  late final TextEditingController _descriptionController;
  late final TextEditingController _artistController;
  late final TextEditingController _copyrightController;
  late final TextEditingController _softwareController;
  late final TextEditingController _dateTimeController;
  late final TextEditingController _latitudeController;
  late final TextEditingController _longitudeController;
  bool _removeGps = false;
  String? _error;

  static String _tagValue(Map<String, String> metadata, String tag) {
    final wanted = 'exif:$tag'.toLowerCase();
    for (final entry in metadata.entries) {
      if (entry.key.toLowerCase() == wanted) return entry.value;
    }
    return '';
  }

  static String _formatCoord(double? value) {
    if (value == null) return '';
    var text = value.toStringAsFixed(6);
    if (text.contains('.')) {
      text = text.replaceFirst(RegExp(r'0+$'), '');
      text = text.replaceFirst(RegExp(r'\.$'), '');
    }
    return text;
  }

  @override
  void initState() {
    super.initState();
    final metadata = widget.info.metadata;
    final gps = parseExifGpsFromMetadata(metadata);
    _descriptionController = TextEditingController(
      text: _tagValue(metadata, 'ImageDescription'),
    );
    _artistController = TextEditingController(
      text: _tagValue(metadata, 'Artist'),
    );
    _copyrightController = TextEditingController(
      text: _tagValue(metadata, 'Copyright'),
    );
    _softwareController = TextEditingController(
      text: _tagValue(metadata, 'Software'),
    );
    _dateTimeController = TextEditingController(
      text: _tagValue(metadata, 'DateTime'),
    );
    _latitudeController = TextEditingController(
      text: _formatCoord(gps.latitude),
    );
    _longitudeController = TextEditingController(
      text: _formatCoord(gps.longitude),
    );
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _artistController.dispose();
    _copyrightController.dispose();
    _softwareController.dispose();
    _dateTimeController.dispose();
    _latitudeController.dispose();
    _longitudeController.dispose();
    super.dispose();
  }

  void _save() {
    final l10n = AppLocalizations.of(context);
    final latText = _latitudeController.text.trim().replaceAll(',', '.');
    final lonText = _longitudeController.text.trim().replaceAll(',', '.');
    var removeGps = _removeGps;
    double? latitude;
    double? longitude;
    if (!removeGps) {
      if (latText.isEmpty && lonText.isEmpty) {
        removeGps = true;
      } else if (latText.isEmpty || lonText.isEmpty) {
        setState(() => _error = l10n.tr('imageTools.edit.invalidCoords'));
        return;
      } else {
        latitude = double.tryParse(latText);
        longitude = double.tryParse(lonText);
        if (latitude == null || longitude == null) {
          setState(() => _error = l10n.tr('imageTools.edit.invalidCoords'));
          return;
        }
        if (latitude.abs() > 90 || longitude.abs() > 180) {
          setState(() => _error = l10n.tr('imageTools.edit.invalidRange'));
          return;
        }
      }
    }
    final dateTime = _dateTimeController.text.trim();
    if (dateTime.isNotEmpty &&
        !RegExp(r'^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}$').hasMatch(dateTime)) {
      setState(() => _error = l10n.tr('imageTools.edit.invalidDate'));
      return;
    }
    final request = ExifEditRequest(
      imageDescription: _descriptionController.text.trim(),
      artist: _artistController.text.trim(),
      copyright: _copyrightController.text.trim(),
      software: _softwareController.text.trim(),
      dateTime: dateTime,
      latitude: latitude,
      longitude: longitude,
      removeGps: removeGps,
    );
    Navigator.of(context).pop(request);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        l10n.tr(
          'imageTools.metadataEditTitle',
          params: <String, String>{'name': p.basename(widget.path)},
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                l10n.tr('imageTools.edit.note'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              _field(
                controller: _descriptionController,
                label: l10n.tr('imageTools.edit.description'),
              ),
              _field(
                controller: _artistController,
                label: l10n.tr('imageTools.edit.artist'),
              ),
              _field(
                controller: _copyrightController,
                label: l10n.tr('imageTools.edit.copyright'),
              ),
              _field(
                controller: _softwareController,
                label: l10n.tr('imageTools.edit.software'),
              ),
              _field(
                controller: _dateTimeController,
                label: l10n.tr('imageTools.edit.dateTime'),
                hint: l10n.tr('imageTools.edit.dateTimeHint'),
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _field(
                      controller: _latitudeController,
                      label: l10n.tr('imageTools.edit.latitude'),
                      hint: l10n.tr('imageTools.edit.coordsHint'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _field(
                      controller: _longitudeController,
                      label: l10n.tr('imageTools.edit.longitude'),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(l10n.tr('imageTools.edit.removeGps')),
                value: _removeGps,
                onChanged: (value) => setState(() => _removeGps = value),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(onPressed: _save, child: Text(l10n.tr('common.save'))),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}
