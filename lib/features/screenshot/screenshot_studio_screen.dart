import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import '../../core/image/image_annotations.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../platform/windows_quick_capture.dart';
import '../ocr/ocr_tools_screen.dart';
import '../utilities/utilities_common.dart';
import 'annotation_painter.dart';

/// Инструмент «скриншот-студия»: скриншот/изображение, разметка и приватность.
enum ScreenshotTool {
  rectangle,
  ellipse,
  arrow,
  line,
  highlight,
  text,
  blur,
  pixelate,
  crop;

  String get labelKey => 'screenshot.tool.$name';

  IconData get icon {
    switch (this) {
      case ScreenshotTool.rectangle:
        return Icons.crop_square;
      case ScreenshotTool.ellipse:
        return Icons.circle_outlined;
      case ScreenshotTool.arrow:
        return Icons.north_east;
      case ScreenshotTool.line:
        return Icons.remove;
      case ScreenshotTool.highlight:
        return Icons.highlight_alt;
      case ScreenshotTool.text:
        return Icons.title;
      case ScreenshotTool.blur:
        return Icons.blur_on;
      case ScreenshotTool.pixelate:
        return Icons.grid_on;
      case ScreenshotTool.crop:
        return Icons.crop;
    }
  }

  bool get isPrivacy =>
      this == ScreenshotTool.blur || this == ScreenshotTool.pixelate;
}

/// Палитра аннотаций (ARGB).
const List<({String id, int argb})> kScreenshotPalette =
    <({String id, int argb})>[
      (id: 'red', argb: 0xFFE53935),
      (id: 'amber', argb: 0xFFFFB300),
      (id: 'green', argb: 0xFF2E7D32),
      (id: 'blue', argb: 0xFF1E88E5),
      (id: 'black', argb: 0xFF111111),
      (id: 'white', argb: 0xFFFFFFFF),
    ];

/// Колбэк сохранения (для тестов и интеграций). Возвращает путь или `null`.
typedef ScreenshotSaveCallback = Future<String?> Function({
  required String fileName,
  required Uint8List bytes,
  String? dialogTitle,
});

/// Колбэк выбора файла: возвращает путь или `null`.
typedef ScreenshotPickCallback = Future<String?> Function();

/// Экран «Скриншот-студия».
class ScreenshotStudioScreen extends ConsumerStatefulWidget {
  const ScreenshotStudioScreen({
    super.key,
    this.initialImageBytes,
    this.initialFileName,
    this.saveOverride,
    this.pickOverride,
  });

  final Uint8List? initialImageBytes;
  final String? initialFileName;
  final ScreenshotSaveCallback? saveOverride;
  final ScreenshotPickCallback? pickOverride;

  @override
  ConsumerState<ScreenshotStudioScreen> createState() =>
      _ScreenshotStudioScreenState();
}

