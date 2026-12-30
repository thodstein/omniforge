import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import 'utilities_common.dart';

/// Алгоритм контрольной суммы, поддерживаемый офлайн-инструментом.
enum ChecksumAlgorithm {
  sha256,
  sha1,
  md5,
  sha512;

  String get id => name;

  String get labelKey => 'utilities.checksum.algorithm.$name';

  crypto.Hash get hash => switch (this) {
    ChecksumAlgorithm.sha256 => crypto.sha256,
    ChecksumAlgorithm.sha1 => crypto.sha1,
    ChecksumAlgorithm.md5 => crypto.md5,
    ChecksumAlgorithm.sha512 => crypto.sha512,
  };

  static ChecksumAlgorithm? tryParse(String? value) {
    if (value == null) return null;
    final normalized = value.trim().toLowerCase().replaceAll(
      RegExp(r'[\s_-]+'),
      '',
    );
    for (final algorithm in ChecksumAlgorithm.values) {
      if (algorithm.name == normalized) return algorithm;
    }
    return null;
  }
}

enum _ChecksumMode { text, file }

const int _fileChunkBytes = 1024 * 1024;

/// Вычисляет hex-дайджест текста (UTF-8). Верхнеуровневая функция для
/// выполнения в отдельном изоляте.
String computeTextChecksum(String algorithmId, String text) {
  final algorithm =
      ChecksumAlgorithm.tryParse(algorithmId) ?? ChecksumAlgorithm.sha256;
  final bytes = utf8.encode(text);
  return algorithm.hash.convert(bytes).toString();
}

Future<String> _computeTextChecksumIsolate(String algorithmId, String text) {
  return Isolate.run(() => computeTextChecksum(algorithmId, text));
}

class _DigestCollector implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Потоково читает файл чанками и считает контрольную сумму без загрузки
/// файла целиком в память.
Future<String> computeFileChecksum(
  ChecksumAlgorithm algorithm,
  File file,
) async {
  final collector = _DigestCollector();
  final sink = algorithm.hash.startChunkedConversion(collector);
  RandomAccessFile? raf;
  try {
    raf = await file.open();
    final buffer = Uint8List(_fileChunkBytes);
    while (true) {
      final read = await raf.readInto(buffer);
      if (read <= 0) break;
      if (read == buffer.length) {
        sink.add(buffer);
      } else {
        sink.add(Uint8List.sublistView(buffer, 0, read));
      }
    }
    sink.close();
  } finally {
    await raf?.close();
  }
  final digest = collector.value;
  if (digest == null) {
    throw StateError('Контрольная сумма не сформирована');
  }
  return digest.toString();
}

/// Экран «Контрольные суммы»: SHA-256, SHA-1, MD5 и SHA-512 для текста и
/// файлов. Полностью офлайн, файлы читаются чанками, исходники не изменяются.
class ChecksumToolScreen extends StatefulWidget {
  const ChecksumToolScreen({
    super.key,
    this.initialFile,
    this.initialText,
    this.initialAlgorithm,
  });

  /// Предзаполненный путь к файлу (используется тестами и переходами).
  final String? initialFile;

  /// Предзаполненный текст для режима «Текст».
  final String? initialText;

  /// Начальный алгоритм: `sha256`, `sha1`, `md5` или `sha512`.
  final String? initialAlgorithm;

  @override
  State<ChecksumToolScreen> createState() => _ChecksumToolScreenState();
}

class _ChecksumToolScreenState extends State<ChecksumToolScreen> {
  late final TextEditingController _textController;
  final TextEditingController _expectedController = TextEditingController();

  late _ChecksumMode _mode;
  late ChecksumAlgorithm _algorithm;
  String? _filePath;
  int? _fileSize;

