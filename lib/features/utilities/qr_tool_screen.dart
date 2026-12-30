import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/qr/qr_codec.dart';
import '../../core/widgets/status_views.dart';
import 'utilities_common.dart';

/// Максимальный размер изображения для распознавания QR-кода (50 МБ).
const int kQrMaxDecodeBytes = 50 * 1024 * 1024;

const int _qrQuietZone = 4;
const List<int> _qrScales = <int>[4, 8, 12];

Future<Uint8List> _encodeQrPngIsolate(
  String payload,
  int scale,
  int quietZone,
) {
  return Isolate.run(
    () => QrCodec.encodePng(payload, scale: scale, quietZone: quietZone),
  );
}

enum _QrDecodeFailure {
  missing,
  tooLarge,
  notFound,
  failed;

  String get widgetKey => switch (this) {
    _QrDecodeFailure.missing => 'qr-decode-error-missing',
    _QrDecodeFailure.tooLarge => 'qr-decode-error-too-large',
    _QrDecodeFailure.notFound => 'qr-decode-error-not-found',
    _QrDecodeFailure.failed => 'qr-decode-error-failed',
  };
}

/// Экран «QR-коды»: генерация PNG из текста/ссылки и распознавание QR-кодов
/// из изображений. Полностью офлайн, исходные изображения только читаются.
class QrToolScreen extends StatefulWidget {
  const QrToolScreen({
    super.key,
    this.initialText,
    this.initialImage,
    this.saveFile,
    this.maxDecodeBytes = kQrMaxDecodeBytes,
  }) : assert(maxDecodeBytes > 0, 'maxDecodeBytes должен быть больше нуля');

  /// Предзаполненный текст для генерации QR-кода.
  final String? initialText;

  /// Предзаполненный путь к изображению для распознавания (для тестов и
  /// переходов); при наличии запускает декодирование сразу после первой
  /// отрисовки.
  final String? initialImage;

  /// Точка подмены сохранения PNG в тестах: `saveFile(fileName, bytes)`
  /// возвращает путь/URI сохранённого файла или `null` при отмене. По
  /// умолчанию используется системный диалог [FilePicker.saveFile].
  final Future<String?> Function(String fileName, List<int> bytes)? saveFile;

  /// Предельный размер изображения для декодирования в байтах.
  final int maxDecodeBytes;

  @override
  State<QrToolScreen> createState() => _QrToolScreenState();
}

class _QrToolScreenState extends State<QrToolScreen> {
  late final TextEditingController _payloadController;

  int _scale = 8;
  Uint8List? _pngBytes;
  bool _encoding = false;
  String? _generateError;
  int _encodeGeneration = 0;

  bool _saving = false;
  String? _savedPath;
  String? _saveError;

  String? _imagePath;
  int? _imageSize;
  bool _decoding = false;
  String? _decodedText;
  String? _decodeError;
  _QrDecodeFailure? _decodeFailure;
  int _decodeGeneration = 0;

