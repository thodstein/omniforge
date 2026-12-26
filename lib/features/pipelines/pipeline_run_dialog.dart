import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';

/// Диалог запуска пайплайна: список входных файлов, каталог результатов и
/// постановка задания `pipeline.run` в общую очередь.
///
/// Возвращает идентификатор созданного задания или `null`, если пользователь
/// закрыл диалог без запуска.
Future<String?> showPipelineRunDialog(
  BuildContext context, {
  required String pipelineId,
  required String pipelineName,
  List<String> initialFiles = const <String>[],
  String? initialOutputDir,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => PipelineRunDialog(
      pipelineId: pipelineId,
      pipelineName: pipelineName,
      initialFiles: initialFiles,
      initialOutputDir: initialOutputDir,
    ),
  );
}

/// Диалог запуска пайплайна (публичный для тестов и повторного использования).
class PipelineRunDialog extends ConsumerStatefulWidget {
  const PipelineRunDialog({
    super.key,
    required this.pipelineId,
    required this.pipelineName,
    this.initialFiles = const <String>[],
    this.initialOutputDir,
  });

  final String pipelineId;
  final String pipelineName;
  final List<String> initialFiles;
  final String? initialOutputDir;

  @override
  ConsumerState<PipelineRunDialog> createState() => _PipelineRunDialogState();
}

class _PipelineRunDialogState extends ConsumerState<PipelineRunDialog> {
  final List<String> _files = <String>[];
  final Set<String> _fileKeys = <String>{};
  late final TextEditingController _outputDirController;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _outputDirController = TextEditingController(
      text: widget.initialOutputDir ?? '',
    );
    _appendPaths(widget.initialFiles);
  }

  @override
  void dispose() {
    _outputDirController.dispose();
    super.dispose();
  }

  String _keyFor(String path) {
    final normalized = p.normalize(p.absolute(path.trim()));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  void _appendPaths(Iterable<String> paths) {
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (_fileKeys.add(_keyFor(path))) _files.add(path);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addFiles() async {
    final l10n = AppLocalizations.of(context);
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: l10n.tr('pipelines.run.addFiles'),
      );
      if (!mounted) return;
      final paths = selected
          .map((file) => file.path?.trim() ?? '')
          .where((path) => path.isNotEmpty)
          .toList(growable: false);
      if (paths.isEmpty) return;
      setState(() => _appendPaths(paths));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'pipelines.run.pickFilesError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _pickOutputDir() async {
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: l10n.tr('pipelines.run.chooseDir'),
      );
      if (!mounted || uri == null) return;
      if (uri.scheme != 'file') {
        _showSnack(l10n.tr('pipelines.run.dirSchemeError'));
        return;
      }
      setState(() => _outputDirController.text = uri.toFilePath());
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'pipelines.run.pickDirError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    if (_files.isEmpty) {
      _showSnack(l10n.tr('pipelines.run.needFiles'));
      return;
    }
    final outputDir = _outputDirController.text.trim();
    if (outputDir.isEmpty) {
      _showSnack(l10n.tr('pipelines.run.needOutputDir'));
      return;
    }
    setState(() => _busy = true);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      final jobId = await queue.enqueue(
        JobRequest(
          kind: 'pipeline.run',
          pipelineId: widget.pipelineId,
          input: <String, Object?>{
            'pipelineId': widget.pipelineId,
            'inputs': List<String>.of(_files),
            'outputDir': outputDir,
          },
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(jobId);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'pipelines.run.enqueueError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.tr('pipelines.run.title')),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(widget.pipelineName, style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                widget.pipelineId,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      l10n.tr(
                        'pipelines.run.filesCount',
                        params: <String, String>{'count': '${_files.length}'},
                      ),
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy ? null : _addFiles,
                    icon: const Icon(Icons.add),
                    label: Text(l10n.tr('pipelines.run.addFiles')),
                  ),
                ],
              ),
              if (_files.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    l10n.tr('pipelines.run.filesEmpty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final path in _files) _fileRow(path, l10n, theme),
              const SizedBox(height: 12),
              TextField(
                controller: _outputDirController,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: l10n.tr('pipelines.run.outputDir'),
                  hintText: l10n.tr('pipelines.run.outputDirHint'),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _busy ? null : _pickOutputDir,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(l10n.tr('pipelines.run.chooseDir')),
                ),
              ),
              if (_busy)
                Row(
                  children: <Widget>[
                    const Icon(Icons.hourglass_empty, size: 18),
                    const SizedBox(width: 8),
                    Text(l10n.tr('common.loading')),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(l10n.tr('pipelines.editor.run')),
        ),
      ],
    );
  }

  Widget _fileRow(String path, AppLocalizations l10n, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.insert_drive_file_outlined,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: path,
              child: Text(
                path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
          IconButton(
            tooltip: l10n.tr('pipelines.run.removeFile'),
            icon: const Icon(Icons.close),
            onPressed: _busy
                ? null
                : () => setState(() {
                    _files.remove(path);
                    _fileKeys.remove(_keyFor(path));
                  }),
          ),
        ],
      ),
    );
  }
}