  bool _busy = false;
  String? _result;
  String? _error;
  int _computeGeneration = 0;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.initialText ?? '');
    _algorithm =
        ChecksumAlgorithm.tryParse(widget.initialAlgorithm) ??
        ChecksumAlgorithm.sha256;
    final initialFile = widget.initialFile?.trim();
    final hasFile = initialFile != null && initialFile.isNotEmpty;
    _filePath = hasFile ? initialFile : null;
    _mode =
        hasFile && (widget.initialText == null || widget.initialText!.isEmpty)
        ? _ChecksumMode.file
        : _ChecksumMode.text;
    if (_mode == _ChecksumMode.file) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshFileSize());
      });
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _expectedController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refreshFileSize() async {
    final path = _filePath?.trim();
    if (path == null || path.isEmpty) {
      if (mounted && _fileSize != null) {
        setState(() => _fileSize = null);
      }
      return;
    }
    try {
      final size = await File(path).length();
      if (!mounted || _filePath?.trim() != path) return;
      setState(() => _fileSize = size);
    } on Object catch (error) {
      if (!mounted || _filePath?.trim() != path) return;
      final l10n = AppLocalizations.of(context);
      setState(() {
        _fileSize = null;
        _error = l10n.tr(
          'utilities.checksum.fileReadError',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
      });
    }
  }

  void _invalidateOutput() {
    if (_result == null && _error == null) return;
    setState(() {
      _result = null;
      _error = null;
    });
  }

  void _selectMode(_ChecksumMode mode) {
    if (_busy || _mode == mode) return;
    setState(() {
      _mode = mode;
      _result = null;
      _error = null;
    });
    if (mode == _ChecksumMode.file && _filePath != null) {
      unawaited(_refreshFileSize());
    }
  }

  void _selectAlgorithm(ChecksumAlgorithm algorithm) {
    if (_busy || _algorithm == algorithm) return;
    setState(() {
      _algorithm = algorithm;
      _result = null;
      _error = null;
    });
  }

  Future<void> _pickFile() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('utilities.checksum.pickFile'),
        type: FileType.any,
      );
      if (!mounted || selected.isEmpty) return;
      final path = selected.first.path?.trim();
      if (path == null || path.isEmpty) {
        setState(() {
          _error = l10n.tr('utilities.checksum.noFile');
          _result = null;
        });
        return;
      }
      setState(() {
        _filePath = path;
        _fileSize = null;
        _result = null;
        _error = null;
      });
      await _refreshFileSize();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = l10n.tr(
          'utilities.checksum.pickFileError',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
        _result = null;
      });
    }
  }

  Future<void> _compute() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final mode = _mode;
    final algorithm = _algorithm;
    final text = _textController.text;
    final path = _filePath?.trim();
    if (mode == _ChecksumMode.file && (path == null || path.isEmpty)) {
      setState(() {
        _result = null;
        _error = l10n.tr('utilities.checksum.noFile');
      });
      return;
    }
    final generation = ++_computeGeneration;
    setState(() {
      _busy = true;
      _result = null;
      _error = null;
    });
    try {
      final String digest;
      if (mode == _ChecksumMode.text) {
        digest = await _computeTextChecksumIsolate(algorithm.id, text);
      } else {
        final file = File(path!);
        final size = await file.length();
        if (mounted && generation == _computeGeneration) {
          setState(() => _fileSize = size);
        }
        digest = await computeFileChecksum(algorithm, file);
      }
      if (!mounted || generation != _computeGeneration) return;
      setState(() {
        _result = digest;
        _busy = false;
      });
    } on UtilitiesActionException catch (error) {
      if (!mounted || generation != _computeGeneration) return;
      setState(() {
        _error = error.message;
        _busy = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _computeGeneration) return;
      setState(() {
        _error = l10n.tr(
          'utilities.checksum.error',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
        _busy = false;
      });
    }
  }

  Future<void> _copyResult() async {
    final text = _result;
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

  String _normalizeExpected(String raw) {
    var value = raw.trim().toLowerCase();
    final colonIndex = value.indexOf(':');
    if (colonIndex > 0) {
      final prefix = value
          .substring(0, colonIndex)
          .replaceAll(RegExp(r'[\s_-]+'), '');
      const knownPrefixes = <String>{'sha256', 'sha1', 'md5', 'sha512'};
      if (knownPrefixes.contains(prefix)) {
        value = value.substring(colonIndex + 1);
      }
    }
    return value.replaceAll(RegExp(r'\s+'), '');
  }

  bool? _compareWithExpected() {
    final result = _result;
    if (result == null) return null;
    final expected = _normalizeExpected(_expectedController.text);
    if (expected.isEmpty) return null;
    return expected == result.toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final compare = _compareWithExpected();
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('utilities.checksum.title'))),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 940;
            final horizontal = constraints.maxWidth < 600 ? 12.0 : 20.0;
            final header = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('utilities.checksum.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('utilities.checksum.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            );
            final settingsCard = _buildSettingsCard(l10n);
            final inputCard = _buildInputCard(l10n);
            final resultCard = _buildResultCard(l10n, compare);
            final content = wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          children: <Widget>[
                            settingsCard,
                            const SizedBox(height: 12),
                            inputCard,
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(child: resultCard),
                    ],
                  )
                : Column(
                    children: <Widget>[
                      settingsCard,
                      const SizedBox(height: 12),
                      inputCard,
                      const SizedBox(height: 12),
                      resultCard,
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

  Widget _buildSettingsCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr('utilities.checksum.modeLabel'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                ChoiceChip(
                  key: const ValueKey<String>('checksum-mode-text'),
                  avatar: const Icon(Icons.notes_outlined, size: 18),
                  label: Text(l10n.tr('utilities.checksum.mode.text')),
                  selected: _mode == _ChecksumMode.text,
                  showCheckmark: false,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  onSelected: _busy
                      ? null
                      : (_) => _selectMode(_ChecksumMode.text),
                ),
                ChoiceChip(
                  key: const ValueKey<String>('checksum-mode-file'),
                  avatar: const Icon(
                    Icons.insert_drive_file_outlined,
                    size: 18,
                  ),
                  label: Text(l10n.tr('utilities.checksum.mode.file')),
                  selected: _mode == _ChecksumMode.file,
                  showCheckmark: false,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  onSelected: _busy
                      ? null
                      : (_) => _selectMode(_ChecksumMode.file),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              l10n.tr('utilities.checksum.algorithmLabel'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final algorithm in ChecksumAlgorithm.values)
                  ChoiceChip(
                    key: ValueKey<String>('checksum-alg-${algorithm.name}'),
                    label: Text(l10n.tr(algorithm.labelKey)),
                    selected: _algorithm == algorithm,
                    showCheckmark: false,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    onSelected: _busy
                        ? null
                        : (_) => _selectAlgorithm(algorithm),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (_mode == _ChecksumMode.text) ...<Widget>[
              TextField(
                key: const ValueKey<String>('checksum-text-field'),
                controller: _textController,
                enabled: !_busy,
                maxLines: 6,
                minLines: 3,
                keyboardType: TextInputType.multiline,
                decoration: InputDecoration(
                  labelText: l10n.tr('utilities.checksum.textLabel'),
                  hintText: l10n.tr('utilities.checksum.textHint'),
                  border: const OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
                onChanged: (_) => _invalidateOutput(),
              ),
            ] else ...<Widget>[
              Text(
                l10n.tr('utilities.checksum.fileLabel'),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              if (_filePath == null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    l10n.tr('utilities.checksum.noFile'),
                    key: const ValueKey<String>('checksum-file-empty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else ...<Widget>[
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
                        _filePath!,
                        key: const ValueKey<String>('checksum-file-path'),
                        style: theme.textTheme.bodySmall,
                      ),
                      if (_fileSize != null) ...<Widget>[
                        const SizedBox(height: 6),
                        Row(
                          children: <Widget>[
                            Text(
                              l10n.tr('utilities.checksum.fileSizeLabel'),
                              style: theme.textTheme.labelMedium,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              formatByteSize(context, _fileSize!),
                              key: const ValueKey<String>('checksum-file-size'),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey<String>('checksum-pick-file-button'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                onPressed: _busy ? null : _pickFile,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('utilities.checksum.pickFile')),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey<String>('checksum-compute-button'),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _busy ? null : _compute,
              icon: const Icon(Icons.fingerprint),
              label: Text(l10n.tr('utilities.checksum.compute')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultCard(AppLocalizations l10n, bool? compare) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr('utilities.checksum.resultTitle'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            if (_busy) ...<Widget>[
              const LinearProgressIndicator(
                key: ValueKey<String>('checksum-progress'),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('utilities.checksum.computing'),
                style: theme.textTheme.bodySmall,
              ),
            ] else if (_error != null) ...<Widget>[
              UtilitiesErrorBox(
                key: const ValueKey<String>('checksum-error'),
                message: _error!,
              ),
            ] else if (_result == null) ...<Widget>[
              UtilitiesPlaceholder(
                key: const ValueKey<String>('checksum-empty-hint'),
                icon: Icons.fingerprint,
                message: l10n.tr('utilities.checksum.emptyHint'),
              ),
            ] else ...<Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  _result!,
                  key: const ValueKey<String>('checksum-result'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey<String>('checksum-copy-button'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _busy ? null : _copyResult,
                icon: const Icon(Icons.copy_outlined),
                label: Text(l10n.tr('utilities.copy')),
              ),
            ],
            const SizedBox(height: 18),
            TextField(
              key: const ValueKey<String>('checksum-expected-field'),
              controller: _expectedController,
              maxLines: 2,
              minLines: 1,
              decoration: InputDecoration(
                labelText: l10n.tr('utilities.checksum.expectedLabel'),
                hintText: l10n.tr('utilities.checksum.expectedHint'),
                helperText: l10n.tr('utilities.checksum.expectedHelper'),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_result != null) setState(() {});
              },
            ),
            if (compare != null) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                key: ValueKey<String>(
                  compare
                      ? 'checksum-compare-match'
                      : 'checksum-compare-mismatch',
                ),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: compare
                      ? theme.colorScheme.primaryContainer
                      : theme.colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      compare
                          ? Icons.check_circle_outline
                          : Icons.cancel_outlined,
                      size: 20,
                      color: compare
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.tr(
                          compare
                              ? 'utilities.checksum.compareMatch'
                              : 'utilities.checksum.compareMismatch',
                        ),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: compare
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