class _ScreenshotStudioScreenState
    extends ConsumerState<ScreenshotStudioScreen> {
  Uint8List? _bytes;
  img.Image? _decoded;
  String _name = 'screenshot';
  ImageAnnotationEditor _editor = ImageAnnotationEditor();
  ScreenshotTool _tool = ScreenshotTool.rectangle;
  int _colorArgb = kScreenshotPalette.first.argb;
  double _strokeWidth = 3;
  int _nextId = 1;
  Offset? _dragStart;
  Offset? _dragCurrent;
  Rect? _cropRect;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialImageBytes;
    if (initial != null && initial.isNotEmpty) {
      _adoptBytes(initial, widget.initialFileName ?? 'screenshot');
    }
  }

  @override
  void didUpdateWidget(covariant ScreenshotStudioScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.initialImageBytes;
    if (next != null &&
        next.isNotEmpty &&
        !identical(next, oldWidget.initialImageBytes)) {
      setState(() {
        _adoptBytes(next, widget.initialFileName ?? 'screenshot');
      });
    }
  }

  void _adoptBytes(Uint8List bytes, String name, {img.Image? decoded}) {
    final image = decoded ?? img.decodeImage(bytes);
    if (image == null) {
      _bytes = null;
      _decoded = null;
      _error = const AppLocalizations(Locale('ru'))
          .tr('screenshot.invalidImage');
      return;
    }
    _bytes = bytes;
    _decoded = image;
    _name = _sanitizeName(name);
    _editor = ImageAnnotationEditor();
    _cropRect = null;
    _dragStart = null;
    _dragCurrent = null;
    _nextId = 1;
    _error = null;
  }

  String _sanitizeName(String raw) {
    final base = raw.replaceAll('\\', '/').split('/').last;
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    final cleaned = stem.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    return cleaned.isEmpty ? 'screenshot' : cleaned;
  }

  String _tr(String key, {Map<String, String>? params}) {
    return AppLocalizations.of(context).tr(key, params: params);
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickFile() async {
    if (_busy) return;
    try {
      final String? path;
      if (widget.pickOverride != null) {
        path = await widget.pickOverride!();
      } else {
        final selected = await FilePicker.pickFiles(
          dialogTitle: _tr('screenshot.pickTitle'),
          type: FileType.custom,
          allowedExtensions: const <String>[
            'png',
            'jpg',
            'jpeg',
            'webp',
            'bmp',
            'gif',
          ],
        );
        path = selected.isEmpty || selected.first.path == null
            ? null
            : selected.first.path!;
      }
      final resolvedPath = path;
      if (resolvedPath == null || resolvedPath.trim().isEmpty) return;
      final bytes = await File(resolvedPath).readAsBytes();
      if (!mounted) return;
      setState(() => _adoptBytes(bytes, resolvedPath));
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _tr('screenshot.openError', params: {'error': '$error'});
      });
    }
  }

  Future<void> _captureScreen() async {
    if (_busy) return;
    final WindowsQuickCapture capture = ref.read(windowsQuickCaptureProvider);
    if (!capture.isSupported) {
      _showSnack(_tr('screenshot.windowsOnly'));
      return;
    }
    try {
      final shot = await capture.captureRegion();
      if (shot == null || shot.isEmpty) return;
      if (!mounted) return;
      setState(() => _adoptBytes(shot.toPng(), 'screenshot'));
    } on QuickCaptureException catch (error) {
      if (!mounted) return;
      _showSnack(
        _tr('screenshot.captureError', params: {'error': error.message}),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(_tr('screenshot.captureError', params: {'error': '$error'}));
    }
  }

  Future<void> _pasteClipboard() async {
    if (_busy) return;
    final WindowsQuickCapture capture = ref.read(windowsQuickCaptureProvider);
    if (!capture.isSupported) {
      _showSnack(_tr('screenshot.windowsOnly'));
      return;
    }
    try {
      QuickCapturedImage? image;
      try {
        image = await capture.readClipboardImage();
      } on QuickCaptureException catch (error) {
        if (error.code != 'UNSUPPORTED_CLIPBOARD_IMAGE') rethrow;
      }
      if (image != null && image.isNotEmpty) {
        if (!mounted) return;
        setState(() => _adoptBytes(image!.toPng(), 'clipboard'));
        return;
      }
      final files = await capture.readClipboardFiles();
      String? first;
      for (final path in files) {
        final lower = path.toLowerCase();
        if (lower.endsWith('.png') ||
            lower.endsWith('.jpg') ||
            lower.endsWith('.jpeg') ||
            lower.endsWith('.webp') ||
            lower.endsWith('.bmp')) {
          first = path;
          break;
        }
      }
      if (first == null) {
        _showSnack(_tr('screenshot.noClipboardImage'));
        return;
      }
      final bytes = await File(first).readAsBytes();
      if (!mounted) return;
      final adoptedName = first;
      setState(() => _adoptBytes(bytes, adoptedName));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(_tr('screenshot.captureError', params: {'error': '$error'}));
    }
  }

  ImageAnnotation? _buildDraft(ImageAnnotationKind kind) {
    final start = _dragStart;
    final current = _dragCurrent;
    if (start == null || current == null) return null;
    return ImageAnnotation(
      id: 'draft',
      kind: kind,
      x0: start.dx,
      y0: start.dy,
      x1: current.dx,
      y1: current.dy,
      colorArgb: _colorArgb,
      strokeWidth: _strokeWidth,
      fontSize: math.max(14, _strokeWidth * 8),
    );
  }

  ImageAnnotationKind? _kindForTool(ScreenshotTool tool) {
    switch (tool) {
      case ScreenshotTool.rectangle:
        return ImageAnnotationKind.rectangle;
      case ScreenshotTool.ellipse:
        return ImageAnnotationKind.ellipse;
      case ScreenshotTool.arrow:
        return ImageAnnotationKind.arrow;
      case ScreenshotTool.line:
        return ImageAnnotationKind.line;
      case ScreenshotTool.highlight:
        return ImageAnnotationKind.highlight;
      case ScreenshotTool.text:
        return ImageAnnotationKind.text;
      case ScreenshotTool.blur:
        return ImageAnnotationKind.blur;
      case ScreenshotTool.pixelate:
        return ImageAnnotationKind.pixelate;
      case ScreenshotTool.crop:
        return null;
    }
  }

  Future<void> _finishDrag(Offset end) async {
    final start = _dragStart;
    final image = _decoded;
    _dragCurrent = end;
    if (start == null || image == null) {
      if (mounted) setState(_clearDrag);
      return;
    }
    if (_tool == ScreenshotTool.crop) {
      final rect = Rect.fromPoints(start, end);
      if (mounted) {
        setState(() {
          _cropRect = rect.width >= 2 && rect.height >= 2 ? rect : null;
          _clearDrag();
        });
      }
      return;
    }
    final kind = _kindForTool(_tool);
    if (kind == null) {
      if (mounted) setState(_clearDrag);
      return;
    }
    if (_tool == ScreenshotTool.text) {
      if (mounted) setState(_clearDrag);
      final text = await _askText();
      if (text == null || text.trim().isEmpty) return;
      _addAnnotation(
        ImageAnnotation(
          id: 'a${_nextId++}',
          kind: kind,
          x0: start.dx,
          y0: start.dy,
          x1: end.dx,
          y1: end.dy,
          colorArgb: _colorArgb,
          strokeWidth: _strokeWidth,
          fontSize: math.max(14, _strokeWidth * 8),
          text: text.trim(),
        ),
      );
      return;
    }
    final annotation = ImageAnnotation(
      id: 'a${_nextId++}',
      kind: kind,
      x0: start.dx,
      y0: start.dy,
      x1: end.dx,
      y1: end.dy,
      colorArgb: _colorArgb,
      strokeWidth: _strokeWidth,
      pixelSize: math.max(6, (_strokeWidth * 4).round()),
      blurSigma: math.max(2, _strokeWidth * 2),
    );
    if (annotation.isDegenerateFor(image.width, image.height)) {
      if (mounted) setState(_clearDrag);
      return;
    }
    _addAnnotation(annotation);
  }

  void _addAnnotation(ImageAnnotation annotation) {
    final clamped = annotation.clampedTo(_decoded!.width, _decoded!.height);
    if (!mounted) return;
    setState(() {
      _clearDrag();
      final added = _editor.add(clamped);
      if (!added) {
        _error = _tr('screenshot.maxAnnotations');
      }
    });
  }

  void _clearDrag() {
    _dragStart = null;
    _dragCurrent = null;
  }

  Future<String?> _askText() {
    return showDialog<String>(
      context: context,
      builder: (_) => const _ScreenshotTextDialog(),
    );
  }

  void _applyCrop() {
    final rect = _cropRect;
    final image = _decoded;
    if (rect == null || image == null) return;
    final left = rect.left.round().clamp(0, image.width - 1);
    final top = rect.top.round().clamp(0, image.height - 1);
    final width = rect.width.round().clamp(1, image.width - left);
    final height = rect.height.round().clamp(1, image.height - top);
    final cropped = ImageAnnotations.crop(image, left, top, width, height);
    final png = Uint8List.fromList(img.encodePng(cropped));
    setState(() {
      _adoptBytes(png, '${_name}_crop', decoded: cropped);
    });
    _showSnack(_tr('screenshot.cropped'));
  }

  Future<Uint8List> _composeExport() async {
    final decoded = _decoded!;
    final annotations = _editor.annotations;
    final privacy = annotations
        .where(
          (item) =>
              item.kind == ImageAnnotationKind.blur ||
              item.kind == ImageAnnotationKind.pixelate,
        )
        .toList(growable: false);
    var baseBytes = _bytes!;
    if (privacy.isNotEmpty) {
      baseBytes = ImageAnnotations.renderPng(baseBytes, privacy);
    }
    final codec = await ui.instantiateImageCodec(baseBytes);
    final frame = await codec.getNextFrame();
    final source = frame.image;
    try {
      final width = decoded.width;
      final height = decoded.height;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      );
      canvas.drawImage(source, Offset.zero, Paint());
      for (final annotation in annotations) {
        if (privacy.contains(annotation)) continue;
        paintImageAnnotation(canvas, annotation, 1);
      }
      final picture = recorder.endRecording();
      final out = await picture.toImage(width, height);
      try {
        final data = await out.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) {
          throw StateError('Не удалось закодировать PNG.');
        }
        return data.buffer.asUint8List();
      } finally {
        out.dispose();
        picture.dispose();
      }
    } finally {
      source.dispose();
      codec.dispose();
    }
  }

  Future<void> _save() async {
    if (_busy || _decoded == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await _composeExport();
      final fileName = '${_name}_annotated.png';
      final String? path;
      if (widget.saveOverride != null) {
        path = await widget.saveOverride!(
          fileName: fileName,
          bytes: bytes,
          dialogTitle: _tr('screenshot.saveTitle'),
        );
      } else {
        path = await saveBytesWithFilePicker(
          fileName: fileName,
          bytes: bytes,
          mimeType: 'image/png',
          dialogTitle: _tr('screenshot.saveTitle'),
        );
      }
      if (!mounted) return;
      _showSnack(
        path == null
            ? _tr('screenshot.saveCancelled')
            : _tr('screenshot.saved', params: {'path': path}),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _tr('screenshot.saveError', params: {'error': '$error'});
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recognize() async {
    if (_busy || _decoded == null) return;
    setState(() => _busy = true);
    try {
      final bytes = _editor.annotations.isEmpty
          ? _bytes!
          : await _composeExport();
      final tempRoot = ref.read(appPathsProvider).tempRoot;
      await tempRoot.create(recursive: true);
      final file = File(
        '${tempRoot.path}${Platform.pathSeparator}screenshot_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OcrToolsScreen(initialFiles: <String>[file.path]),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(_tr('screenshot.saveError', params: {'error': '$error'}));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final decoded = _decoded;
    return Scaffold(
      key: const ValueKey<String>('screenshot-studio-screen'),
      appBar: AppBar(
        title: Text(l10n.tr('screenshot.title')),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('screenshot-pick-button'),
            tooltip: l10n.tr('screenshot.open'),
            onPressed: _busy ? null : _pickFile,
            icon: const Icon(Icons.folder_open_outlined),
          ),
          IconButton(
            key: const ValueKey<String>('screenshot-capture-button'),
            tooltip: l10n.tr('screenshot.capture'),
            onPressed: _busy ? null : _captureScreen,
            icon: const Icon(Icons.screenshot_monitor_outlined),
          ),
          IconButton(
            key: const ValueKey<String>('screenshot-paste-button'),
            tooltip: l10n.tr('screenshot.paste'),
            onPressed: _busy ? null : _pasteClipboard,
            icon: const Icon(Icons.content_paste_outlined),
          ),
          const SizedBox(width: OmniSpace.sm),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1180),
            child: Padding(
              padding: const EdgeInsets.all(OmniSpace.lg),
              child: decoded == null
                  ? _buildEmpty(l10n, theme)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildToolbar(l10n, theme),
                        if (_error != null) ...<Widget>[
                          const SizedBox(height: OmniSpace.sm),
                          UtilitiesErrorBox(message: _error!),
                        ],
                        const SizedBox(height: OmniSpace.md),
                        Expanded(child: _buildCanvasArea(l10n, theme)),
                        const SizedBox(height: OmniSpace.sm),
                        _buildStatusBar(l10n, theme),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmpty(AppLocalizations l10n, ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.screenshot_outlined,
            size: 56,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: OmniSpace.md),
          Text(
            l10n.tr('screenshot.emptyTitle'),
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: OmniSpace.xs),
          Text(
            l10n.tr('screenshot.emptyHint'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: OmniSpace.lg),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            alignment: WrapAlignment.center,
            children: <Widget>[
              FilledButton.icon(
                key: const ValueKey<String>('screenshot-empty-pick'),
                onPressed: _pickFile,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('screenshot.open')),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>('screenshot-empty-capture'),
                onPressed: _captureScreen,
                icon: const Icon(Icons.screenshot_monitor_outlined),
                label: Text(l10n.tr('screenshot.capture')),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>('screenshot-empty-paste'),
                onPressed: _pasteClipboard,
                icon: const Icon(Icons.content_paste_outlined),
                label: Text(l10n.tr('screenshot.paste')),
              ),
            ],
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: OmniSpace.lg),
            UtilitiesErrorBox(message: _error!),
          ],
        ],
      ),
    );
  }

  Widget _buildToolbar(AppLocalizations l10n, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final tool in ScreenshotTool.values)
              ChoiceChip(
                key: ValueKey<String>('screenshot-tool-${tool.name}'),
                avatar: Icon(tool.icon, size: 18),
                label: Text(l10n.tr(tool.labelKey)),
                selected: _tool == tool,
                onSelected: _busy ? null : (_) => setState(() => _tool = tool),
              ),
          ],
        ),
        const SizedBox(height: OmniSpace.sm),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final color in kScreenshotPalette)
              Semantics(
                button: true,
                selected: _colorArgb == color.argb,
                label: l10n.tr('screenshot.color.${color.id}'),
                child: InkWell(
                  key: ValueKey<String>('screenshot-color-${color.id}'),
                  borderRadius: BorderRadius.circular(16),
                  onTap: _busy
                      ? null
                      : () => setState(() => _colorArgb = color.argb),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Color(color.argb),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _colorArgb == color.argb
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                        width: _colorArgb == color.argb ? 3 : 1,
                      ),
                    ),
                  ),
                ),
              ),
            SizedBox(
              width: 140,
              child: Slider(
                key: const ValueKey<String>('screenshot-stroke-slider'),
                value: _strokeWidth,
                min: 1,
                max: 12,
                divisions: 11,
                label: '${_strokeWidth.round()}',
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _strokeWidth = value),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('screenshot-undo'),
              tooltip: l10n.tr('screenshot.undo'),
              onPressed: _editor.canUndo && !_busy
                  ? () => setState(() => _editor.undo())
                  : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              key: const ValueKey<String>('screenshot-redo'),
              tooltip: l10n.tr('screenshot.redo'),
              onPressed: _editor.canRedo && !_busy
                  ? () => setState(() => _editor.redo())
                  : null,
              icon: const Icon(Icons.redo),
            ),
            IconButton(
              key: const ValueKey<String>('screenshot-clear'),
              tooltip: l10n.tr('screenshot.clear'),
              onPressed: _editor.annotations.isNotEmpty && !_busy
                  ? () => setState(() => _editor.clear())
                  : null,
              icon: const Icon(Icons.layers_clear_outlined),
            ),
            if (_cropRect != null)
              FilledButton.tonalIcon(
                key: const ValueKey<String>('screenshot-apply-crop'),
                onPressed: _busy ? null : _applyCrop,
                icon: const Icon(Icons.crop),
                label: Text(l10n.tr('screenshot.applyCrop')),
              ),
            const SizedBox(width: OmniSpace.sm),
            FilledButton.icon(
              key: const ValueKey<String>('screenshot-save'),
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.save_alt),
              label: Text(l10n.tr('screenshot.save')),
            ),
            OutlinedButton.icon(
              key: const ValueKey<String>('screenshot-recognize'),
              onPressed: _busy ? null : _recognize,
              icon: const Icon(Icons.document_scanner_outlined),
              label: Text(l10n.tr('screenshot.recognize')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCanvasArea(AppLocalizations l10n, ThemeData theme) {
    final image = _decoded!;
    final bytes = _bytes!;
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.sm),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableWidth = constraints.maxWidth;
          final availableHeight = constraints.maxHeight;
          final scale = math.min(
            availableWidth / image.width,
            availableHeight / image.height,
          );
          final displayWidth = image.width * scale;
          final displayHeight = image.height * scale;
          final left = (availableWidth - displayWidth) / 2;
          final top = (availableHeight - displayHeight) / 2;
          Offset toImage(Offset local) => Offset(
            (local.dx / scale).clamp(0.0, image.width.toDouble()),
            (local.dy / scale).clamp(0.0, image.height.toDouble()),
          );
          final kind = _kindForTool(_tool);
          final draft = kind == null ? null : _buildDraft(kind);
          return ClipRect(
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: left,
                  top: top,
                  width: displayWidth,
                  height: displayHeight,
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.fill,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (context, error, stack) => ColoredBox(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: Center(
                        child: Text(l10n.tr('screenshot.invalidImage')),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: left,
                  top: top,
                  width: displayWidth,
                  height: displayHeight,
                  child: IgnorePointer(
                    child: CustomPaint(
                      key: const ValueKey<String>('screenshot-overlay'),
                      painter: AnnotationOverlayPainter(
                        annotations: _editor.annotations,
                        scale: scale,
                        draft: draft,
                        cropRect: _cropRect,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: left,
                  top: top,
                  width: displayWidth,
                  height: displayHeight,
                  child: GestureDetector(
                    key: const ValueKey<String>('screenshot-canvas'),
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (details) {
                      if (_busy) return;
                      final point = toImage(details.localPosition);
                      setState(() {
                        _dragStart = point;
                        _dragCurrent = point;
                        if (_tool == ScreenshotTool.crop) _cropRect = null;
                      });
                    },
                    onPanUpdate: (details) {
                      if (_busy || _dragStart == null) return;
                      final point = toImage(details.localPosition);
                      setState(() {
                        _dragCurrent = point;
                        if (_tool == ScreenshotTool.crop) {
                          _cropRect = Rect.fromPoints(_dragStart!, point);
                        }
                      });
                    },
                    onPanEnd: (details) {
                      if (_busy || _dragStart == null) return;
                      final point = details.localPosition == Offset.zero
                          ? _dragCurrent ?? _dragStart!
                          : toImage(details.localPosition);
                      unawaited(_finishDrag(point));
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusBar(AppLocalizations l10n, ThemeData theme) {
    final image = _decoded!;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Wrap(
      spacing: OmniSpace.lg,
      runSpacing: OmniSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text('$_name.png', style: theme.textTheme.labelLarge),
        Text(
          '${image.width}×${image.height}',
          key: const ValueKey<String>('screenshot-image-size'),
          style: muted,
        ),
        Text(
          l10n.tr(
            'screenshot.annotationsCount',
            params: <String, String>{'count': '${_editor.annotations.length}'},
          ),
          key: const ValueKey<String>('screenshot-annotation-count'),
          style: muted,
        ),
        if (_busy)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: OmniSpace.xs),
              Text(l10n.tr('screenshot.working'), style: muted),
            ],
          ),
      ],
    );
  }
}

/// Диалог ввода текста аннотации; владеет и корректно освобождает
/// [TextEditingController] после закрытия маршрута.
class _ScreenshotTextDialog extends StatefulWidget {
  const _ScreenshotTextDialog();

  @override
  State<_ScreenshotTextDialog> createState() => _ScreenshotTextDialogState();
}

class _ScreenshotTextDialogState extends State<_ScreenshotTextDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.tr('screenshot.textDialogTitle')),
      content: TextField(
        key: const ValueKey<String>('screenshot-text-field'),
        controller: _controller,
        autofocus: true,
        maxLength: 200,
        decoration: InputDecoration(
          hintText: l10n.tr('screenshot.textDialogHint'),
        ),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          key: const ValueKey<String>('screenshot-text-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          key: const ValueKey<String>('screenshot-text-ok'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.tr('common.apply')),
        ),
      ],
    );
  }
}
