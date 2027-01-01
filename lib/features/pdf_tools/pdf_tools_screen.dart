import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide ImageInfo;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/crypto/cms_inspector.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/pdf/pdf_redaction_planner.dart';
import '../../core/pdf/pdf_signature_extractor.dart';
import '../../core/pdf/pii_detector.dart';
import '../../core/providers.dart';
import '../../core/security/secure_cards_service.dart';
import '../../engines/pdf/pdf_engine.dart';
import '../shell/shell_tab_provider.dart';
import 'pdf_plan_codec.dart';
import 'secure_cards_screen.dart';
import 'signature_inspection_view.dart';

/// Инструменты PDF-студии (SPEC Этап 3).
enum PdfToolMode {
  merge,
  split,
  compress,
  encrypt,
  decrypt,
  editor,
  redact,
  clean,
  stamp,
  forms,
  signature,
  compare,
  print,
  qr,
  repair,
  extract,
  metadata,
  toImages,
  flatten,
}

extension on PdfToolMode {
  String get titleKey {
    switch (this) {
      case PdfToolMode.merge:
        return 'pdf.tool.merge';
      case PdfToolMode.split:
        return 'pdf.tool.split';
      case PdfToolMode.compress:
        return 'pdf.tool.compress';
      case PdfToolMode.encrypt:
        return 'pdf.tool.encrypt';
      case PdfToolMode.decrypt:
        return 'pdf.tool.decrypt';
      case PdfToolMode.editor:
        return 'pdf.tool.editor';
      case PdfToolMode.redact:
        return 'pdf.tool.redact';
      case PdfToolMode.clean:
        return 'pdf.tool.clean';
      case PdfToolMode.stamp:
        return 'pdf.tool.stamp';
      case PdfToolMode.forms:
        return 'pdf.tool.forms';
      case PdfToolMode.signature:
        return 'pdf.tool.signature';
      case PdfToolMode.compare:
        return 'pdf.tool.compare';
      case PdfToolMode.print:
        return 'pdf.tool.print';
      case PdfToolMode.qr:
        return 'pdf.tool.qr';
      case PdfToolMode.repair:
        return 'pdf.tool.repair';
      case PdfToolMode.extract:
        return 'pdf.tool.extract';
      case PdfToolMode.metadata:
        return 'pdf.tool.metadata';
      case PdfToolMode.toImages:
        return 'pdf.tool.toImages';
      case PdfToolMode.flatten:
        return 'pdf.tool.flatten';
    }
  }

  String get descKey => '$titleKey.desc';

  IconData get icon {
    switch (this) {
      case PdfToolMode.merge:
        return Icons.call_merge;
      case PdfToolMode.split:
        return Icons.call_split;
      case PdfToolMode.compress:
        return Icons.compress;
      case PdfToolMode.encrypt:
        return Icons.lock_outline;
      case PdfToolMode.decrypt:
        return Icons.lock_open_outlined;
      case PdfToolMode.editor:
        return Icons.dashboard_customize_outlined;
      case PdfToolMode.redact:
        return Icons.visibility_off_outlined;
      case PdfToolMode.clean:
        return Icons.cleaning_services_outlined;
      case PdfToolMode.stamp:
        return Icons.approval_outlined;
      case PdfToolMode.forms:
        return Icons.edit_document;
      case PdfToolMode.signature:
        return Icons.verified_user_outlined;
      case PdfToolMode.compare:
        return Icons.compare_arrows;
      case PdfToolMode.print:
        return Icons.print_outlined;
      case PdfToolMode.qr:
        return Icons.qr_code_2;
      case PdfToolMode.repair:
        return Icons.build_outlined;
      case PdfToolMode.extract:
        return Icons.inventory_2_outlined;
      case PdfToolMode.metadata:
        return Icons.edit_note_outlined;
      case PdfToolMode.toImages:
        return Icons.photo_library_outlined;
      case PdfToolMode.flatten:
        return Icons.layers_clear_outlined;
    }
  }
}

const List<({String key, String labelKey})> _pdfMetadataFields =
    <({String key, String labelKey})>[
      (key: 'title', labelKey: 'pdf.metadata.field.title'),
      (key: 'author', labelKey: 'pdf.metadata.field.author'),
      (key: 'subject', labelKey: 'pdf.metadata.field.subject'),
      (key: 'keywords', labelKey: 'pdf.metadata.field.keywords'),
      (key: 'creator', labelKey: 'pdf.metadata.field.creator'),
      (key: 'producer', labelKey: 'pdf.metadata.field.producer'),
      (key: 'creationDate', labelKey: 'pdf.metadata.field.creationDate'),
      (key: 'modDate', labelKey: 'pdf.metadata.field.modDate'),
    ];

class _ValidationError implements Exception {
  const _ValidationError(this.message);

  final String message;
}

/// Страница в визуальном редакторе (до применения плана).
class _EditorPage {
  const _EditorPage({
    this.id = 0,
    this.sourcePage,
    this.rotation = 0,
    this.crop,
    this.autoTrim = false,
    this.normalize,
    this.blankSize = const PdfTargetSize(595.28, 841.89),
    this.background = PdfBackgroundStyle.white,
  });

  /// Уникальный идентификатор экземпляра страницы для ключей reorder-списка.
  final int id;
  final int? sourcePage;
  final int rotation;
  final PdfMargins? crop;
  final bool autoTrim;
  final PdfTargetSize? normalize;
  final PdfTargetSize blankSize;
  final PdfBackgroundStyle background;

  bool get isBlank => sourcePage == null;

  _EditorPage copyWith({
    int? id,
    int? rotation,
    PdfMargins? crop,
    bool clearCrop = false,
    bool? autoTrim,
    PdfTargetSize? normalize,
    bool clearNormalize = false,
    PdfTargetSize? blankSize,
    PdfBackgroundStyle? background,
  }) => _EditorPage(
    id: id ?? this.id,
    sourcePage: sourcePage,
    rotation: rotation ?? this.rotation,
    crop: clearCrop ? null : (crop ?? this.crop),
    autoTrim: autoTrim ?? this.autoTrim,
    normalize: clearNormalize ? null : (normalize ?? this.normalize),
    blankSize: blankSize ?? this.blankSize,
    background: background ?? this.background,
  );

  Map<String, Object?> encode() => encodePdfPagePlanItem(
    isBlank
        ? PdfPagePlanItem.blank(
            size: blankSize,
            background: background,
            rotation: rotation,
          )
        : PdfPagePlanItem.source(
            sourcePage!,
            rotation: rotation,
            crop: crop,
            autoTrim: autoTrim,
            normalize: normalize,
          ),
  );
}

/// Экран PDF-студии: объединение/разбиение, сжатие, шифрование, редактор
/// страниц, True Redaction с поиском PII, метаданные/PDF/A, водяные знаки и
/// штампы, AcroForm + защищённые карточки, инспектор подписей, Diff, печатные
/// раскладки, QR-разделители, восстановление и линеаризация.
class PdfToolsScreen extends ConsumerStatefulWidget {
  const PdfToolsScreen({
    super.key,
    this.initialFiles = const <String>[],
    this.initialOutputDir,
    this.initialMode = PdfToolMode.merge,
  });

  final List<String> initialFiles;
  final String? initialOutputDir;
  final PdfToolMode initialMode;

  @override
  ConsumerState<PdfToolsScreen> createState() => _PdfToolsScreenState();
}

