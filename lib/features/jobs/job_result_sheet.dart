import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/l10n/app_localizations.dart';
import '../../core/storage/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/before_after.dart';
import '../../core/widgets/omni_components.dart';
import '../../integration/api/api_models.dart';
import '../lan_drop/lan_drop_dialog.dart';
import 'job_kind_labels.dart';
import 'job_output_actions.dart';

String _jobResultTr(BuildContext context, String key, String fallback) {
  final value = context.tr(key);
  return value == key ? fallback : value;
}

/// Ищет путь исходного файла в `input_json` задания (`source`, `path`,
/// `input`, `file`, `inputs[]`, `files[]`).
String? _sourcePathFromJob(String inputJson) {
  final trimmed = inputJson.trim();
  if (trimmed.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  for (final key in const <String>['source', 'path', 'input', 'file']) {
    final raw = decoded[key];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
  }
  for (final key in const <String>['inputs', 'files']) {
    final raw = decoded[key];
    if (raw is List) {
      for (final item in raw) {
        if (item is String && item.trim().isNotEmpty) return item.trim();
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      return raw.trim();
    }
  }
  return null;
}

const Set<String> _resultImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.bmp',
};

const Set<String> _resultTextExtensions = <String>{
  '.txt',
  '.md',
  '.csv',
  '.tsv',
  '.json',
  '.xml',
  '.yaml',
  '.yml',
  '.log',
  '.html',
  '.htm',
  '.ini',
  '.toml',
  '.tex',
  '.srt',
  '.vtt',
};

const Set<String> _resultArchiveExtensions = <String>{
  '.zip',
  '.7z',
  '.rar',
  '.tar',
  '.gz',
  '.tgz',
  '.bz2',
  '.xz',
  '.zst',
};

enum _ResultOutputKind { image, text, pdf, archive, generic }

_ResultOutputKind _kindForPath(String path) {
  final extension = p.extension(path).toLowerCase();
  if (_resultImageExtensions.contains(extension)) {
    return _ResultOutputKind.image;
  }
  if (_resultTextExtensions.contains(extension)) {
    return _ResultOutputKind.text;
  }
  if (extension == '.pdf') {
    return _ResultOutputKind.pdf;
  }
  if (_resultArchiveExtensions.contains(extension)) {
    return _ResultOutputKind.archive;
  }
  return _ResultOutputKind.generic;
}

/// Открывает лист результата задания: предпросмотр выходных файлов и
/// действия «Открыть», «Показать в папке», «Копировать путь»,
/// «Копировать текст» (для текста) и LAN Drop.
///
/// [openFile] и [revealFile] можно подменить в тестах, чтобы не запускать
/// внешние приложения.
Future<void> showJobResultSheet(
  BuildContext context,
  Job job, {
  Future<void> Function(String path)? openFile,
  Future<void> Function(String path)? revealFile,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => JobResultSheet(
      job: job,
      openFile: openFile ?? openJobOutputFile,
      revealFile: revealFile ?? revealJobOutput,
    ),
  );
}

/// Содержимое листа результата задания.
class JobResultSheet extends StatefulWidget {
  const JobResultSheet({
    super.key,
    required this.job,
    this.openFile = openJobOutputFile,
    this.revealFile = revealJobOutput,
  });

  final Job job;
  final Future<void> Function(String path) openFile;
  final Future<void> Function(String path) revealFile;

  @override
  State<JobResultSheet> createState() => _JobResultSheetState();
}

class _JobResultSheetState extends State<JobResultSheet> {
  static const int maxPreviewBytes = 128 * 1024;
  static const int maxCopyBytes = 5 * 1024 * 1024;

  List<String> _outputs = const <String>[];
  Map<String, Object?> _metrics = const <String, Object?>{};
  int _selectedIndex = 0;
  int _requestId = 0;
  int _sizeBytes = 0;
  _ResultOutputKind _kind = _ResultOutputKind.generic;
  bool _loading = false;
  bool _missing = false;
  bool _truncated = false;
  Object? _loadError;
  String? _text;
  String? _beforePath;
  bool _showBeforeAfter = false;

  @override
  void initState() {
    super.initState();
    _applyJob();
  }

  @override
  void didUpdateWidget(covariant JobResultSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.job.id != widget.job.id ||
        oldWidget.job.outputJson != widget.job.outputJson ||
        oldWidget.job.inputJson != widget.job.inputJson ||
        oldWidget.job.status != widget.job.status) {
      _applyJob();
    }
  }

  void _applyJob() {
    final output = parseJobOutputJson(widget.job.outputJson);
    _outputs = List<String>.unmodifiable(output.outputs);
    _metrics = Map<String, Object?>.unmodifiable(output.metrics);
    _selectedIndex = 0;
    _missing = false;
    _truncated = false;
    _loadError = null;
    _text = null;
    _sizeBytes = 0;
    _beforePath = null;
    _showBeforeAfter = false;
    final requestId = ++_requestId;
    if (_outputs.isEmpty) {
      _loading = false;
      _kind = _ResultOutputKind.generic;
      return;
    }
    _loading = true;
    _kind = _kindForPath(_outputs.first);
    unawaited(_readOutput(0, requestId));
  }

  @override
  void dispose() {
    _requestId++;
    super.dispose();
  }

  String get _selectedPath => _outputs[_selectedIndex];

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _selectOutput(int index) {
    if (index == _selectedIndex || index < 0 || index >= _outputs.length) {
      return;
    }
    final path = _outputs[index];
    setState(() {
      _selectedIndex = index;
      _kind = _kindForPath(path);
      _loading = true;
      _missing = false;
      _truncated = false;
      _loadError = null;
      _text = null;
      _sizeBytes = 0;
      _beforePath = null;
      _showBeforeAfter = false;
    });
    unawaited(_readOutput(index, ++_requestId));
  }

  void _retry() {
    if (_outputs.isEmpty) return;
    setState(() {
      _loading = true;
      _missing = false;
      _truncated = false;
      _loadError = null;
      _text = null;
      _sizeBytes = 0;
    });
    unawaited(_readOutput(_selectedIndex, ++_requestId));
  }

  Future<void> _readOutput(int index, int requestId) async {
    final path = _outputs[index];
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (!mounted || requestId != _requestId) return;
      if (type == FileSystemEntityType.notFound) {
        setState(() {
          _loading = false;
          _missing = true;
        });
        return;
      }
      if (type != FileSystemEntityType.file) {
        setState(() {
          _loading = false;
          _loadError = const FormatException('Результат не является файлом');
        });
        return;
      }
      final file = File(path);
      final length = await file.length();
      if (!mounted || requestId != _requestId) return;
      if (_kind == _ResultOutputKind.text) {
        final toRead = length > maxPreviewBytes ? maxPreviewBytes : length;
        final handle = await file.open();
        List<int> bytes;
        try {
          bytes = await handle.read(toRead);
        } finally {
          await handle.close();
        }
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _loading = false;
          _sizeBytes = length;
          _text = utf8.decode(bytes, allowMalformed: true);
          _truncated = length > maxPreviewBytes;
        });
        return;
      }
      final beforePath = _kind == _ResultOutputKind.image
          ? await _findBeforePath(path)
          : null;
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _sizeBytes = length;
        _beforePath = beforePath;
        _showBeforeAfter = false;
      });
    } on Object catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _loadError = error;
      });
    }
  }

  /// Возвращает существующий путь исходного изображения задания (для
  /// сравнения «До / После») или `null`.
  Future<String?> _findBeforePath(String outputPath) async {
    final sourcePath = _sourcePathFromJob(widget.job.inputJson);
    if (sourcePath == null || sourcePath == outputPath) return null;
    try {
      final type = await FileSystemEntity.type(sourcePath, followLinks: false);
      return type == FileSystemEntityType.file ? sourcePath : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _openSelected() async {
    if (_outputs.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await widget.openFile(_selectedPath);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'jobs.result.openError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _revealSelected() async {
    if (_outputs.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await widget.revealFile(_selectedPath);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'jobs.openFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyPath() async {
    if (_outputs.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: _selectedPath));
      if (!mounted) return;
      _showSnack(l10n.tr('jobs.result.pathCopied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'jobs.result.copyError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyText() async {
    if (_outputs.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      final file = File(_selectedPath);
      final length = await file.length();
      final String text;
      if (length <= maxCopyBytes) {
        text = await file.readAsString();
      } else {
        final handle = await file.open();
        List<int> bytes;
        try {
          bytes = await handle.read(maxCopyBytes);
        } finally {
          await handle.close();
        }
        text = utf8.decode(bytes, allowMalformed: true);
      }
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      _showSnack(l10n.tr('jobs.result.textCopied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'jobs.result.copyError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _sendLanDrop() async {
    final l10n = AppLocalizations.of(context);
    final files = <File>[];
    for (final path in _outputs) {
      final file = File(path);
      if (await file.exists()) files.add(file);
    }
    if (!mounted) return;
    if (files.isEmpty) {
      _showSnack(l10n.tr('lanDrop.noFiles'));
      return;
    }
    await showLanDropDialog(context, files: files);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final job = widget.job;
    final kindLabel = localizedJobKind(job.kind, l10n);
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              OmniSpace.lg,
              0,
              OmniSpace.lg,
              OmniSpace.lg,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.82,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              l10n.tr('jobs.result.title'),
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$kindLabel · ${job.id}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      StatusPill(
                        label: l10n.tr('jobs.status.${job.status}'),
                        tone: job.status == JobStatus.done
                            ? PillTone.confirmed
                            : PillTone.neutral,
                      ),
                      IconButton(
                        key: const ValueKey<String>('job-result-close'),
                        tooltip: l10n.tr('common.close'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: OmniSpace.sm),
                  Flexible(
                    child: SingleChildScrollView(
                      child: _outputs.isEmpty
                          ? EmptyHint(
                              icon: Icons.folder_off_outlined,
                              title: l10n.tr('jobs.result.noOutputs'),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                if (_outputs.length > 1) ...<Widget>[
                                  Wrap(
                                    spacing: OmniSpace.xs,
                                    runSpacing: OmniSpace.xs,
                                    children: <Widget>[
                                      for (var i = 0; i < _outputs.length; i++)
                                        ChoiceChip(
                                          key: ValueKey<String>(
                                            'job-result-output-$i',
                                          ),
                                          materialTapTargetSize:
                                              MaterialTapTargetSize.padded,
                                          label: Text(
                                            p.basename(_outputs[i]),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          selected: _selectedIndex == i,
                                          onSelected: (_) => _selectOutput(i),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: OmniSpace.sm),
                                ],
                                _buildSelectedOutput(context, l10n, theme),
                                if (_hasArchiveMetrics) ...<Widget>[
                                  const SizedBox(height: OmniSpace.md),
                                  _ArchiveMetricsCard(metrics: _metrics),
                                ],
                                const SizedBox(height: OmniSpace.md),
                                Wrap(
                                  spacing: OmniSpace.sm,
                                  runSpacing: OmniSpace.sm,
                                  children: <Widget>[
                                    FilledButton.icon(
                                      key: const ValueKey<String>(
                                        'job-result-open',
                                      ),
                                      onPressed: _missing
                                          ? null
                                          : _openSelected,
                                      icon: const Icon(Icons.open_in_new),
                                      label: Text(l10n.tr('jobs.result.open')),
                                    ),
                                    OutlinedButton.icon(
                                      key: const ValueKey<String>(
                                        'job-result-reveal',
                                      ),
                                      onPressed: _revealSelected,
                                      icon: const Icon(
                                        Icons.folder_open_outlined,
                                      ),
                                      label: Text(
                                        l10n.tr('jobs.result.reveal'),
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      key: const ValueKey<String>(
                                        'job-result-copy-path',
                                      ),
                                      onPressed: _copyPath,
                                      icon: const Icon(Icons.copy_outlined),
                                      label: Text(
                                        l10n.tr('jobs.result.copyPath'),
                                      ),
                                    ),
                                    if (_kind == _ResultOutputKind.text &&
                                        !_missing &&
                                        _text != null)
                                      OutlinedButton.icon(
                                        key: const ValueKey<String>(
                                          'job-result-copy-text',
                                        ),
                                        onPressed: _copyText,
                                        icon: const Icon(
                                          Icons.content_copy_outlined,
                                        ),
                                        label: Text(
                                          l10n.tr('jobs.result.copyText'),
                                        ),
                                      ),
                                    OutlinedButton.icon(
                                      key: const ValueKey<String>(
                                        'job-result-lan-drop',
                                      ),
                                      onPressed: _sendLanDrop,
                                      icon: const Icon(Icons.qr_code_2),
                                      label: Text(
                                        l10n.tr('lanDrop.sendAction'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool get _hasArchiveMetrics {
    if (widget.job.kind.startsWith('archive.')) return true;
    if (_kind == _ResultOutputKind.archive) return true;
    return _metrics.containsKey('entries') ||
        _metrics.containsKey('format') ||
        _metrics.containsKey('volumes');
  }

  Widget _buildSelectedOutput(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final path = _selectedPath;
    return SurfacePanel(
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconTile(
                icon: _iconForKind(_kind),
                size: 38,
                tone: IconTileTone.neutral,
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      p.basename(path),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _sizeBytes > 0
                          ? _formatBytes(_sizeBytes, l10n)
                          : l10n.tr(_kindLabelKey(_kind)),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    SelectableText(
                      path,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          _buildPreview(context, l10n, theme, path),
        ],
      ),
    );
  }

  Widget _buildPreview(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    String path,
  ) {
    if (_loading) {
      return Row(
        children: <Widget>[
          const Icon(Icons.hourglass_empty, size: 18),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: Text(l10n.tr('jobs.result.loading'))),
        ],
      );
    }
    if (_missing) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline, color: theme.colorScheme.error),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              l10n.tr(
                'jobs.result.missing',
                params: <String, String>{'name': p.basename(path)},
              ),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      );
    }
    if (_loadError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr(
              'jobs.result.loadError',
              params: <String, String>{'error': '$_loadError'},
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          TextButton.icon(
            key: const ValueKey<String>('job-result-retry'),
            onPressed: _retry,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.tr('common.retry')),
          ),
        ],
      );
    }
    switch (_kind) {
      case _ResultOutputKind.image:
        final beforePath = _beforePath;
        final hasBefore =
            beforePath != null && beforePath.isNotEmpty && beforePath != path;
        final imagePreview = ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: Image.file(
            File(path),
            key: const ValueKey<String>('job-result-image'),
            fit: BoxFit.contain,
            semanticLabel: l10n.tr(
              'jobs.result.imagePreview',
              params: <String, String>{'name': p.basename(path)},
            ),
            errorBuilder: (_, error, _) => Padding(
              padding: const EdgeInsets.all(OmniSpace.sm),
              child: Text(
                l10n.tr(
                  'jobs.result.loadError',
                  params: <String, String>{'error': '$error'},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ),
        );
        if (!hasBefore) return imagePreview;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: FilterChip(
                key: const ValueKey<String>('job-result-before-after-toggle'),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                label: Text(
                  _jobResultTr(
                    context,
                    'jobs.result.beforeAfter',
                    'До / После',
                  ),
                ),
                selected: _showBeforeAfter,
                onSelected: (selected) =>
                    setState(() => _showBeforeAfter = selected),
              ),
            ),
            const SizedBox(height: OmniSpace.xs),
            if (_showBeforeAfter)
              BeforeAfterView(
                key: const ValueKey<String>('job-result-before-after'),
                beforeImage: FileImage(File(beforePath)),
                afterImage: FileImage(File(path)),
                height: 240,
                beforeLabel: _jobResultTr(context, 'jobs.result.before', 'До'),
                afterLabel: _jobResultTr(context, 'jobs.result.after', 'После'),
              )
            else
              imagePreview,
          ],
        );
      case _ResultOutputKind.text:
        final text = _text ?? '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (_truncated) ...<Widget>[
              Text(
                l10n.tr(
                  'jobs.result.textTruncated',
                  params: <String, String>{'kb': '${maxPreviewBytes ~/ 1024}'},
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: OmniSpace.xs),
            ],
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
              ),
              padding: const EdgeInsets.all(OmniSpace.md),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  key: const ValueKey<String>('job-result-text'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
          ],
        );
      case _ResultOutputKind.pdf:
      case _ResultOutputKind.archive:
      case _ResultOutputKind.generic:
        return Row(
          key: const ValueKey<String>('job-result-file-info'),
          children: <Widget>[
            Icon(
              _iconForKind(_kind),
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Text(
                l10n.tr(_kindLabelKey(_kind)),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        );
    }
  }

  IconData _iconForKind(_ResultOutputKind kind) {
    switch (kind) {
      case _ResultOutputKind.image:
        return Icons.image_outlined;
      case _ResultOutputKind.text:
        return Icons.text_snippet_outlined;
      case _ResultOutputKind.pdf:
        return Icons.picture_as_pdf_outlined;
      case _ResultOutputKind.archive:
        return Icons.folder_zip_outlined;
      case _ResultOutputKind.generic:
        return Icons.insert_drive_file_outlined;
    }
  }

  String _kindLabelKey(_ResultOutputKind kind) {
    switch (kind) {
      case _ResultOutputKind.image:
        return 'dashboard.kind.image';
      case _ResultOutputKind.text:
        return 'dashboard.kind.text';
      case _ResultOutputKind.pdf:
        return 'dashboard.kind.pdf';
      case _ResultOutputKind.archive:
        return 'dashboard.kind.archive';
      case _ResultOutputKind.generic:
        return 'dashboard.kind.other';
    }
  }
}

class _ArchiveMetricsCard extends StatelessWidget {
  const _ArchiveMetricsCard({required this.metrics});

  final Map<String, Object?> metrics;

  String? _string(String key) {
    final raw = metrics[key];
    if (raw == null) return null;
    final text = '$raw'.trim();
    return text.isEmpty ? null : text;
  }

  int? _int(String key) {
    final raw = metrics[key];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse('${raw ?? ''}');
  }

  bool _bool(String key) {
    final raw = metrics[key];
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final text = '${raw ?? ''}'.trim().toLowerCase();
    return text == 'true' || text == '1';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final format = _string('format');
    final entries = _int('entries');
    final volumes = _int('volumes');
    final encrypted = _bool('encrypted');
    final encryptHeaders = _bool('encrypt_headers');
    return SurfacePanel(
      key: const ValueKey<String>('job-result-archive'),
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr('jobs.result.archive.title'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: OmniSpace.xs),
          Wrap(
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: <Widget>[
              if (format != null)
                StatusPill(
                  label: l10n.tr(
                    'jobs.result.archive.format',
                    params: <String, String>{'format': format},
                  ),
                ),
              if (entries != null)
                StatusPill(
                  label: l10n.tr(
                    'jobs.result.archive.entries',
                    params: <String, String>{'count': '$entries'},
                  ),
                ),
              if (volumes != null && volumes > 1)
                StatusPill(
                  label: l10n.tr(
                    'jobs.result.archive.volumes',
                    params: <String, String>{'count': '$volumes'},
                  ),
                ),
              if (encrypted)
                StatusPill(
                  label: l10n.tr('jobs.result.archive.encrypted'),
                  tone: PillTone.signal,
                ),
              if (encryptHeaders)
                StatusPill(
                  label: l10n.tr('jobs.result.archive.encryptedHeaders'),
                  tone: PillTone.signal,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String _formatBytes(int bytes, AppLocalizations l10n) {
  if (bytes < 1024) {
    return '$bytes ${l10n.tr('common.unit.bytes')}';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} '
        '${l10n.tr('common.unit.kb')}';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} '
        '${l10n.tr('common.unit.mb')}';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} '
      '${l10n.tr('common.unit.gb')}';
}