  @override
  void initState() {
    super.initState();
    _payloadController = TextEditingController(text: widget.initialText ?? '');
    final image = widget.initialImage?.trim();
    if (image != null && image.isNotEmpty) {
      _imagePath = image;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_decodeFile(image));
      });
    }
  }

  @override
  void dispose() {
    _payloadController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _invalidatePreview() {
    if (_pngBytes == null &&
        _generateError == null &&
        _saveError == null &&
        _savedPath == null) {
      return;
    }
    setState(() {
      _pngBytes = null;
      _generateError = null;
      _saveError = null;
      _savedPath = null;
    });
  }

  Future<void> _pastePayload() async {
    final l10n = AppLocalizations.of(context);
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final text = data?.text;
      if (text == null || text.isEmpty) {
        _showSnack(l10n.tr('utilities.clipboardEmpty'));
        return;
      }
      _payloadController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() {
        _pngBytes = null;
        _generateError = null;
        _saveError = null;
        _savedPath = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'utilities.pasteFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  void _selectScale(int scale) {
    if (_encoding || _scale == scale) return;
    setState(() {
      _scale = scale;
      _pngBytes = null;
      _generateError = null;
      _saveError = null;
      _savedPath = null;
    });
  }

  Future<void> _generate() async {
    if (_encoding) return;
    final l10n = AppLocalizations.of(context);
    final payload = _payloadController.text;
    if (payload.isEmpty) {
      setState(() {
        _pngBytes = null;
        _generateError = l10n.tr('utilities.qr.emptyPayload');
        _saveError = null;
        _savedPath = null;
      });
      return;
    }
    final scale = _scale;
    const quietZone = _qrQuietZone;
    final generation = ++_encodeGeneration;
    setState(() {
      _encoding = true;
      _pngBytes = null;
      _generateError = null;
      _saveError = null;
      _savedPath = null;
    });
    try {
      final bytes = await _encodeQrPngIsolate(payload, scale, quietZone);
      if (!mounted || generation != _encodeGeneration) return;
      setState(() {
        _pngBytes = bytes;
        _encoding = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _encodeGeneration) return;
      setState(() {
        _generateError = l10n.tr(
          'utilities.qr.generateFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
        _encoding = false;
      });
    }
  }

  String _qrFileName() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return 'omniforge-qr-$stamp.png';
  }

  Future<void> _savePng() async {
    final bytes = _pngBytes;
    if (bytes == null || _saving) return;
    final l10n = AppLocalizations.of(context);
    final fileName = _qrFileName();
    setState(() {
      _saving = true;
      _saveError = null;
      _savedPath = null;
    });
    try {
      final String? path;
      if (widget.saveFile != null) {
        path = await widget.saveFile!(fileName, bytes);
      } else {
        path = await saveBytesWithFilePicker(
          fileName: fileName,
          bytes: bytes,
          mimeType: 'image/png',
          dialogTitle: l10n.tr('utilities.qr.save'),
        );
      }
      if (!mounted) return;
      if (path == null) return;
      setState(() => _savedPath = path);
      _showSnack(l10n.tr('utilities.qr.saved', params: {'path': path}));
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'utilities.qr.saveFailed',
        params: <String, String>{'error': describeObjectError(l10n, error)},
      );
      setState(() => _saveError = message);
      _showSnack(message);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _pickImage() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('utilities.qr.pickImage'),
        type: FileType.image,
      );
      if (!mounted || selected.isEmpty) return;
      final path = selected.first.path?.trim();
      if (path == null || path.isEmpty) return;
      setState(() {
        _imagePath = path;
        _imageSize = null;
        _decodedText = null;
        _decodeError = null;
        _decodeFailure = null;
      });
      await _decodeFile(path);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _decodedText = null;
        _decodeFailure = _QrDecodeFailure.failed;
        _decodeError = l10n.tr(
          'utilities.qr.pickImageFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
      });
    }
  }

  Future<void> _decodeFile(String path) async {
    final l10n = AppLocalizations.of(context);
    final maxBytes = widget.maxDecodeBytes;
    final maxLabel = formatByteSize(context, maxBytes);
    final generation = ++_decodeGeneration;
    setState(() {
      _decoding = true;
      _decodedText = null;
      _decodeError = null;
      _decodeFailure = null;
    });
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (!mounted || generation != _decodeGeneration) return;
        setState(() {
          _imageSize = null;
          _decodeFailure = _QrDecodeFailure.missing;
          _decodeError = l10n.tr(
            'utilities.qr.fileNotFound',
            params: <String, String>{'path': path},
          );
          _decoding = false;
        });
        return;
      }
      final size = await file.length();
      if (!mounted || generation != _decodeGeneration) return;
      if (size > maxBytes) {
        setState(() {
          _imageSize = size;
          _decodeFailure = _QrDecodeFailure.tooLarge;
          _decodeError = l10n.tr(
            'utilities.qr.fileTooLarge',
            params: <String, String>{'max': maxLabel},
          );
          _decoding = false;
        });
        return;
      }
      if (size == 0) {
        setState(() {
          _imageSize = size;
          _decodeFailure = _QrDecodeFailure.notFound;
          _decodeError = l10n.tr('utilities.qr.notFound');
          _decoding = false;
        });
        return;
      }
      setState(() => _imageSize = size);
      final text = await QrCodec.decodeImageFile(file);
      if (!mounted || generation != _decodeGeneration) return;
      if (text == null) {
        setState(() {
          _decodeFailure = _QrDecodeFailure.notFound;
          _decodeError = l10n.tr('utilities.qr.notFound');
          _decoding = false;
        });
      } else {
        setState(() {
          _decodedText = text;
          _decoding = false;
        });
      }
    } on Object catch (error) {
      if (!mounted || generation != _decodeGeneration) return;
      setState(() {
        _decodeFailure = _QrDecodeFailure.failed;
        _decodeError = l10n.tr(
          'utilities.qr.decodeFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
        _decoding = false;
      });
    }
  }

  Future<void> _retryDecode() async {
    final path = _imagePath;
    if (path == null || _decoding) return;
    await _decodeFile(path);
  }

  Future<void> _copyDecoded() async {
    final text = _decodedText;
    if (text == null) return;
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      _showSnack(l10n.tr('utilities.copied'));
    } on Object catch (error) {
      _showSnack(
        l10n.tr(
          'utilities.copyFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('utilities.qr.title'))),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 940;
            final horizontal = constraints.maxWidth < 600 ? 12.0 : 20.0;
            final header = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('utilities.qr.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('utilities.qr.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            );
            final generateCard = _buildGenerateCard(l10n);
            final decodeCard = _buildDecodeCard(l10n);
            final content = wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: generateCard),
                      const SizedBox(width: 16),
                      Expanded(child: decodeCard),
                    ],
                  )
                : Column(
                    children: <Widget>[
                      generateCard,
                      const SizedBox(height: 12),
                      decodeCard,
                    ],
                  );
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1100),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      header,
                      const SizedBox(height: 16),
                      content,
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildGenerateCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.qr_code_2,
              title: l10n.tr('utilities.qr.generate.title'),
              subtitle: l10n.tr('utilities.qr.generate.subtitle'),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey<String>('qr-payload-field'),
              controller: _payloadController,
              enabled: !_encoding,
              maxLines: 4,
              minLines: 2,
              keyboardType: TextInputType.multiline,
              decoration: InputDecoration(
                labelText: l10n.tr('utilities.qr.payloadLabel'),
                hintText: l10n.tr('utilities.qr.payloadHint'),
                border: const OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
              onChanged: (_) => _invalidatePreview(),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                OutlinedButton.icon(
                  key: const ValueKey<String>('qr-paste-button'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _encoding ? null : _pastePayload,
                  icon: const Icon(Icons.content_paste_outlined),
                  label: Text(l10n.tr('utilities.paste')),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              l10n.tr('utilities.qr.scaleLabel'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final scale in _qrScales)
                  ChoiceChip(
                    key: ValueKey<String>('qr-scale-$scale'),
                    label: Text(
                      l10n.tr(
                        'utilities.qr.scaleOption',
                        params: <String, String>{'scale': '$scale'},
                      ),
                    ),
                    selected: _scale == scale,
                    showCheckmark: false,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    onSelected: _encoding ? null : (_) => _selectScale(scale),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey<String>('qr-generate-button'),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _encoding ? null : _generate,
              icon: const Icon(Icons.qr_code_2),
              label: Text(l10n.tr('utilities.qr.generateButton')),
            ),
            const SizedBox(height: 16),
            if (_encoding) ...<Widget>[
              const LinearProgressIndicator(
                key: ValueKey<String>('qr-generate-progress'),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('utilities.qr.generating'),
                style: theme.textTheme.bodySmall,
              ),
            ] else if (_generateError != null) ...<Widget>[
              UtilitiesErrorBox(
                key: const ValueKey<String>('qr-generate-error'),
                message: _generateError!,
              ),
            ] else if (_pngBytes == null) ...<Widget>[
              UtilitiesPlaceholder(
                key: const ValueKey<String>('qr-generate-empty'),
                icon: Icons.qr_code_2,
                message: l10n.tr('utilities.qr.generateEmpty'),
              ),
            ] else ...<Widget>[
              Center(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: SizedBox(
                    width: 240,
                    height: 240,
                    child: Image.memory(
                      _pngBytes!,
                      key: const ValueKey<String>('qr-preview-image'),
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.none,
                      semanticLabel: l10n.tr('utilities.qr.previewSemantics'),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    key: const ValueKey<String>('qr-save-button'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: _saving ? null : _savePng,
                    icon: const Icon(Icons.save_alt_outlined),
                    label: Text(
                      l10n.tr(
                        _saving ? 'utilities.qr.saving' : 'utilities.qr.save',
                      ),
                    ),
                  ),
                ],
              ),
              if (_saveError != null) ...<Widget>[
                const SizedBox(height: 10),
                UtilitiesErrorBox(
                  key: const ValueKey<String>('qr-save-error'),
                  message: _saveError!,
                ),
              ],
              if (_savedPath != null) ...<Widget>[
                const SizedBox(height: 10),
                SelectableText(
                  l10n.tr(
                    'utilities.qr.savedPath',
                    params: <String, String>{'path': _savedPath!},
                  ),
                  key: const ValueKey<String>('qr-saved-path'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDecodeCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final failureKey = _decodeFailure?.widgetKey;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.qr_code_scanner,
              title: l10n.tr('utilities.qr.decode.title'),
              subtitle: l10n.tr('utilities.qr.decode.subtitle'),
            ),
            const SizedBox(height: 16),
            if (_imagePath == null)
              Text(
                l10n.tr('utilities.qr.noImage'),
                key: const ValueKey<String>('qr-decode-no-image'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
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
                    SelectableText(
                      _imagePath!,
                      key: const ValueKey<String>('qr-image-path'),
                      style: theme.textTheme.bodySmall,
                    ),
                    if (_imageSize != null) ...<Widget>[
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Text(
                            l10n.tr('utilities.qr.imageSizeLabel'),
                            style: theme.textTheme.labelMedium,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            formatByteSize(context, _imageSize!),
                            key: const ValueKey<String>('qr-image-size'),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey<String>('qr-decode-pick-button'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _decoding ? null : _pickImage,
              icon: const Icon(Icons.image_search_outlined),
              label: Text(l10n.tr('utilities.qr.pickImage')),
            ),
            const SizedBox(height: 16),
            if (_decoding) ...<Widget>[
              const LinearProgressIndicator(
                key: ValueKey<String>('qr-decode-progress'),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('utilities.qr.decoding'),
                style: theme.textTheme.bodySmall,
              ),
            ] else if (_decodeError != null) ...<Widget>[
              UtilitiesErrorBox(
                key: ValueKey<String>(failureKey ?? 'qr-decode-error-failed'),
                message: _decodeError!,
                onRetry: _imagePath == null ? null : _retryDecode,
              ),
            ] else if (_decodedText != null) ...<Widget>[
              Text(
                l10n.tr('utilities.qr.decodedTitle'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  _decodedText!,
                  key: const ValueKey<String>('qr-decoded-text'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey<String>('qr-decode-copy-button'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _copyDecoded,
                icon: const Icon(Icons.copy_outlined),
                label: Text(l10n.tr('utilities.copy')),
              ),
            ] else ...<Widget>[
              UtilitiesPlaceholder(
                key: const ValueKey<String>('qr-decode-empty'),
                icon: Icons.qr_code_scanner,
                message: l10n.tr('utilities.qr.decodeEmptyHint'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