class _PdfToolsScreenState extends ConsumerState<PdfToolsScreen> {
  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};
  PdfToolMode _mode = PdfToolMode.merge;
  bool _processing = false;
  String? _outputDir;
  final ScrollController _scrollController = ScrollController();

  final TextEditingController _sourcePassword = TextEditingController();

  // Разбиение.
  String _splitMode = 'ranges';
  int _splitBookmarkDepth = 0;
  final TextEditingController _splitRanges = TextEditingController(
    text: '1-3, 5',
  );
  final TextEditingController _splitStep = TextEditingController(text: '10');
  final TextEditingController _splitMaxKb = TextEditingController(text: '2048');

  // Сжатие.
  PdfCompressionPreset _compressPreset = PdfCompressionPreset.office;
  bool _compressTargetEnabled = false;
  final TextEditingController _compressTarget = TextEditingController(
    text: '500',
  );
  String _compressUnit = 'kb';
  bool _compressBitonal = false;
  bool _compressLinearize = true;

  // Шифрование/расшифровка.
  final TextEditingController _userPassword = TextEditingController();
  final TextEditingController _ownerPassword = TextEditingController();
  final Map<String, bool> _permissions = <String, bool>{
    'print': true,
    'printHighQuality': true,
    'copy': true,
    'modify': true,
    'annotate': true,
    'forms': true,
    'assemble': true,
    'accessibility': true,
  };
  final TextEditingController _decryptPassword = TextEditingController();

  // Визуальный редактор.
  List<_EditorPage> _editorPages = <_EditorPage>[];
  int _editorPageId = 0;
  int? _editorSelected = 0;
  String? _editorSourcePath;
  bool _editorLoading = false;
  bool _editorLoaded = false;
  String _editorPassword = '';
  String _blankBackground = 'white';
  String _blankFormat = 'a4p';
  Directory? _thumbDir;
  int _thumbCounter = 0;
  int _thumbRevision = 0;

  // Редакция.
  bool _redactAutoPii = true;
  final Set<PiiType> _selectedPiiTypes = PiiType.values.toSet();
  final List<Map<String, Object?>> _manualRegions = <Map<String, Object?>>[];
  final TextEditingController _redactPage = TextEditingController(text: '1');
  final TextEditingController _redactLeft = TextEditingController(text: '10');
  final TextEditingController _redactTop = TextEditingController(text: '10');
  final TextEditingController _redactRight = TextEditingController(text: '50');
  final TextEditingController _redactBottom = TextEditingController(text: '20');
  String? _piiCheckMessage;

  // PDF/A.
  String _pdfaConformance = '2b';

  // Штампы.
  String _stampKind = 'watermark';
  final TextEditingController _wmText = TextEditingController(text: 'КОПИЯ');
  final TextEditingController _wmOpacity = TextEditingController(text: '0.18');
  final TextEditingController _wmFontSize = TextEditingController(text: '42');
  final TextEditingController _wmAngle = TextEditingController(text: '-35');
  final TextEditingController _wmColor = TextEditingController(text: '#1565C0');
  bool _wmTile = false;
  final TextEditingController _pnTemplate = TextEditingController(
    text: 'Страница {page} из {total}',
  );
  final TextEditingController _pnStart = TextEditingController(text: '1');
  String _pnAlign = 'center';
  final TextEditingController _pnFontSize = TextEditingController(text: '10');
  final TextEditingController _pnMargin = TextEditingController(text: '24');
  final TextEditingController _pnColor = TextEditingController(text: '#424242');
  final TextEditingController _batesPrefix = TextEditingController(
    text: 'ДОК-',
  );
  final TextEditingController _batesSuffix = TextEditingController();
  final TextEditingController _batesStart = TextEditingController(text: '1');
  final TextEditingController _batesDigits = TextEditingController(text: '6');
  String _batesAlign = 'right';
  final TextEditingController _batesFontSize = TextEditingController(text: '9');
  final TextEditingController _batesMargin = TextEditingController(text: '20');
  final TextEditingController _batesColor = TextEditingController(
    text: '#212121',
  );
  final TextEditingController _stampTitle = TextEditingController(
    text: 'Документ подписан электронной подписью',
  );
  final TextEditingController _stampLines = TextEditingController(
    text: 'Владелец: Иванов И.И.\nСертификат: 00 AA 11 22',
  );
  final TextEditingController _stampX = TextEditingController(text: '48');
  final TextEditingController _stampY = TextEditingController(text: '48');
  final TextEditingController _stampWidth = TextEditingController(text: '280');
  final TextEditingController _stampHeight = TextEditingController(text: '112');
  final TextEditingController _stampPage = TextEditingController();
  String? _stampImagePath;

  // Формы и карточки.
  List<PdfFormField> _formFields = <PdfFormField>[];
  final Map<String, TextEditingController> _formValues =
      <String, TextEditingController>{};
  final Map<String, bool> _formChecks = <String, bool>{};
  final Map<String, String?> _formChoices = <String, String?>{};
  bool _formLoaded = false;
  bool _formLoading = false;
  bool _formFlatten = true;
  List<SecureCardData> _cards = <SecureCardData>[];
  String? _selectedCardId;

  // Подписи.
  bool _sigBusy = false;
  CmsInspectionResult? _sigInspection;
  List<PdfSignatureInspection>? _sigPdfInspections;
  String? _sigError;
  String? _sigFileName;

  // Сравнение.
  String _diffMode = 'both';
  String _diffTextMode = 'words';
  final TextEditingController _diffDpi = TextEditingController(text: '96');

  // Печать.
  String _printLayout = 'nUp';
  int _printPerSheet = 4;
  bool _printLandscape = false;
  final TextEditingController _printDpi = TextEditingController(text: '200');

  // QR.
  String _qrSubmode = 'split';
  final TextEditingController _qrDpi = TextEditingController(text: '120');
  final TextEditingController _qrPayloads = TextEditingController(
    text: 'Договор 1\nАкт 2',
  );
  final TextEditingController _qrTitle = TextEditingController(
    text: 'QR-разделитель',
  );

  // Извлечение данных из PDF.
  final Set<String> _extractParts = <String>{
    'text',
    'tables',
    'images',
    'attachments',
  };

  // Метаданные.
  final Map<String, TextEditingController> _metadataControllers =
      <String, TextEditingController>{
        for (final field in _pdfMetadataFields)
          field.key: TextEditingController(),
      };
  bool _metadataStripAll = false;
  bool _metadataRemoveAttachments = false;

  // PDF → изображения.
  final TextEditingController _toImagesPages = TextEditingController();
  final TextEditingController _toImagesDpi = TextEditingController(text: '150');
  final TextEditingController _toImagesQuality = TextEditingController(
    text: '85',
  );
  String _toImagesFormat = 'png';
  bool _toImagesGrayscale = false;

  // Flatten аннотаций и форм.
  bool _flattenAnnotations = true;
  bool _flattenForms = true;
  bool _flattenRemoveAnnotations = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _outputDir = widget.initialOutputDir;
    _appendPaths(widget.initialFiles);
    unawaited(_loadCards());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    for (final controller in <TextEditingController>[
      _sourcePassword,
      _splitRanges,
      _splitStep,
      _splitMaxKb,
      _compressTarget,
      _userPassword,
      _ownerPassword,
      _decryptPassword,
      _redactPage,
      _redactLeft,
      _redactTop,
      _redactRight,
      _redactBottom,
      _wmText,
      _wmOpacity,
      _wmFontSize,
      _wmAngle,
      _wmColor,
      _pnTemplate,
      _pnStart,
      _pnFontSize,
      _pnMargin,
      _pnColor,
      _batesPrefix,
      _batesSuffix,
      _batesStart,
      _batesDigits,
      _batesFontSize,
      _batesMargin,
      _batesColor,
      _stampTitle,
      _stampLines,
      _stampX,
      _stampY,
      _stampWidth,
      _stampHeight,
      _stampPage,
      _diffDpi,
      _printDpi,
      _qrDpi,
      _qrPayloads,
      _qrTitle,
      _toImagesPages,
      _toImagesDpi,
      _toImagesQuality,
      ..._metadataControllers.values,
      ..._formValues.values,
    ]) {
      controller.dispose();
    }
    final dir = _thumbDir;
    if (dir != null && dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException catch (error) {
        debugPrint('Не удалось удалить временные миниатюры PDF: $error');
      }
    }
    super.dispose();
  }

  /* ------------------------------------------------------------ helpers */

  String? get _sourcePasswordValue {
    final value = _sourcePassword.text.trim();
    return value.isEmpty ? null : value;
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
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  void _openJobs() {
    final tabController = ref.read(selectedTabProvider.notifier);
    Navigator.of(context).popUntil((route) => route.isFirst);
    tabController.select(2);
  }

  Future<void> _pickFiles() async {
    try {
      final List<String> allowed;
      if (_mode == PdfToolMode.signature) {
        allowed = const <String>['pdf', 'sig', 'p7s'];
      } else if (_mode == PdfToolMode.merge) {
        allowed = const <String>[
          'pdf',
          'docx',
          'doc',
          'odt',
          'rtf',
          'txt',
          'html',
          'xlsx',
          'xls',
          'ods',
          'csv',
          'tsv',
          'pptx',
          'ppt',
          'odp',
          'epub',
          'fb2',
          'djvu',
          'jpg',
          'jpeg',
          'png',
          'webp',
          'bmp',
          'tiff',
        ];
      } else {
        allowed = const <String>['pdf'];
      }
      final selected = await FilePicker.pickFiles(
        dialogTitle: context.tr('pdf.files'),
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
          context.tr(
            'pdf.addedFiles',
            params: <String, String>{'count': '$added'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickStampImage() async {
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: context.tr('pdf.stamp.image'),
        type: FileType.custom,
        allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
      );
      String? path;
      for (final file in selected) {
        if (file.path != null) {
          path = file.path;
          break;
        }
      }
      if (path == null || !mounted) return;
      setState(() => _stampImagePath = path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickOutputDir() async {
    if (Platform.isAndroid) {
      _showSnack(context.tr('pdf.dirUnsupported'));
      return;
    }
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: context.tr('pdf.outputDir'),
      );
      if (uri == null) return;
      if (uri.scheme != 'file') {
        if (!mounted) return;
        _showSnack(context.tr('pdf.dirUnsupported'));
        return;
      }
      final directory = Directory(uri.toFilePath());
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      if (!mounted) return;
      setState(() => _outputDir = directory.path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.pickError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  List<File> _requireFiles(int minimum) {
    if (_files.length < minimum) {
      throw _ValidationError(
        context.tr(
          'pdf.needFiles',
          params: <String, String>{'count': '$minimum'},
        ),
      );
    }
    final result = <File>[];
    for (var i = 0; i < minimum; i++) {
      final file = File(_files[i]);
      if (!file.existsSync()) {
        throw _ValidationError('${context.tr('pdf.files')}: ${_files[i]}');
      }
      result.add(file);
    }
    return result;
  }

  List<File> _requireExactFiles(int count) {
    if (_files.length != count) {
      throw _ValidationError(
        context.tr(
          'pdf.needExactFiles',
          params: <String, String>{'count': '$count'},
        ),
      );
    }
    final result = <File>[];
    for (final path in _files) {
      final file = File(path);
      if (!file.existsSync()) {
        throw _ValidationError('${context.tr('pdf.files')}: $path');
      }
      result.add(file);
    }
    return result;
  }

  Map<String, Object?> _withOutput(Map<String, Object?> input) {
    if (_outputDir != null && _outputDir!.trim().isNotEmpty) {
      input['outputDir'] = _outputDir;
    }
    return input;
  }

  double _readDouble(
    TextEditingController controller,
    String labelKey, {
    double? min,
    double? max,
  }) {
    final label = context.tr(labelKey);
    final raw = controller.text.trim().replaceAll(',', '.');
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite) {
      throw _ValidationError('$label: ${controller.text.trim()}');
    }
    if (min != null && value < min) {
      throw _ValidationError('$label: ${controller.text.trim()} (< $min)');
    }
    if (max != null && value > max) {
      throw _ValidationError('$label: ${controller.text.trim()} (> $max)');
    }
    return value;
  }

  int _readInt(
    TextEditingController controller,
    String labelKey, {
    int? min,
    int? max,
  }) {
    final label = context.tr(labelKey);
    final value = int.tryParse(controller.text.trim());
    if (value == null) {
      throw _ValidationError('$label: ${controller.text.trim()}');
    }
    if (min != null && value < min) {
      throw _ValidationError('$label: ${controller.text.trim()} (< $min)');
    }
    if (max != null && value > max) {
      throw _ValidationError('$label: ${controller.text.trim()} (> $max)');
    }
    return value;
  }

  int _readColor(TextEditingController controller) {
    final raw = controller.text.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(raw)) {
      throw _ValidationError(
        '${context.tr('pdf.stamp.color')}: ${controller.text.trim()}',
      );
    }
    return 0xFF000000 | int.parse(raw, radix: 16);
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } on _ValidationError catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.validation',
          params: <String, String>{'error': error.message},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _enqueue(
    String kind,
    Map<String, Object?> input,
    String actionName,
  ) async {
    if (_processing) return;
    setState(() => _processing = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      await queue.enqueue(JobRequest(kind: kind, input: input));
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pdf.addedToQueue',
          params: <String, String>{'name': actionName},
        ),
        action: SnackBarAction(
          label: context.tr('pdf.openJobs'),
          onPressed: _openJobs,
        ),
      );
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _submit(
    String kind,
    Map<String, Object?> input,
    String actionKey,
  ) => _enqueue(kind, input, context.tr(actionKey));

  void _selectMode(PdfToolMode mode) {
    setState(() => _mode = mode);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (mode == PdfToolMode.forms) {
      unawaited(_loadCards());
    }
  }

  /* ------------------------------------------------------ cards/forms */

  Future<void> _loadCards() async {
    try {
      final service = await ref.read(secureCardsServiceProvider.future);
      final cards = await service.listCards();
      if (!mounted) return;
      setState(() {
        _cards = cards;
        if (_selectedCardId != null &&
            !cards.any((card) => card.id == _selectedCardId)) {
          _selectedCardId = null;
        }
      });
    } on Object catch (error) {
      debugPrint('Карточки реквизитов недоступны: $error');
    }
  }

  Future<void> _openCards() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SecureCardsScreen()));
    await _loadCards();
  }

  Future<void> _loadFormFields() async {
    if (_formLoading) return;
    final files = _requireFiles(1);
    setState(() => _formLoading = true);
    try {
      final engine = ref.read(pdfEngineProvider);
      final fields = await engine.formFields(
        files.first,
        password: _sourcePasswordValue,
      );
      if (!mounted) return;
      for (final controller in _formValues.values) {
        controller.dispose();
      }
      _formValues.clear();
      _formChecks.clear();
      _formChoices.clear();
      for (final field in fields) {
        _formValues[field.name] = TextEditingController(
          text: field.value ?? '',
        );
        _formChecks[field.name] = _isTruthyValue(field.value);
        if (field.options.isNotEmpty) {
          final value = field.value;
          _formChoices[field.name] =
              value != null && field.options.contains(value)
              ? value
              : field.options.first;
        }
      }
      setState(() {
        _formFields = fields;
        _formLoaded = true;
        _formLoading = false;
      });
      if (fields.isEmpty) {
        _showSnack(context.tr('pdf.forms.noFields'));
      } else {
        _showSnack(
          context.tr(
            'pdf.forms.fieldsLoaded',
            params: <String, String>{'count': '${fields.length}'},
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _formLoading = false);
      _showSnack(
        context.tr(
          'pdf.forms.loadError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  bool _isTruthyValue(String? value) {
    final text = (value ?? '').trim().toLowerCase();
    if (text.isEmpty) return false;
    return text != 'off' &&
        text != 'false' &&
        text != 'no' &&
        text != '0' &&
        text != 'нет' &&
        text != '/off';
  }

  void _applySelectedCardToForm() {
    final cardId = _selectedCardId;
    if (cardId == null) return;
    SecureCardData? card;
    for (final item in _cards) {
      if (item.id == cardId) {
        card = item;
        break;
      }
    }
    if (card == null || !_formLoaded) {
      if (!_formLoaded) _showSnack(context.tr('pdf.forms.needFields'));
      return;
    }
    var applied = 0;
    for (final field in _formFields) {
      final raw = card.fields[field.name];
      if (raw == null) continue;
      if (field.type == 'checkbox') {
        _formChecks[field.name] = _isTruthyValue(raw);
        applied++;
      } else if ((field.type == 'choice' || field.type == 'radio') &&
          field.options.isNotEmpty) {
        if (field.options.contains(raw)) {
          _formChoices[field.name] = raw;
          applied++;
        }
      } else {
        _formValues[field.name]?.text = raw;
        applied++;
      }
    }
    setState(() {});
    _showSnack(
      applied > 0
          ? context.tr('pdf.forms.cardApplied')
          : context.tr('pdf.forms.needFields'),
    );
  }

  Map<String, String> _collectFormValues() {
    final values = <String, String>{};
    for (final field in _formFields) {
      if (field.readOnly ||
          field.type == 'button' ||
          field.type == 'signature') {
        continue;
      }
      if (field.type == 'checkbox') {
        values[field.name] = (_formChecks[field.name] ?? false)
            ? 'true'
            : 'false';
      } else if ((field.type == 'choice' || field.type == 'radio') &&
          field.options.isNotEmpty) {
        final selected = _formChoices[field.name];
        if (selected != null) values[field.name] = selected;
      } else {
        final text = _formValues[field.name]?.text.trim() ?? '';
        if (text.isNotEmpty) values[field.name] = text;
      }
    }
    return values;
  }

  /* ---------------------------------------------------------- editor */

  int _nextEditorPageId() => ++_editorPageId;

  Future<void> _loadEditorPages() async {
    if (_editorLoading) return;
    final files = _requireFiles(1);
    final source = files.first;
    setState(() => _editorLoading = true);
    try {
      final engine = ref.read(pdfEngineProvider);
      final geometries = await engine.pageGeometries(
        source,
        password: _sourcePasswordValue,
      );
      if (!mounted) return;
      var dir = _thumbDir;
      if (dir == null || !dir.existsSync()) {
        dir = await Directory.systemTemp.createTemp('of_pdf_thumbs_');
        _thumbDir = dir;
      }
      setState(() {
        _editorSourcePath = source.path;
        _editorPassword = _sourcePasswordValue ?? '';
        _editorPageId = 0;
        _editorPages = <_EditorPage>[
          for (var i = 0; i < geometries.length; i++)
            _EditorPage(id: _nextEditorPageId(), sourcePage: i),
        ];
        _editorSelected = _editorPages.isEmpty ? null : 0;
        _editorLoaded = true;
        _editorLoading = false;
        _thumbRevision++;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _editorLoading = false);
      _showSnack(
        context.tr(
          'pdf.editor.loadError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _selectEditorPage(int index) {
    if (index < 0 || index >= _editorPages.length) return;
    setState(() => _editorSelected = index);
  }

  void _updateSelectedEditorPage(_EditorPage Function(_EditorPage) update) {
    final index = _editorSelected;
    if (index == null || index < 0 || index >= _editorPages.length) return;
    setState(() {
      _editorPages[index] = update(_editorPages[index]);
    });
  }

  void _moveEditorPage(int delta) {
    final index = _editorSelected;
    if (index == null) return;
    final target = index + delta;
    if (target < 0 || target >= _editorPages.length) return;
    setState(() {
      final page = _editorPages.removeAt(index);
      _editorPages.insert(target, page);
      _editorSelected = target;
    });
  }

  void _reorderEditorPage(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _editorPages.length) return;
    final target = newIndex.clamp(0, _editorPages.length - 1);
    if (target == oldIndex) return;
    setState(() {
      final page = _editorPages.removeAt(oldIndex);
      _editorPages.insert(target, page);
      _editorSelected = target;
    });
  }

  void _rotateEditorPage() {
    _updateSelectedEditorPage(
      (page) => page.copyWith(rotation: (page.rotation + 90) % 360),
    );
    _showSnack(context.tr('pdf.editor.pageRotated'));
  }

  void _duplicateEditorPage() {
    final index = _editorSelected;
    if (index == null) return;
    setState(() {
      _editorPages.insert(
        index + 1,
        _editorPages[index].copyWith(id: _nextEditorPageId()),
      );
      _editorSelected = index + 1;
      _thumbRevision++;
    });
    _showSnack(context.tr('pdf.editor.pageDuplicated'));
  }

  void _deleteEditorPage() {
    final index = _editorSelected;
    if (index == null) return;
    if (_editorPages.length <= 1) {
      _showSnack(context.tr('pdf.editor.cannotDeleteLast'));
      return;
    }
    setState(() {
      _editorPages.removeAt(index);
      _editorSelected = index >= _editorPages.length
          ? _editorPages.length - 1
          : index;
      _thumbRevision++;
    });
    _showSnack(context.tr('pdf.editor.pageRemoved'));
  }

  void _addBlankEditorPage() {
    final size = switch (_blankFormat) {
      'a4l' => PdfTargetSize.a4Landscape,
      'letter' => const PdfTargetSize(612, 792),
      _ => PdfTargetSize.a4Portrait,
    };
    setState(() {
      _editorPages.add(
        _EditorPage(
          id: _nextEditorPageId(),
          blankSize: size,
          background: switch (_blankBackground) {
            'grid' => PdfBackgroundStyle.grid,
            'ruled' => PdfBackgroundStyle.ruled,
            _ => PdfBackgroundStyle.white,
          },
        ),
      );
      _editorSelected = _editorPages.length - 1;
    });
    _showSnack(context.tr('pdf.editor.blankAdded'));
  }

  Future<void> _openCropDialog() async {
    final index = _editorSelected;
    if (index == null) return;
    final current = _editorPages[index].crop ?? const PdfMargins();
    final left = TextEditingController(text: '${current.left.round()}');
    final top = TextEditingController(text: '${current.top.round()}');
    final right = TextEditingController(text: '${current.right.round()}');
    final bottom = TextEditingController(text: '${current.bottom.round()}');
    final result = await showDialog<PdfMargins>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('pdf.editor.cropDialog')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('editor-crop-left'),
                    controller: left,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.tr('pdf.editor.cropLeft'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('editor-crop-top'),
                    controller: top,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.tr('pdf.editor.cropTop'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('editor-crop-right'),
                    controller: right,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.tr('pdf.editor.cropRight'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('editor-crop-bottom'),
                    controller: bottom,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.tr('pdf.editor.cropBottom'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(context.tr('common.cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('editor-crop-save'),
            onPressed: () {
              double parse(TextEditingController c) =>
                  double.tryParse(c.text.trim().replaceAll(',', '.')) ?? 0;
              final margins = PdfMargins(
                left: parse(left).clamp(0, 5000).toDouble(),
                top: parse(top).clamp(0, 5000).toDouble(),
                right: parse(right).clamp(0, 5000).toDouble(),
                bottom: parse(bottom).clamp(0, 5000).toDouble(),
              );
              Navigator.of(dialogContext).pop(margins);
            },
            child: Text(context.tr('common.save')),
          ),
        ],
      ),
    );
    left.dispose();
    top.dispose();
    right.dispose();
    bottom.dispose();
    if (result == null || !mounted) return;
    _updateSelectedEditorPage(
      (page) => page.copyWith(
        crop: result.isZero ? null : result,
        clearCrop: result.isZero,
      ),
    );
    _showSnack(context.tr('pdf.editor.cropApplied'));
  }

  /* --------------------------------------------------------- redaction */

  void _addManualRegion() {
    try {
      final page = _readInt(_redactPage, 'pdf.redact.page', min: 1);
      final left = _readDouble(
        _redactLeft,
        'pdf.redact.left',
        min: 0,
        max: 100,
      );
      final top = _readDouble(_redactTop, 'pdf.redact.top', min: 0, max: 100);
      final right = _readDouble(
        _redactRight,
        'pdf.redact.right',
        min: 0,
        max: 100,
      );
      final bottom = _readDouble(
        _redactBottom,
        'pdf.redact.bottom',
        min: 0,
        max: 100,
      );
      if (right <= left || bottom <= top) {
        throw _ValidationError(context.tr('pdf.redact.regionInvalid'));
      }
      setState(() {
        _manualRegions.add(<String, Object?>{
          'pageIndex': page - 1,
          'left': left / 100,
          'top': top / 100,
          'right': right / 100,
          'bottom': bottom / 100,
          'label': 'manual',
        });
      });
      _showSnack(context.tr('pdf.redact.regionAdded'));
    } on _ValidationError {
      _showSnack(
        context.tr(
          'pdf.validation',
          params: <String, String>{
            'error': context.tr('pdf.redact.regionInvalid'),
          },
        ),
      );
    }
  }

  Future<void> _checkPii() async {
    try {
      final files = _requireFiles(1);
      final engine = ref.read(pdfEngineProvider);
      final structured = await engine.extractStructured(
        files.first,
        password: _sourcePasswordValue,
      );
      final plan = PdfRedactionPlanner.fromPii(
        structured,
        types: _selectedPiiTypes.isEmpty ? null : _selectedPiiTypes,
      );
      if (!mounted) return;
      if (plan.isEmpty) {
        setState(() => _piiCheckMessage = context.tr('pdf.redact.noneFound'));
      } else {
        final details = plan.countsByType.entries
            .map((entry) => '${context.tr(entry.key.labelKey)}: ${entry.value}')
            .join(', ');
        setState(() {
          _piiCheckMessage = context.tr(
            'pdf.redact.found',
            params: <String, String>{
              'count': '${plan.count}',
              'details': details,
            },
          );
        });
      }
    } on _ValidationError catch (error) {
      _showSnack(error.message);
    } on Object catch (error) {
      _showSnack(
        context.tr(
          'pdf.redact.checkError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  /* --------------------------------------------------------- signature */

  Future<void> _inspectSignature() async {
    if (_sigBusy) return;
    final files = _requireFiles(1);
    final first = files.first;
    setState(() {
      _sigBusy = true;
      _sigError = null;
      _sigInspection = null;
      _sigPdfInspections = null;
      _sigFileName = p.basename(first.path);
    });
    try {
      final header = await first
          .openRead(0, 5)
          .fold<List<int>>(<int>[], (buffer, chunk) => buffer..addAll(chunk));
      final isPdf =
          p.extension(first.path).toLowerCase() == '.pdf' ||
          (header.length >= 4 &&
              header[0] == 0x25 &&
              header[1] == 0x50 &&
              header[2] == 0x44 &&
              header[3] == 0x46);
      if (isPdf) {
        final results = await PdfSignatureExtractor.inspectFile(first);
        if (!mounted) return;
        setState(() {
          _sigPdfInspections = results;
          _sigBusy = false;
        });
        if (results.isEmpty) {
          _showSnack(context.tr('pdf.signature.noSignatures'));
        }
      } else {
        final cmsBytes = await first.readAsBytes();
        final detached = _files.length > 1
            ? await File(_files[1]).readAsBytes()
            : null;
        final inspection = CmsInspector.inspect(
          cmsBytes: cmsBytes,
          detachedContent: detached,
        );
        if (!mounted) return;
        setState(() {
          _sigInspection = inspection;
          _sigBusy = false;
        });
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _sigError = context.tr(
          'pdf.signature.inspectError',
          params: <String, String>{'error': error.message},
        );
        _sigBusy = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _sigError = context.tr(
          'pdf.signature.inspectError',
          params: <String, String>{'error': '$error'},
        );
        _sigBusy = false;
      });
    }
  }

  void _useCertificateForStamp(CmsSignerResult signer) {
    final lines = <String>[
      if ((signer.commonName ?? '').trim().isNotEmpty)
        'Владелец: ${signer.commonName!.trim()}',
      if ((signer.organization ?? '').trim().isNotEmpty)
        'Организация: ${signer.organization!.trim()}',
      if ((signer.inn ?? '').trim().isNotEmpty) 'ИНН: ${signer.inn!.trim()}',
      if ((signer.ogrn ?? '').trim().isNotEmpty) 'ОГРН: ${signer.ogrn!.trim()}',
      if ((signer.snils ?? '').trim().isNotEmpty)
        'СНИЛС: ${signer.snils!.trim()}',
      if (signer.notAfter != null)
        'Действителен до: ${formatCertificateDate(signer.notAfter)}',
    ];
    setState(() {
      _stampLines.text = lines.isEmpty ? 'Владелец: —' : lines.join('\n');
      _stampKind = 'signature';
      _mode = PdfToolMode.stamp;
    });
    _showSnack(context.tr('pdf.signature.stampReady'));
  }

  /* ------------------------------------------------------- mode actions */

  Future<void> _actionMerge() async {
    final files = _requireFiles(2);
    await _submit(
      'pdf.merge',
      _withOutput(<String, Object?>{
        'sources': files.map((file) => file.path).toList(growable: false),
      }),
      'pdf.action.merge',
    );
  }

  Future<void> _actionSplit() async {
    final files = _requireFiles(1);
    final source = files.first;
    final input = <String, Object?>{
      'source': source.path,
      'mode': _splitMode,
      if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
    };
    switch (_splitMode) {
      case 'ranges':
        final raw = _splitRanges.text.trim();
        if (raw.isEmpty) {
          throw _ValidationError(context.tr('pdf.split.rangesHint'));
        }
        input['ranges'] = raw;
      case 'steps':
        input['step'] = _readInt(_splitStep, 'pdf.split.stepLabel', min: 1);
      case 'maxsize':
        final kb = _readInt(_splitMaxKb, 'pdf.split.maxSizeLabel', min: 1);
        input['maxBytes'] = kb * 1024;
      case 'bookmarks':
        input['bookmarkDepth'] = _splitBookmarkDepth;
      case 'blank':
        break;
    }
    await _submit('pdf.split', _withOutput(input), 'pdf.action.split');
  }

  Future<void> _actionCompress() async {
    final files = _requireFiles(1);
    final source = files.first;
    final input = <String, Object?>{
      'source': source.path,
      'preset': _compressPreset.name,
      'bitonalOptimize': _compressBitonal,
      'linearize': _compressLinearize,
      if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
    };
    if (_compressTargetEnabled) {
      final value = _readDouble(
        _compressTarget,
        'pdf.compress.targetSize',
        min: 0.001,
      );
      final multiplier = _compressUnit == 'mb' ? 1024 * 1024 : 1024;
      final bytes = (value * multiplier).round();
      if (bytes < 1024) {
        throw _ValidationError(context.tr('pdf.compress.targetSize'));
      }
      input['targetBytes'] = bytes;
    }
    await _submit('pdf.compress', _withOutput(input), 'pdf.action.compress');
  }

  Future<void> _actionEncrypt() async {
    final files = _requireFiles(1);
    final source = files.first;
    final user = _userPassword.text;
    final owner = _ownerPassword.text;
    if (user.trim().isEmpty && owner.trim().isEmpty) {
      throw _ValidationError(context.tr('pdf.password.required'));
    }
    await _submit(
      'pdf.encrypt',
      _withOutput(<String, Object?>{
        'source': source.path,
        'userPassword': user,
        'ownerPassword': owner,
        'permissions': Map<String, bool>.of(_permissions),
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.encrypt',
    );
  }

  Future<void> _actionDecrypt() async {
    final files = _requireFiles(1);
    final source = files.first;
    final password = _decryptPassword.text;
    if (password.trim().isEmpty) {
      throw _ValidationError(context.tr('pdf.password.required'));
    }
    await _submit(
      'pdf.decrypt',
      _withOutput(<String, Object?>{
        'source': source.path,
        'password': password,
      }),
      'pdf.action.decrypt',
    );
  }

  Future<void> _actionApplyEditorPlan() async {
    final sourcePath = _editorSourcePath;
    if (sourcePath == null || !_editorLoaded || _editorPages.isEmpty) {
      throw _ValidationError(context.tr('pdf.editor.sourceNeeded'));
    }
    if (!File(sourcePath).existsSync()) {
      throw _ValidationError('${context.tr('pdf.files')}: $sourcePath');
    }
    await _submit(
      'pdf.pagePlan',
      _withOutput(<String, Object?>{
        'source': sourcePath,
        'plan': <Map<String, Object?>>[
          for (final page in _editorPages) page.encode(),
        ],
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.applyPlan',
    );
  }

  Future<void> _actionRedact() async {
    final files = _requireFiles(1);
    final source = files.first;
    if (!_redactAutoPii && _manualRegions.isEmpty) {
      throw _ValidationError(context.tr('pdf.redact.needData'));
    }
    if (_redactAutoPii && _selectedPiiTypes.isEmpty) {
      throw _ValidationError(context.tr('pdf.redact.needData'));
    }
    await _submit(
      'pdf.redact',
      _withOutput(<String, Object?>{
        'source': source.path,
        'autoPii': _redactAutoPii,
        if (_redactAutoPii)
          'piiTypes': _selectedPiiTypes
              .map((type) => type.name)
              .toList(growable: false),
        if (_manualRegions.isNotEmpty)
          'regions': List<Map<String, Object?>>.of(_manualRegions),
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.redact',
    );
  }

  Future<void> _actionSanitize() async {
    final files = _requireFiles(1);
    final source = files.first;
    await _submit(
      'pdf.sanitizeMetadata',
      _withOutput(<String, Object?>{
        'source': source.path,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.sanitize',
    );
  }

  Future<void> _actionToPdfA() async {
    final files = _requireFiles(1);
    final source = files.first;
    await _submit(
      'pdf.toPdfA',
      _withOutput(<String, Object?>{
        'source': source.path,
        'conformance': _pdfaConformance,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.toPdfa',
    );
  }

  Future<void> _actionValidatePdfA() async {
    final files = _requireFiles(1);
    final source = files.first;
    await _submit(
      'pdf.validatePdfA',
      _withOutput(<String, Object?>{
        'source': source.path,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.validate',
    );
  }

  Future<void> _actionWatermark() async {
    final files = _requireFiles(1);
    final source = files.first;
    final text = _wmText.text.trim();
    if (text.isEmpty) throw _ValidationError(context.tr('pdf.stamp.text'));
    final opacity = _readDouble(
      _wmOpacity,
      'pdf.stamp.opacity',
      min: 0.02,
      max: 1,
    );
    final fontSize = _readDouble(
      _wmFontSize,
      'pdf.stamp.fontSize',
      min: 6,
      max: 400,
    );
    final angle = _readDouble(_wmAngle, 'pdf.stamp.angle', min: -180, max: 180);
    final color = _readColor(_wmColor);
    await _submit(
      'pdf.watermark',
      _withOutput(<String, Object?>{
        'source': source.path,
        'text': text,
        'opacity': opacity,
        'fontSize': fontSize,
        'angle': angle,
        'tile': _wmTile,
        'colorArgb': color,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.watermark',
    );
  }

  Future<void> _actionPageNumbers() async {
    final files = _requireFiles(1);
    final source = files.first;
    final template = _pnTemplate.text.trim();
    if (template.isEmpty) {
      throw _ValidationError(context.tr('pdf.stamp.template'));
    }
    final start = _readInt(_pnStart, 'pdf.stamp.startNumber', min: 0);
    final fontSize = _readDouble(
      _pnFontSize,
      'pdf.stamp.fontSize',
      min: 4,
      max: 72,
    );
    final margin = _readDouble(_pnMargin, 'pdf.stamp.margin', min: 0, max: 200);
    final color = _readColor(_pnColor);
    await _submit(
      'pdf.pageNumbers',
      _withOutput(<String, Object?>{
        'source': source.path,
        'template': template,
        'startNumber': start,
        'align': _pnAlign,
        'fontSize': fontSize,
        'margin': margin,
        'colorArgb': color,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.pageNumbers',
    );
  }

  Future<void> _actionBates() async {
    final files = _requireFiles(1);
    final source = files.first;
    final start = _readInt(_batesStart, 'pdf.stamp.startNumber', min: 0);
    final digits = _readInt(_batesDigits, 'pdf.stamp.digits', min: 1, max: 12);
    final fontSize = _readDouble(
      _batesFontSize,
      'pdf.stamp.fontSize',
      min: 4,
      max: 72,
    );
    final margin = _readDouble(
      _batesMargin,
      'pdf.stamp.margin',
      min: 0,
      max: 200,
    );
    final color = _readColor(_batesColor);
    await _submit(
      'pdf.bates',
      _withOutput(<String, Object?>{
        'source': source.path,
        'prefix': _batesPrefix.text,
        'suffix': _batesSuffix.text,
        'startNumber': start,
        'digits': digits,
        'align': _batesAlign,
        'fontSize': fontSize,
        'margin': margin,
        'colorArgb': color,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.bates',
    );
  }

  Future<void> _actionStamp() async {
    final files = _requireFiles(1);
    final source = files.first;
    final imagePath = _stampImagePath;
    final lines = _stampLines.text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (imagePath == null && lines.isEmpty) {
      throw _ValidationError(context.tr('pdf.stamp.lines'));
    }
    final x = _readDouble(_stampX, 'pdf.stamp.x', min: 0);
    final y = _readDouble(_stampY, 'pdf.stamp.y', min: 0);
    final width = _readDouble(
      _stampWidth,
      'pdf.stamp.width',
      min: 8,
      max: 2000,
    );
    final height = _readDouble(
      _stampHeight,
      'pdf.stamp.height',
      min: 8,
      max: 2000,
    );
    int? page;
    if (_stampPage.text.trim().isNotEmpty) {
      page = _readInt(_stampPage, 'pdf.stamp.page', min: 1);
    }
    await _submit(
      'pdf.signatureStamp',
      _withOutput(<String, Object?>{
        'source': source.path,
        'imagePath': ?imagePath,
        if (imagePath == null) 'lines': lines,
        if (imagePath == null) 'title': _stampTitle.text.trim(),
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'page': ?page,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.stamp',
    );
  }

  Future<void> _actionFillForm() async {
    final files = _requireFiles(1);
    final source = files.first;
    if (!_formLoaded || _formFields.isEmpty) {
      throw _ValidationError(context.tr('pdf.forms.needFields'));
    }
    final values = _collectFormValues();
    if (values.isEmpty) {
      throw _ValidationError(context.tr('pdf.forms.emptyValues'));
    }
    await _submit(
      'pdf.fillForm',
      _withOutput(<String, Object?>{
        'source': source.path,
        'values': values,
        'flatten': _formFlatten,
        if (_selectedCardId != null) 'cardId': _selectedCardId,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.fillForm',
    );
  }

  Future<void> _actionDiff() async {
    final files = _requireExactFiles(2);
    final dpi = _readInt(_diffDpi, 'pdf.diff.dpi', min: 24, max: 300);
    await _submit(
      'pdf.diff',
      _withOutput(<String, Object?>{
        'sources': files.map((file) => file.path).toList(growable: false),
        'mode': _diffMode,
        'textMode': _diffTextMode,
        'dpi': dpi,
        if (_sourcePasswordValue != null) 'passwordA': _sourcePasswordValue,
        if (_sourcePasswordValue != null) 'passwordB': _sourcePasswordValue,
      }),
      'pdf.action.compare',
    );
  }

  Future<void> _actionPrint() async {
    final files = _requireFiles(1);
    final source = files.first;
    final dpi = _readInt(_printDpi, 'pdf.diff.dpi', min: 72, max: 600);
    final layout = _printLayout == 'nUp'
        ? 'nUp'
        : _printLayout == 'booklet'
        ? 'booklet'
        : 'spread';
    await _submit(
      'pdf.print',
      _withOutput(<String, Object?>{
        'source': source.path,
        'layout': layout,
        'dpi': dpi,
        if (layout == 'nUp') 'perSheet': _printPerSheet,
        if (layout == 'nUp') 'landscape': _printLandscape,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.print',
    );
  }

  Future<void> _actionQr() async {
    if (_qrSubmode == 'split') {
      final files = _requireFiles(1);
      final source = files.first;
      final dpi = _readInt(_qrDpi, 'pdf.qr.dpi', min: 72, max: 300);
      await _submit(
        'pdf.qrSplit',
        _withOutput(<String, Object?>{
          'source': source.path,
          'dpi': dpi,
          if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
        }),
        'pdf.action.qrSplit',
      );
    } else {
      final payloads = _qrPayloads.text
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList(growable: false);
      if (payloads.isEmpty) {
        throw _ValidationError(context.tr('pdf.qr.payloadsRequired'));
      }
      final outputDir = _outputDir?.trim();
      if (outputDir == null || outputDir.isEmpty) {
        throw _ValidationError(context.tr('pdf.qr.sheetsHint'));
      }
      await _submit('pdf.qrSheets', <String, Object?>{
        'payloads': payloads,
        'title': _qrTitle.text.trim().isEmpty
            ? 'QR-разделитель'
            : _qrTitle.text.trim(),
        'outputDir': outputDir,
      }, 'pdf.action.qrSheets');
    }
  }

  Future<void> _actionRepair() async {
    final files = _requireFiles(1);
    final source = files.first;
    await _submit(
      'pdf.repair',
      _withOutput(<String, Object?>{'source': source.path}),
      'pdf.action.repair',
    );
  }

  Future<void> _actionLinearize() async {
    final files = _requireFiles(1);
    final source = files.first;
    await _submit(
      'pdf.linearize',
      _withOutput(<String, Object?>{
        'source': source.path,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.linearize',
    );
  }

  /// Каталог результатов pdf.extract на Android: app-specific внешний
  /// каталог `OmniForge` (доступен без разрешений на scoped storage).
  Future<String> _resolveAndroidExtractOutputDir() async {
    Directory root;
    try {
      final external = await getExternalStorageDirectory();
      root = external ?? await getApplicationDocumentsDirectory();
    } on Object {
      root = await getApplicationDocumentsDirectory();
    }
    final dir = Directory(p.join(root.path, 'OmniForge'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<void> _actionExtract() async {
    final files = _requireFiles(1);
    final source = files.first;
    const order = <String>['text', 'tables', 'images', 'attachments'];
    final parts = <String>[
      for (final part in order)
        if (_extractParts.contains(part)) part,
    ];
    if (parts.isEmpty) {
      throw _ValidationError(context.tr('pdf.extract.emptyParts'));
    }
    final input = _withOutput(<String, Object?>{
      'source': source.path,
      'parts': parts,
      if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
    });
    final hasOutput =
        input['outputDir'] is String &&
        (input['outputDir']! as String).trim().isNotEmpty;
    if (!hasOutput && Platform.isAndroid) {
      final String outputDir;
      try {
        outputDir = await _resolveAndroidExtractOutputDir();
      } on Object {
        throw _ValidationError(
          'Не удалось определить каталог результатов на Android.',
        );
      }
      input['outputDir'] = outputDir;
      if (mounted) {
        setState(() => _outputDir = outputDir);
      }
    }
    await _submit('pdf.extract', input, 'pdf.action.extract');
  }

  Future<void> _actionMetadata() async {
    final files = _requireFiles(1);
    final source = files.first;
    final fields = <String, Object?>{};
    for (final field in _pdfMetadataFields) {
      final value = _metadataControllers[field.key]!.text.trim();
      if (value.isNotEmpty) fields[field.key] = value;
    }
    if (fields.isEmpty && !_metadataStripAll && !_metadataRemoveAttachments) {
      throw _ValidationError(context.tr('pdf.metadata.needChanges'));
    }
    await _submit(
      'pdf.metadata',
      _withOutput(<String, Object?>{
        'source': source.path,
        if (fields.isNotEmpty) 'fields': fields,
        'stripAll': _metadataStripAll,
        'removeAttachments': _metadataRemoveAttachments,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.metadata',
    );
  }

  Future<void> _actionToImages() async {
    final files = _requireFiles(1);
    final source = files.first;
    final dpi = _readInt(_toImagesDpi, 'pdf.toImages.dpi', min: 72, max: 600);
    final quality = _readInt(
      _toImagesQuality,
      'pdf.toImages.quality',
      min: 1,
      max: 100,
    );
    final pages = _toImagesPages.text.trim();
    await _submit(
      'pdf.toImages',
      _withOutput(<String, Object?>{
        'source': source.path,
        'pages': pages.isEmpty ? 'all' : pages,
        'format': _toImagesFormat,
        'dpi': dpi,
        'quality': quality,
        'grayscale': _toImagesGrayscale,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.toImages',
    );
  }

  Future<void> _actionFlatten() async {
    final files = _requireFiles(1);
    final source = files.first;
    final flattenAnnotations =
        _flattenAnnotations && !_flattenRemoveAnnotations;
    if (!flattenAnnotations && !_flattenForms && !_flattenRemoveAnnotations) {
      throw _ValidationError(context.tr('pdf.flatten.needAction'));
    }
    await _submit(
      'pdf.flatten',
      _withOutput(<String, Object?>{
        'source': source.path,
        'annotations': _flattenAnnotations,
        'forms': _flattenForms,
        'removeAnnotations': _flattenRemoveAnnotations,
        if (_sourcePasswordValue != null) 'password': _sourcePasswordValue,
      }),
      'pdf.action.flatten',
    );
  }

  /* --------------------------------------------------------------- UI */

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('pdf.title')),
        actions: <Widget>[
          IconButton(
            tooltip: l10n.tr('pdf.forms.cards'),
            onPressed: _openCards,
            icon: const Icon(Icons.credit_card_outlined),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 960;
          final content = _buildContent();
          if (!wide) {
            return Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: DropdownButtonFormField<PdfToolMode>(
                    key: const ValueKey<String>('pdf-mode-dropdown'),
                    initialValue: _mode,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: l10n.tr('pdf.title'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: <DropdownMenuItem<PdfToolMode>>[
                      for (final mode in PdfToolMode.values)
                        DropdownMenuItem<PdfToolMode>(
                          value: mode,
                          child: Row(
                            children: <Widget>[
                              Icon(mode.icon, size: 18),
                              const SizedBox(width: 8),
                              Flexible(child: Text(l10n.tr(mode.titleKey))),
                            ],
                          ),
                        ),
                    ],
                    onChanged: (mode) {
                      if (mode != null) _selectMode(mode);
                    },
                  ),
                ),
                Expanded(child: content),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(
                width: 300,
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                      child: Text(
                        l10n.tr('pdf.subtitle'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    for (final mode in PdfToolMode.values)
                      ListTile(
                        key: ValueKey<String>('pdf-tool-${mode.name}'),
                        dense: true,
                        selected: mode == _mode,
                        leading: Icon(mode.icon),
                        title: Text(l10n.tr(mode.titleKey)),
                        subtitle: Text(
                          l10n.tr(mode.descKey),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _selectMode(mode),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }

  Widget _buildContent() {
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _mode.icon,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      context.tr(_mode.titleKey),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.tr(_mode.descKey),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildSourceCard(),
          const SizedBox(height: 12),
          _buildModeBody(),
        ],
      ),
    );
  }

  Widget _buildSourceCard() {
    final l10n = context;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.picture_as_pdf_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('pdf.files'),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(
                  '${_files.length}',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_files.isEmpty)
              Text(
                l10n.tr('pdf.noFiles'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (var i = 0; i < _files.length; i++)
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            p.basename(_files[i]),
                            style: theme.textTheme.bodyMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            _files[i],
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.tr('common.delete'),
                      onPressed: () {
                        setState(() {
                          final removed = _files.removeAt(i);
                          _fileKeys.remove(_keyFor(removed));
                        });
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('pdf-add-files'),
                  onPressed: _pickFiles,
                  icon: const Icon(Icons.add),
                  label: Text(
                    l10n.tr(
                      _mode == PdfToolMode.signature
                          ? 'pdf.addOtherFiles'
                          : 'pdf.addFiles',
                    ),
                  ),
                ),
                if (_files.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() {
                        _files.clear();
                        _fileKeys.clear();
                      });
                    },
                    icon: const Icon(Icons.clear_all),
                    label: Text(l10n.tr('pdf.clearFiles')),
                  ),
              ],
            ),
            const Divider(height: 22),
            Text(
              l10n.tr('pdf.outputDir'),
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _outputDir ?? l10n.tr('pdf.outputDirHint'),
                    style: theme.textTheme.bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  onPressed: _pickOutputDir,
                  icon: const Icon(Icons.folder_open),
                  label: Text(l10n.tr('pdf.chooseFolder')),
                ),
              ],
            ),
            const SizedBox(height: 4),
            TextField(
              key: const ValueKey<String>('pdf-source-password'),
              controller: _sourcePassword,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l10n.tr('pdf.sourcePassword'),
                border: const OutlineInputBorder(),
                isDense: true,
                prefixIcon: const Icon(Icons.key_outlined, size: 18),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    TextEditingController controller,
    String labelKey, {
    String? hint,
    bool obscure = false,
    int maxLines = 1,
    TextInputType? keyboardType,
    Key? key,
  }) {
    return TextField(
      key: key,
      controller: controller,
      obscureText: obscure,
      maxLines: maxLines,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: context.tr(labelKey),
        hintText: hint,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }

  Widget _actionButton({
    required String key,
    required String labelKey,
    required Future<void> Function() action,
  }) {
    return FilledButton.icon(
      key: ValueKey<String>(key),
      onPressed: _processing ? null : () => _perform(action),
      icon: _processing
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.play_arrow),
      label: Text(context.tr(labelKey)),
    );
  }

  Widget _note(String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _dropdown({
    required String key,
    required String labelKey,
    required String value,
    required List<({String value, String labelKey})> options,
    required ValueChanged<String> onChanged,
  }) {
    return DropdownButtonFormField<String>(
      key: ValueKey<String>(key),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: context.tr(labelKey),
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: <DropdownMenuItem<String>>[
        for (final option in options)
          DropdownMenuItem<String>(
            value: option.value,
            child: Text(context.tr(option.labelKey)),
          ),
      ],
      onChanged: (selected) {
        if (selected != null) onChanged(selected);
      },
    );
  }

  Widget _wrapFields(List<Widget> children, {double width = 220}) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: <Widget>[
        for (final child in children) SizedBox(width: width, child: child),
      ],
    );
  }

  Widget _buildModeBody() {
    switch (_mode) {
      case PdfToolMode.merge:
        return _buildMerge();
      case PdfToolMode.split:
        return _buildSplit();
      case PdfToolMode.compress:
        return _buildCompress();
      case PdfToolMode.encrypt:
        return _buildEncrypt();
      case PdfToolMode.decrypt:
        return _buildDecrypt();
      case PdfToolMode.editor:
        return _buildEditor();
      case PdfToolMode.redact:
        return _buildRedact();
      case PdfToolMode.clean:
        return _buildClean();
      case PdfToolMode.stamp:
        return _buildStamp();
      case PdfToolMode.forms:
        return _buildForms();
      case PdfToolMode.signature:
        return _buildSignature();
      case PdfToolMode.compare:
        return _buildCompare();
      case PdfToolMode.print:
        return _buildPrint();
      case PdfToolMode.qr:
        return _buildQr();
      case PdfToolMode.repair:
        return _buildRepair();
      case PdfToolMode.extract:
        return _buildExtract();
      case PdfToolMode.metadata:
        return _buildMetadata();
      case PdfToolMode.toImages:
        return _buildToImages();
      case PdfToolMode.flatten:
        return _buildFlatten();
    }
  }

  Widget _buildMetadata() {
    final l10n = context;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          l10n.tr('pdf.metadata.section'),
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        for (final field in _pdfMetadataFields)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _field(
              _metadataControllers[field.key]!,
              field.labelKey,
              key: ValueKey<String>('pdf-metadata-${field.key}'),
            ),
          ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.metadata.stripAll')),
          value: _metadataStripAll,
          onChanged: (value) =>
              setState(() => _metadataStripAll = value ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.metadata.removeAttachments')),
          value: _metadataRemoveAttachments,
          onChanged: (value) =>
              setState(() => _metadataRemoveAttachments = value ?? false),
        ),
        const SizedBox(height: 4),
        _note(l10n.tr('pdf.metadata.hint')),
        _actionButton(
          key: 'pdf-action-metadata',
          labelKey: 'pdf.action.metadata',
          action: _actionMetadata,
        ),
      ],
    );
  }

  Widget _buildToImages() {
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _wrapFields(<Widget>[
          _field(
            _toImagesPages,
            'pdf.toImages.pages',
            hint: l10n.tr('pdf.toImages.pagesHint'),
            key: const ValueKey<String>('pdf-to-images-pages'),
          ),
          _dropdown(
            key: 'pdf-to-images-format',
            labelKey: 'pdf.toImages.format',
            value: _toImagesFormat,
            options: const <({String value, String labelKey})>[
              (value: 'png', labelKey: 'pdf.toImages.format.png'),
              (value: 'jpg', labelKey: 'pdf.toImages.format.jpg'),
            ],
            onChanged: (value) => setState(() => _toImagesFormat = value),
          ),
          _field(
            _toImagesDpi,
            'pdf.toImages.dpi',
            keyboardType: TextInputType.number,
            key: const ValueKey<String>('pdf-to-images-dpi'),
          ),
          _field(
            _toImagesQuality,
            'pdf.toImages.quality',
            keyboardType: TextInputType.number,
            key: const ValueKey<String>('pdf-to-images-quality'),
          ),
        ]),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.toImages.grayscale')),
          value: _toImagesGrayscale,
          onChanged: (value) =>
              setState(() => _toImagesGrayscale = value ?? false),
        ),
        const SizedBox(height: 4),
        _note(l10n.tr('pdf.toImages.hint')),
        _actionButton(
          key: 'pdf-action-to-images',
          labelKey: 'pdf.action.toImages',
          action: _actionToImages,
        ),
      ],
    );
  }

  Widget _buildFlatten() {
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.flatten.annotations')),
          value: _flattenAnnotations,
          onChanged: (value) =>
              setState(() => _flattenAnnotations = value ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.flatten.forms')),
          value: _flattenForms,
          onChanged: (value) => setState(() => _flattenForms = value ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.flatten.removeAnnotations')),
          value: _flattenRemoveAnnotations,
          onChanged: (value) =>
              setState(() => _flattenRemoveAnnotations = value ?? false),
        ),
        const SizedBox(height: 4),
        _note(l10n.tr('pdf.flatten.hint')),
        _actionButton(
          key: 'pdf-action-flatten',
          labelKey: 'pdf.action.flatten',
          action: _actionFlatten,
        ),
      ],
    );
  }

  Widget _buildExtract() {
    final l10n = context;
    const parts = <({String value, String labelKey})>[
      (value: 'text', labelKey: 'pdf.extract.part.text'),
      (value: 'tables', labelKey: 'pdf.extract.part.tables'),
      (value: 'images', labelKey: 'pdf.extract.part.images'),
      (value: 'attachments', labelKey: 'pdf.extract.part.attachments'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _note(l10n.tr('pdf.tool.extract.desc')),
        Text(
          l10n.tr('pdf.extract.parts'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final part in parts)
              FilterChip(
                key: ValueKey<String>('pdf-extract-part-${part.value}'),
                label: Text(l10n.tr(part.labelKey)),
                selected: _extractParts.contains(part.value),
                onSelected: (selected) {
                  setState(() {
                    if (selected) {
                      _extractParts.add(part.value);
                    } else {
                      _extractParts.remove(part.value);
                    }
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        _note(l10n.tr('pdf.extract.hint')),
        _actionButton(
          key: 'pdf-action-extract',
          labelKey: 'pdf.action.extract',
          action: _actionExtract,
        ),
      ],
    );
  }

  Widget _buildMerge() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _note(context.tr('pdf.tool.merge.desc')),
        _actionButton(
          key: 'pdf-action-merge',
          labelKey: 'pdf.action.merge',
          action: _actionMerge,
        ),
      ],
    );
  }

  Widget _buildSplit() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _dropdown(
          key: 'pdf-split-mode',
          labelKey: 'pdf.split.mode',
          value: _splitMode,
          options: const <({String value, String labelKey})>[
            (value: 'ranges', labelKey: 'pdf.split.ranges'),
            (value: 'steps', labelKey: 'pdf.split.steps'),
            (value: 'bookmarks', labelKey: 'pdf.split.bookmarks'),
            (value: 'blank', labelKey: 'pdf.split.blank'),
            (value: 'maxsize', labelKey: 'pdf.split.maxsize'),
          ],
          onChanged: (value) => setState(() => _splitMode = value),
        ),
        const SizedBox(height: 10),
        if (_splitMode == 'ranges') ...<Widget>[
          _field(
            _splitRanges,
            'pdf.split.rangesLabel',
            hint: context.tr('pdf.split.rangesHint'),
          ),
        ] else if (_splitMode == 'steps') ...<Widget>[
          _wrapFields(<Widget>[
            _field(
              _splitStep,
              'pdf.split.stepLabel',
              keyboardType: TextInputType.number,
            ),
          ]),
        ] else if (_splitMode == 'maxsize') ...<Widget>[
          _wrapFields(<Widget>[
            _field(
              _splitMaxKb,
              'pdf.split.maxSizeLabel',
              keyboardType: TextInputType.number,
            ),
          ]),
          const SizedBox(height: 6),
          _note(context.tr('pdf.split.maxsizeHint')),
        ] else if (_splitMode == 'bookmarks') ...<Widget>[
          _dropdown(
            key: 'pdf-split-bookmark-depth',
            labelKey: 'pdf.split.bookmarkDepth',
            value: '$_splitBookmarkDepth',
            options: <({String value, String labelKey})>[
              (value: '0', labelKey: 'pdf.split.depth.all'),
              for (var depth = 1; depth <= 6; depth++)
                (value: '$depth', labelKey: 'pdf.split.depth.$depth'),
            ],
            onChanged: (value) =>
                setState(() => _splitBookmarkDepth = int.tryParse(value) ?? 0),
          ),
          const SizedBox(height: 6),
          _note(context.tr('pdf.split.bookmarksHint')),
        ] else ...<Widget>[_note(context.tr('pdf.split.blankHint'))],
        const SizedBox(height: 10),
        _actionButton(
          key: 'pdf-action-split',
          labelKey: 'pdf.action.split',
          action: _actionSplit,
        ),
      ],
    );
  }

  Widget _buildCompress() {
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _dropdown(
          key: 'pdf-compress-preset',
          labelKey: 'pdf.compress.preset',
          value: _compressPreset.name,
          options: const <({String value, String labelKey})>[
            (value: 'screen', labelKey: 'pdf.compress.screen'),
            (value: 'office', labelKey: 'pdf.compress.office'),
            (value: 'print', labelKey: 'pdf.compress.print'),
          ],
          onChanged: (value) => setState(() {
            _compressPreset = PdfCompressionPreset.values.firstWhere(
              (preset) => preset.name == value,
            );
          }),
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.compress.target')),
          value: _compressTargetEnabled,
          onChanged: (value) => setState(() => _compressTargetEnabled = value),
        ),
        if (_compressTargetEnabled)
          _wrapFields(<Widget>[
            _field(
              _compressTarget,
              'pdf.compress.targetSize',
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
            ),
            DropdownButtonFormField<String>(
              initialValue: _compressUnit,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: <DropdownMenuItem<String>>[
                DropdownMenuItem<String>(
                  value: 'kb',
                  child: Text(l10n.tr('pdf.compress.unitKb')),
                ),
                DropdownMenuItem<String>(
                  value: 'mb',
                  child: Text(l10n.tr('pdf.compress.unitMb')),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _compressUnit = value);
              },
            ),
          ], width: 150),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.compress.bitonal')),
          value: _compressBitonal,
          onChanged: (value) =>
              setState(() => _compressBitonal = value ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.compress.linearize')),
          value: _compressLinearize,
          onChanged: (value) =>
              setState(() => _compressLinearize = value ?? true),
        ),
        const SizedBox(height: 8),
        _actionButton(
          key: 'pdf-action-compress',
          labelKey: 'pdf.action.compress',
          action: _actionCompress,
        ),
      ],
    );
  }

  Widget _buildEncrypt() {
    const permissionKeys = <String, String>{
      'print': 'pdf.encrypt.perm.print',
      'printHighQuality': 'pdf.encrypt.perm.printHigh',
      'copy': 'pdf.encrypt.perm.copy',
      'modify': 'pdf.encrypt.perm.modify',
      'annotate': 'pdf.encrypt.perm.annotate',
      'forms': 'pdf.encrypt.perm.forms',
      'assemble': 'pdf.encrypt.perm.assemble',
      'accessibility': 'pdf.encrypt.perm.accessibility',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _field(
          _userPassword,
          'pdf.encrypt.userPassword',
          obscure: true,
          key: const ValueKey<String>('pdf-user-password'),
        ),
        const SizedBox(height: 10),
        _field(
          _ownerPassword,
          'pdf.encrypt.ownerPassword',
          obscure: true,
          key: const ValueKey<String>('pdf-owner-password'),
        ),
        const SizedBox(height: 6),
        _note(context.tr('pdf.encrypt.passwordsHint')),
        Row(
          children: <Widget>[
            Text(
              context.tr('pdf.encrypt.permissions'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() {
                for (final key in permissionKeys.keys) {
                  _permissions[key] = key == 'accessibility';
                }
              }),
              child: Text(context.tr('pdf.encrypt.viewOnly')),
            ),
          ],
        ),
        for (final entry in permissionKeys.entries)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr(entry.value)),
            value: _permissions[entry.key] ?? true,
            onChanged: (value) =>
                setState(() => _permissions[entry.key] = value),
          ),
        const SizedBox(height: 6),
        _actionButton(
          key: 'pdf-action-encrypt',
          labelKey: 'pdf.action.encrypt',
          action: _actionEncrypt,
        ),
      ],
    );
  }

  Widget _buildDecrypt() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _field(
          _decryptPassword,
          'pdf.decrypt.password',
          obscure: true,
          key: const ValueKey<String>('pdf-decrypt-password'),
        ),
        const SizedBox(height: 6),
        _note(context.tr('pdf.decrypt.hint')),
        const SizedBox(height: 6),
        _actionButton(
          key: 'pdf-action-decrypt',
          labelKey: 'pdf.action.decrypt',
          action: _actionDecrypt,
        ),
      ],
    );
  }

  Widget _buildEditor() {
    final l10n = context;
    final theme = Theme.of(context);
    final selectedIndex = _editorSelected;
    final selected =
        selectedIndex != null &&
            selectedIndex >= 0 &&
            selectedIndex < _editorPages.length
        ? _editorPages[selectedIndex]
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FilledButton.tonalIcon(
              key: const ValueKey<String>('editor-load'),
              onPressed: _editorLoading
                  ? null
                  : () => _perform(_loadEditorPages),
              icon: _editorLoading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(l10n.tr('pdf.editor.load')),
            ),
            Text(
              _editorLoaded
                  ? l10n.tr('pdf.editor.pages')
                  : l10n.tr('pdf.editor.sourceNeeded'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_editorPages.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border.all(color: theme.colorScheme.outlineVariant),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: <Widget>[
                Icon(
                  Icons.dashboard_customize_outlined,
                  size: 32,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.tr('pdf.editor.noPages'),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          )
        else ...<Widget>[
          SizedBox(
            height: 210,
            child: ReorderableListView.builder(
              key: const ValueKey<String>('editor-pages-list'),
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              padding: EdgeInsets.zero,
              itemCount: _editorPages.length,
              onReorderItem: _reorderEditorPage,
              proxyDecorator: (child, index, animation) => Material(
                elevation: 6,
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(10),
                child: child,
              ),
              itemBuilder: (context, index) {
                final page = _editorPages[index];
                final isSelected = index == selectedIndex;
                final sourceLabel = page.isBlank
                    ? l10n.tr('pdf.editor.blankLabel')
                    : l10n.tr(
                        'pdf.editor.sourceLabel',
                        params: <String, String>{
                          'source': '${(page.sourcePage ?? 0) + 1}',
                        },
                      );
                return Padding(
                  key: ValueKey<String>('editor-page-item-${page.id}'),
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: SizedBox(
                    width: 104,
                    child: Column(
                      children: <Widget>[
                        Expanded(
                          child: InkWell(
                            key: ValueKey<String>('editor-page-$index'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => _selectEditorPage(index),
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? theme.colorScheme.primaryContainer
                                    : theme.colorScheme.surfaceContainerHighest
                                          .withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSelected
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.outlineVariant,
                                  width: isSelected ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                children: <Widget>[
                                  Expanded(
                                    child: Center(
                                      child: _EditorThumb(
                                        key: ValueKey<String>(
                                          'thumb-$_thumbRevision-${page.id}-${page.sourcePage}-${page.rotation}-${page.blankSize.width}',
                                        ),
                                        engine: ref.read(pdfEngineProvider),
                                        sourcePath:
                                            _editorSourcePath ??
                                            _files.firstOrNull ??
                                            '',
                                        password: _editorPassword.isEmpty
                                            ? null
                                            : _editorPassword,
                                        page: page,
                                        thumbDir: _thumbDir,
                                        counter: () => ++_thumbCounter,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    l10n.tr(
                                      'pdf.editor.pageLabel',
                                      params: <String, String>{
                                        'index': '${index + 1}',
                                      },
                                    ),
                                    style: theme.textTheme.labelSmall,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    sourceLabel,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontSize: 10,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Tooltip(
                          message: l10n.tr('pdf.editor.dragHandle'),
                          child: Semantics(
                            button: true,
                            label: l10n.tr('pdf.editor.dragHandle'),
                            child: ReorderableDragStartListener(
                              key: ValueKey<String>(
                                'editor-page-handle-$index',
                              ),
                              index: index,
                              child: Container(
                                height: 48,
                                width: double.infinity,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: theme
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.6),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  Icons.drag_indicator,
                                  size: 20,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          if (selected != null) ...<Widget>[
            Text(
              '${l10n.tr('pdf.editor.selected')} · '
              '${l10n.tr('pdf.editor.pageLabel', params: <String, String>{'index': '${(selectedIndex ?? 0) + 1}'})}'
              '${selected.isBlank ? ' · ${l10n.tr('pdf.editor.blankLabel')}' : ''}'
              '${selected.rotation != 0 ? ' · ${selected.rotation}°' : ''}',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: (selectedIndex ?? 0) > 0
                      ? () => _moveEditorPage(-1)
                      : null,
                  icon: const Icon(Icons.arrow_back),
                  label: Text(l10n.tr('pdf.editor.moveLeft')),
                ),
                OutlinedButton.icon(
                  onPressed: (selectedIndex ?? 0) < _editorPages.length - 1
                      ? () => _moveEditorPage(1)
                      : null,
                  icon: const Icon(Icons.arrow_forward),
                  label: Text(l10n.tr('pdf.editor.moveRight')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('editor-rotate'),
                  onPressed: _rotateEditorPage,
                  icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
                  label: Text(l10n.tr('pdf.editor.rotate')),
                ),
                OutlinedButton.icon(
                  onPressed: _duplicateEditorPage,
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(l10n.tr('pdf.editor.duplicate')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('editor-delete'),
                  onPressed: _deleteEditorPage,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.tr('pdf.editor.delete')),
                ),
                if (!selected.isBlank) ...<Widget>[
                  OutlinedButton.icon(
                    key: const ValueKey<String>('editor-crop'),
                    onPressed: _openCropDialog,
                    icon: const Icon(Icons.crop),
                    label: Text(l10n.tr('pdf.editor.crop')),
                  ),
                  FilterChip(
                    label: Text(l10n.tr('pdf.editor.autoTrim')),
                    selected: selected.autoTrim,
                    onSelected: (value) => _updateSelectedEditorPage(
                      (page) => page.copyWith(autoTrim: value),
                    ),
                  ),
                  FilterChip(
                    label: Text(l10n.tr('pdf.editor.normalizeA4')),
                    selected: selected.normalize != null,
                    onSelected: (value) => _updateSelectedEditorPage(
                      (page) => value
                          ? page.copyWith(normalize: PdfTargetSize.a4Portrait)
                          : page.copyWith(clearNormalize: true),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
        const Divider(height: 24),
        Text(l10n.tr('pdf.editor.addBlank'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 190,
              child: DropdownButtonFormField<String>(
                initialValue: _blankBackground,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pdf.editor.background'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(
                    value: 'white',
                    child: Text(l10n.tr('pdf.editor.bg.white')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'grid',
                    child: Text(l10n.tr('pdf.editor.bg.grid')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'ruled',
                    child: Text(l10n.tr('pdf.editor.bg.ruled')),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _blankBackground = value);
                },
              ),
            ),
            SizedBox(
              width: 170,
              child: DropdownButtonFormField<String>(
                initialValue: _blankFormat,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('pdf.editor.blankSize'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(
                    value: 'a4p',
                    child: Text(l10n.tr('pdf.editor.a4p')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'a4l',
                    child: Text(l10n.tr('pdf.editor.a4l')),
                  ),
                  DropdownMenuItem<String>(
                    value: 'letter',
                    child: Text(l10n.tr('pdf.editor.letter')),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _blankFormat = value);
                },
              ),
            ),
            OutlinedButton.icon(
              key: const ValueKey<String>('editor-add-blank'),
              onPressed: _addBlankEditorPage,
              icon: const Icon(Icons.note_add_outlined),
              label: Text(l10n.tr('pdf.editor.addBlank')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _actionButton(
          key: 'pdf-action-editor',
          labelKey: 'pdf.action.applyPlan',
          action: _actionApplyEditorPlan,
        ),
      ],
    );
  }

  Widget _buildRedact() {
    final l10n = context;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('pdf.redact.autoPii')),
          value: _redactAutoPii,
          onChanged: (value) => setState(() => _redactAutoPii = value),
        ),
        if (_redactAutoPii) ...<Widget>[
          Text(l10n.tr('pdf.redact.types'), style: theme.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final type in PiiType.values)
                FilterChip(
                  label: Text(l10n.tr(type.labelKey)),
                  selected: _selectedPiiTypes.contains(type),
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        _selectedPiiTypes.add(type);
                      } else {
                        _selectedPiiTypes.remove(type);
                      }
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _processing ? null : _checkPii,
            icon: const Icon(Icons.search),
            label: Text(l10n.tr('pdf.redact.checkPii')),
          ),
          if (_piiCheckMessage != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(_piiCheckMessage!, style: theme.textTheme.bodySmall),
          ],
        ],
        const Divider(height: 22),
        Text(l10n.tr('pdf.redact.manual'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        _wrapFields(<Widget>[
          _field(
            _redactPage,
            'pdf.redact.page',
            keyboardType: TextInputType.number,
          ),
          _field(
            _redactLeft,
            'pdf.redact.left',
            keyboardType: TextInputType.number,
          ),
          _field(
            _redactTop,
            'pdf.redact.top',
            keyboardType: TextInputType.number,
          ),
          _field(
            _redactRight,
            'pdf.redact.right',
            keyboardType: TextInputType.number,
          ),
          _field(
            _redactBottom,
            'pdf.redact.bottom',
            keyboardType: TextInputType.number,
          ),
        ], width: 150),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _addManualRegion,
          icon: const Icon(Icons.add_box_outlined),
          label: Text(l10n.tr('pdf.redact.addRegion')),
        ),
        if (_manualRegions.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            l10n.tr(
              'pdf.redact.regions',
              params: <String, String>{'count': '${_manualRegions.length}'},
            ),
            style: theme.textTheme.bodySmall,
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (var i = 0; i < _manualRegions.length; i++)
                InputChip(
                  label: Text(
                    'Стр. ${(_manualRegions[i]['pageIndex'] as int) + 1}: '
                    '${((_manualRegions[i]['left'] as double) * 100).round()}–'
                    '${((_manualRegions[i]['right'] as double) * 100).round()}%, '
                    '${((_manualRegions[i]['top'] as double) * 100).round()}–'
                    '${((_manualRegions[i]['bottom'] as double) * 100).round()}%',
                  ),
                  onDeleted: () => setState(() => _manualRegions.removeAt(i)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        _note(l10n.tr('pdf.redact.note')),
        const SizedBox(height: 4),
        _actionButton(
          key: 'pdf-action-redact',
          labelKey: 'pdf.action.redact',
          action: _actionRedact,
        ),
      ],
    );
  }

  Widget _buildClean() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          context.tr('pdf.clean.metadataTitle'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        _note(context.tr('pdf.clean.metadataHint')),
        const SizedBox(height: 8),
        _actionButton(
          key: 'pdf-action-sanitize',
          labelKey: 'pdf.action.sanitize',
          action: _actionSanitize,
        ),
        const Divider(height: 24),
        Text(
          context.tr('pdf.clean.pdfaTitle'),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        _dropdown(
          key: 'pdf-pdfa-conformance',
          labelKey: 'pdf.clean.conformance',
          value: _pdfaConformance,
          options: const <({String value, String labelKey})>[
            (value: '2b', labelKey: 'PDF/A-2b'),
            (value: '2u', labelKey: 'PDF/A-2u'),
            (value: '3b', labelKey: 'PDF/A-3b'),
            (value: '1b', labelKey: 'PDF/A-1b'),
          ],
          onChanged: (value) => setState(() => _pdfaConformance = value),
        ),
        const SizedBox(height: 6),
        _note(context.tr('pdf.clean.pdfaHint')),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _actionButton(
              key: 'pdf-action-topdfa',
              labelKey: 'pdf.action.toPdfa',
              action: _actionToPdfA,
            ),
            OutlinedButton.icon(
              key: const ValueKey<String>('pdf-action-validate'),
              onPressed: _processing
                  ? null
                  : () => _perform(_actionValidatePdfA),
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(context.tr('pdf.action.validate')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _note(context.tr('pdf.clean.validateHint')),
      ],
    );
  }

  Widget _buildStamp() {
    final l10n = context;
    final alignOptions = const <({String value, String labelKey})>[
      (value: 'left', labelKey: 'pdf.stamp.align.left'),
      (value: 'center', labelKey: 'pdf.stamp.align.center'),
      (value: 'right', labelKey: 'pdf.stamp.align.right'),
    ];
    Widget body;
    switch (_stampKind) {
      case 'pageNumbers':
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _field(
              _pnTemplate,
              'pdf.stamp.template',
              hint: l10n.tr('pdf.stamp.template'),
            ),
            const SizedBox(height: 10),
            _wrapFields(<Widget>[
              _field(
                _pnStart,
                'pdf.stamp.startNumber',
                keyboardType: TextInputType.number,
              ),
              _dropdown(
                key: 'pdf-pn-align',
                labelKey: 'pdf.stamp.align',
                value: _pnAlign,
                options: alignOptions,
                onChanged: (value) => setState(() => _pnAlign = value),
              ),
              _field(
                _pnFontSize,
                'pdf.stamp.fontSize',
                keyboardType: TextInputType.number,
              ),
              _field(
                _pnMargin,
                'pdf.stamp.margin',
                keyboardType: TextInputType.number,
              ),
              _field(_pnColor, 'pdf.stamp.color'),
            ], width: 160),
            const SizedBox(height: 10),
            _actionButton(
              key: 'pdf-action-stamp',
              labelKey: 'pdf.action.pageNumbers',
              action: _actionPageNumbers,
            ),
          ],
        );
      case 'bates':
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _wrapFields(<Widget>[
              _field(_batesPrefix, 'pdf.stamp.prefix'),
              _field(_batesSuffix, 'pdf.stamp.suffix'),
              _field(
                _batesStart,
                'pdf.stamp.startNumber',
                keyboardType: TextInputType.number,
              ),
              _field(
                _batesDigits,
                'pdf.stamp.digits',
                keyboardType: TextInputType.number,
              ),
              _dropdown(
                key: 'pdf-bates-align',
                labelKey: 'pdf.stamp.align',
                value: _batesAlign,
                options: alignOptions,
                onChanged: (value) => setState(() => _batesAlign = value),
              ),
              _field(
                _batesFontSize,
                'pdf.stamp.fontSize',
                keyboardType: TextInputType.number,
              ),
              _field(
                _batesMargin,
                'pdf.stamp.margin',
                keyboardType: TextInputType.number,
              ),
              _field(_batesColor, 'pdf.stamp.color'),
            ], width: 160),
            const SizedBox(height: 10),
            _actionButton(
              key: 'pdf-action-stamp',
              labelKey: 'pdf.action.bates',
              action: _actionBates,
            ),
          ],
        );
      case 'signature':
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _field(_stampTitle, 'pdf.stamp.title'),
            const SizedBox(height: 10),
            _field(
              _stampLines,
              'pdf.stamp.lines',
              maxLines: 4,
              key: const ValueKey<String>('pdf-stamp-lines'),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.tr('pdf.stamp.image'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (_stampImagePath != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: Text(
                      p.basename(_stampImagePath!),
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                else
                  Text(
                    l10n.tr('pdf.stamp.whiteRemoved'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('pdf-stamp-image'),
                  onPressed: _pickStampImage,
                  icon: const Icon(Icons.image_outlined),
                  label: Text(l10n.tr('pdf.stamp.chooseImage')),
                ),
                if (_stampImagePath != null)
                  TextButton(
                    onPressed: () => setState(() => _stampImagePath = null),
                    child: Text(l10n.tr('pdf.stamp.clearImage')),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _wrapFields(<Widget>[
              _field(
                _stampX,
                'pdf.stamp.x',
                keyboardType: TextInputType.number,
              ),
              _field(
                _stampY,
                'pdf.stamp.y',
                keyboardType: TextInputType.number,
              ),
              _field(
                _stampWidth,
                'pdf.stamp.width',
                keyboardType: TextInputType.number,
              ),
              _field(
                _stampHeight,
                'pdf.stamp.height',
                keyboardType: TextInputType.number,
              ),
              _field(
                _stampPage,
                'pdf.stamp.page',
                keyboardType: TextInputType.number,
              ),
            ], width: 160),
            const SizedBox(height: 10),
            _actionButton(
              key: 'pdf-action-stamp',
              labelKey: 'pdf.action.stamp',
              action: _actionStamp,
            ),
          ],
        );
      case 'watermark':
      default:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _field(_wmText, 'pdf.stamp.text'),
            const SizedBox(height: 10),
            _wrapFields(<Widget>[
              _field(
                _wmOpacity,
                'pdf.stamp.opacity',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
              _field(
                _wmFontSize,
                'pdf.stamp.fontSize',
                keyboardType: TextInputType.number,
              ),
              _field(
                _wmAngle,
                'pdf.stamp.angle',
                keyboardType: TextInputType.number,
              ),
              _field(_wmColor, 'pdf.stamp.color'),
            ], width: 160),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('pdf.stamp.tile')),
              value: _wmTile,
              onChanged: (value) => setState(() => _wmTile = value),
            ),
            const SizedBox(height: 6),
            _actionButton(
              key: 'pdf-action-stamp',
              labelKey: 'pdf.action.watermark',
              action: _actionWatermark,
            ),
          ],
        );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _dropdown(
          key: 'pdf-stamp-kind',
          labelKey: 'pdf.stamp.kind',
          value: _stampKind,
          options: const <({String value, String labelKey})>[
            (value: 'watermark', labelKey: 'pdf.stamp.watermark'),
            (value: 'pageNumbers', labelKey: 'pdf.stamp.pageNumbers'),
            (value: 'bates', labelKey: 'pdf.stamp.bates'),
            (value: 'signature', labelKey: 'pdf.stamp.signature'),
          ],
          onChanged: (value) => setState(() => _stampKind = value),
        ),
        const SizedBox(height: 12),
        body,
      ],
    );
  }

  Widget _buildForms() {
    final l10n = context;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.tonalIcon(
              key: const ValueKey<String>('pdf-load-fields'),
              onPressed: _formLoading ? null : () => _perform(_loadFormFields),
              icon: _formLoading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_outlined),
              label: Text(l10n.tr('pdf.forms.loadFields')),
            ),
            OutlinedButton.icon(
              onPressed: _openCards,
              icon: const Icon(Icons.credit_card_outlined),
              label: Text(l10n.tr('pdf.forms.cards')),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_formLoaded && _formFields.isEmpty)
          _note(l10n.tr('pdf.forms.noFields')),
        if (_formLoaded && _formFields.isNotEmpty) ...<Widget>[
          Text(
            l10n.tr('pdf.forms.fieldsTitle'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          for (final field in _formFields) _buildFormField(field),
          const Divider(height: 22),
          if (_cards.isNotEmpty) ...<Widget>[
            DropdownButtonFormField<String?>(
              key: const ValueKey<String>('pdf-form-card'),
              initialValue: _selectedCardId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: l10n.tr('pdf.forms.card'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: <DropdownMenuItem<String?>>[
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(l10n.tr('pdf.forms.cardNone')),
                ),
                for (final card in _cards)
                  DropdownMenuItem<String?>(
                    value: card.id,
                    child: Text(card.title),
                  ),
              ],
              onChanged: (value) => setState(() => _selectedCardId = value),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _selectedCardId == null
                  ? null
                  : _applySelectedCardToForm,
              icon: const Icon(Icons.auto_fix_high_outlined),
              label: Text(l10n.tr('pdf.forms.applyCard')),
            ),
          ],
          SwitchListTile(
            key: const ValueKey<String>('pdf-form-flatten'),
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.tr('pdf.forms.flatten')),
            value: _formFlatten,
            onChanged: (value) => setState(() => _formFlatten = value),
          ),
          const SizedBox(height: 6),
          _actionButton(
            key: 'pdf-action-fill-form',
            labelKey: 'pdf.action.fillForm',
            action: _actionFillForm,
          ),
        ] else ...<Widget>[_note(l10n.tr('pdf.forms.needFields'))],
      ],
    );
  }

  Widget _buildFormField(PdfFormField field) {
    final l10n = context;
    final label = field.readOnly
        ? '${field.name} (${l10n.tr('pdf.forms.readOnly')})'
        : field.name;
    if (field.type == 'button' || field.type == 'signature') {
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          field.type == 'signature' ? Icons.draw_outlined : Icons.smart_button,
          size: 20,
        ),
        title: Text(label),
        subtitle: field.value == null ? null : Text(field.value!),
      );
    }
    if (field.type == 'checkbox') {
      return SwitchListTile(
        key: ValueKey<String>('form-field-${field.name}'),
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(label),
        value: _formChecks[field.name] ?? false,
        onChanged: field.readOnly
            ? null
            : (value) => setState(() => _formChecks[field.name] = value),
      );
    }
    if ((field.type == 'choice' || field.type == 'radio') &&
        field.options.isNotEmpty) {
      final value = _formChoices[field.name];
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: DropdownButtonFormField<String>(
          key: ValueKey<String>('form-field-${field.name}'),
          initialValue: field.options.contains(value) ? value : null,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          items: <DropdownMenuItem<String>>[
            for (final option in field.options)
              DropdownMenuItem<String>(value: option, child: Text(option)),
          ],
          onChanged: field.readOnly
              ? null
              : (selected) =>
                    setState(() => _formChoices[field.name] = selected),
        ),
      );
    }
    final controller = _formValues.putIfAbsent(
      field.name,
      () => TextEditingController(text: field.value ?? ''),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        key: ValueKey<String>('form-field-${field.name}'),
        controller: controller,
        enabled: !field.readOnly,
        decoration: InputDecoration(
          labelText: label,
          hintText: field.value?.isNotEmpty == true && field.readOnly
              ? field.value
              : l10n.tr('pdf.forms.valueHint'),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _buildSignature() {
    final l10n = context;
    final theme = Theme.of(context);
    final widgets = <Widget>[
      _note(l10n.tr('pdf.signature.hint')),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          FilledButton.icon(
            key: const ValueKey<String>('pdf-inspect-signature'),
            onPressed: _sigBusy ? null : () => _perform(_inspectSignature),
            icon: _sigBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.verified_user_outlined),
            label: Text(l10n.tr('pdf.signature.inspect')),
          ),
        ],
      ),
      const SizedBox(height: 4),
      _wrapFields(<Widget>[
        // Поле пароля исходного PDF не требуется для проверки подписи.
      ]),
    ];
    if (_sigFileName != null) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 6),
          child: Text(
            '${l10n.tr('pdf.signature.selected')}: $_sigFileName',
            style: theme.textTheme.labelLarge,
          ),
        ),
      );
    }
    if (_sigError != null) {
      widgets.add(
        Card(
          color: theme.colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _sigError!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
        ),
      );
    }
    if (_sigInspection != null) {
      widgets.add(
        SignatureInspectionCard(
          inspection: _sigInspection!,
          fileName: _sigFileName,
          onUseCertificate: _useCertificateForStamp,
        ),
      );
    }
    final pdfResults = _sigPdfInspections;
    if (pdfResults != null) {
      if (pdfResults.isEmpty) {
        widgets.add(
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.info_outline),
                  const SizedBox(width: 10),
                  Expanded(child: Text(l10n.tr('pdf.signature.noSignatures'))),
                ],
              ),
            ),
          ),
        );
      } else {
        for (var i = 0; i < pdfResults.length; i++) {
          final item = pdfResults[i];
          final inspection = item.inspection;
          if (inspection != null) {
            widgets.add(
              SignatureInspectionCard(
                inspection: inspection,
                error: item.error,
                index: i,
                fileName: _sigFileName,
                onUseCertificate: _useCertificateForStamp,
              ),
            );
          } else {
            widgets.add(
              Card(
                child: ListTile(
                  leading: Icon(
                    Icons.error_outline,
                    color: theme.colorScheme.error,
                  ),
                  title: Text(
                    l10n.tr(
                      'pdf.signature.index',
                      params: <String, String>{'index': '${i + 1}'},
                    ),
                  ),
                  subtitle: Text(
                    item.error ?? l10n.tr('pdf.signature.invalid'),
                  ),
                ),
              ),
            );
          }
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
  }

  Widget _buildCompare() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _note(context.tr('pdf.diff.hint')),
        _dropdown(
          key: 'pdf-diff-mode',
          labelKey: 'pdf.diff.mode',
          value: _diffMode,
          options: const <({String value, String labelKey})>[
            (value: 'both', labelKey: 'pdf.diff.both'),
            (value: 'text', labelKey: 'pdf.diff.text'),
            (value: 'visual', labelKey: 'pdf.diff.visual'),
          ],
          onChanged: (value) => setState(() => _diffMode = value),
        ),
        const SizedBox(height: 10),
        _wrapFields(<Widget>[
          if (_diffMode != 'visual')
            _dropdown(
              key: 'pdf-diff-text-mode',
              labelKey: 'pdf.diff.textMode',
              value: _diffTextMode,
              options: const <({String value, String labelKey})>[
                (value: 'words', labelKey: 'pdf.diff.words'),
                (value: 'chars', labelKey: 'pdf.diff.chars'),
              ],
              onChanged: (value) => setState(() => _diffTextMode = value),
            ),
          if (_diffMode != 'text')
            _field(
              _diffDpi,
              'pdf.diff.dpi',
              keyboardType: TextInputType.number,
            ),
        ], width: 200),
        const SizedBox(height: 10),
        _actionButton(
          key: 'pdf-action-compare',
          labelKey: 'pdf.action.compare',
          action: _actionDiff,
        ),
      ],
    );
  }

  Widget _buildPrint() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _dropdown(
          key: 'pdf-print-layout',
          labelKey: 'pdf.print.layout',
          value: _printLayout,
          options: const <({String value, String labelKey})>[
            (value: 'nUp', labelKey: 'pdf.print.nup'),
            (value: 'booklet', labelKey: 'pdf.print.booklet'),
            (value: 'spread', labelKey: 'pdf.print.spread'),
          ],
          onChanged: (value) => setState(() => _printLayout = value),
        ),
        const SizedBox(height: 10),
        if (_printLayout == 'nUp') ...<Widget>[
          _wrapFields(<Widget>[
            DropdownButtonFormField<int>(
              key: const ValueKey<String>('pdf-print-per-sheet'),
              initialValue: _printPerSheet,
              decoration: InputDecoration(
                labelText: context.tr('pdf.print.perSheet'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: const <DropdownMenuItem<int>>[
                DropdownMenuItem<int>(value: 2, child: Text('2')),
                DropdownMenuItem<int>(value: 4, child: Text('4')),
                DropdownMenuItem<int>(value: 6, child: Text('6')),
                DropdownMenuItem<int>(value: 9, child: Text('9')),
                DropdownMenuItem<int>(value: 16, child: Text('16')),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _printPerSheet = value);
              },
            ),
            _field(
              _printDpi,
              'pdf.diff.dpi',
              keyboardType: TextInputType.number,
            ),
          ], width: 160),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('pdf.print.landscape')),
            value: _printLandscape,
            onChanged: (value) => setState(() => _printLandscape = value),
          ),
          _note(context.tr('pdf.print.nupHint')),
        ] else if (_printLayout == 'booklet') ...<Widget>[
          _wrapFields(<Widget>[
            _field(
              _printDpi,
              'pdf.diff.dpi',
              keyboardType: TextInputType.number,
            ),
          ], width: 160),
          const SizedBox(height: 6),
          _note(context.tr('pdf.print.bookletHint')),
        ] else ...<Widget>[_note(context.tr('pdf.print.spreadHint'))],
        const SizedBox(height: 10),
        _actionButton(
          key: 'pdf-action-print',
          labelKey: 'pdf.action.print',
          action: _actionPrint,
        ),
      ],
    );
  }

  Widget _buildQr() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _dropdown(
          key: 'pdf-qr-submode',
          labelKey: 'pdf.qr.submode',
          value: _qrSubmode,
          options: const <({String value, String labelKey})>[
            (value: 'split', labelKey: 'pdf.qr.splitMode'),
            (value: 'sheets', labelKey: 'pdf.qr.sheetsMode'),
          ],
          onChanged: (value) => setState(() => _qrSubmode = value),
        ),
        const SizedBox(height: 10),
        if (_qrSubmode == 'split') ...<Widget>[
          _note(context.tr('pdf.qr.splitHint')),
          _wrapFields(<Widget>[
            _field(_qrDpi, 'pdf.qr.dpi', keyboardType: TextInputType.number),
          ], width: 160),
          const SizedBox(height: 10),
          _actionButton(
            key: 'pdf-action-qr',
            labelKey: 'pdf.action.qrSplit',
            action: _actionQr,
          ),
        ] else ...<Widget>[
          _note(context.tr('pdf.qr.sheetsHint')),
          _field(
            _qrPayloads,
            'pdf.qr.payloads',
            maxLines: 4,
            key: const ValueKey<String>('pdf-qr-payloads'),
          ),
          const SizedBox(height: 10),
          _wrapFields(<Widget>[_field(_qrTitle, 'pdf.qr.title')]),
          const SizedBox(height: 10),
          _actionButton(
            key: 'pdf-action-qr',
            labelKey: 'pdf.action.qrSheets',
            action: _actionQr,
          ),
        ],
      ],
    );
  }

  Widget _buildRepair() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _note(context.tr('pdf.repair.hint')),
        _actionButton(
          key: 'pdf-action-repair',
          labelKey: 'pdf.action.repair',
          action: _actionRepair,
        ),
        const Divider(height: 24),
        _note(context.tr('pdf.linearize.hint')),
        OutlinedButton.icon(
          key: const ValueKey<String>('pdf-action-linearize'),
          onPressed: _processing ? null : () => _perform(_actionLinearize),
          icon: const Icon(Icons.bolt),
          label: Text(context.tr('pdf.action.linearize')),
        ),
      ],
    );
  }
}

/// Миниатюра страницы в редакторе: рендер исходной страницы через PDF-движок
/// либо условное изображение пустого листа с выбранной подложкой.
class _EditorThumb extends StatefulWidget {
  const _EditorThumb({
    super.key,
    required this.engine,
    required this.sourcePath,
    required this.password,
    required this.page,
    required this.thumbDir,
    required this.counter,
  });

  final PdfEngine engine;
  final String sourcePath;
  final String? password;
  final _EditorPage page;
  final Directory? thumbDir;
  final int Function() counter;

  @override
  State<_EditorThumb> createState() => _EditorThumbState();
}

class _EditorThumbState extends State<_EditorThumb> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = _render();
  }

  Future<Uint8List?> _render() async {
    final page = widget.page;
    final sourcePage = page.sourcePage;
    final dir = widget.thumbDir;
    if (sourcePage == null ||
        sourcePathEmpty(widget.sourcePath) ||
        dir == null) {
      return null;
    }
    final target = File(p.join(dir.path, 'thumb_${widget.counter()}.png'));
    try {
      await widget.engine.renderPage(
        File(widget.sourcePath),
        sourcePage,
        target,
        dpi: 36,
        password: widget.password,
      );
      final bytes = await target.readAsBytes();
      return bytes;
    } on Object catch (error) {
      debugPrint('Миниатюра страницы недоступна: $error');
      return null;
    } finally {
      if (target.existsSync()) {
        try {
          target.deleteSync();
        } on FileSystemException catch (error) {
          debugPrint('Не удалось удалить миниатюру: $error');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final Widget child;
    if (page.sourcePage == null) {
      child = _BlankSheetThumb(background: page.background);
    } else {
      child = FutureBuilder<Uint8List?>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: Icon(Icons.hourglass_empty, size: 18));
          }
          final bytes = snapshot.data;
          if (bytes == null) {
            return const Icon(Icons.description_outlined, size: 26);
          }
          return RotatedBox(
            quarterTurns: (page.rotation ~/ 90) % 4,
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
            ),
          );
        },
      );
    }
    return SizedBox(width: 80, height: 92, child: Center(child: child));
  }
}

bool sourcePathEmpty(String path) => path.trim().isEmpty;

class _BlankSheetThumb extends StatelessWidget {
  const _BlankSheetThumb({required this.background});

  final PdfBackgroundStyle background;

  @override
  Widget build(BuildContext context) {
    if (background == PdfBackgroundStyle.white) {
      return Container(
        width: 56,
        height: 78,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: Colors.black26),
        ),
        child: const Icon(
          Icons.description_outlined,
          size: 20,
          color: Colors.black26,
        ),
      );
    }
    return CustomPaint(
      size: const Size(56, 78),
      painter: _BlankSheetPainter(background),
    );
  }
}

class _BlankSheetPainter extends CustomPainter {
  const _BlankSheetPainter(this.background);

  final PdfBackgroundStyle background;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = Colors.white);
    if (background == PdfBackgroundStyle.grid) {
      final paint = Paint()
        ..color = const Color(0xFF9BB8D3)
        ..strokeWidth = 0.5;
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
      }
      for (var y = 0.0; y < size.height; y += 7) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      }
    } else if (background == PdfBackgroundStyle.ruled) {
      final line = Paint()
        ..color = const Color(0xFF90CAF9)
        ..strokeWidth = 0.7;
      for (var y = 10.0; y < size.height; y += 9) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
      }
      final margin = Paint()
        ..color = const Color(0xFFE57373)
        ..strokeWidth = 1;
      canvas.drawLine(const Offset(16, 0), Offset(16, size.height), margin);
    }
    canvas.drawRect(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black26
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _BlankSheetPainter oldDelegate) =>
      oldDelegate.background != background;
}
