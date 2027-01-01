import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import 'import_queue_controller.dart';

const Set<String> _imagePreviewExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.bmp',
};

const Set<String> _textPreviewExtensions = <String>{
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

/// Открывает встроенный предпросмотр файла (изображение, текст или карточка
/// сведений) без запуска внешних приложений.
Future<void> showFilePreviewDialog(
  BuildContext context,
  String path, {
  String? title,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => FilePreviewDialog(path: path, title: title),
  );
}

/// Диалог предпросмотра файла из очереди импорта.
class FilePreviewDialog extends StatefulWidget {
  const FilePreviewDialog({super.key, required this.path, this.title});

  final String path;
  final String? title;

  @override
  State<FilePreviewDialog> createState() => _FilePreviewDialogState();
}

class _FilePreviewDialogState extends State<FilePreviewDialog> {
  static const int maxPreviewBytes = 128 * 1024;

  bool _loading = true;
  bool _missing = false;
  bool _truncated = false;
  Object? _error;
  int _sizeBytes = 0;
  String? _text;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _requestId++;
    super.dispose();
  }

  Future<void> _load() async {
    final requestId = ++_requestId;
    if (mounted) {
      setState(() {
        _loading = true;
        _missing = false;
        _error = null;
        _truncated = false;
        _text = null;
      });
    }
    final path = widget.path;
    final extension = p.extension(path).toLowerCase();
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _loading = false;
          _missing = true;
        });
        return;
      }
      if (type == FileSystemEntityType.directory) {
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _loading = false;
          _sizeBytes = 0;
        });
        return;
      }
      final file = File(path);
      final length = await file.length();
      if (!mounted || requestId != _requestId) return;
      if (_textPreviewExtensions.contains(extension)) {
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
      setState(() {
        _loading = false;
        _sizeBytes = length;
      });
    } on Object catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  String _formatSize(int bytes, AppLocalizations l10n) {
    if (bytes < 1024) return '$bytes ${l10n.tr('common.unit.bytes')}';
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final extension = p.extension(widget.path).toLowerCase();
    final isImage = _imagePreviewExtensions.contains(extension);
    final title = widget.title?.trim().isNotEmpty == true
        ? widget.title!.trim()
        : p.basename(widget.path);
    final kindKey = kindKeyForPath(widget.path);
    final subtitle = _sizeBytes > 0
        ? '${l10n.tr(kindKey)} · ${_formatSize(_sizeBytes, l10n)}'
        : l10n.tr(kindKey);
    return Dialog(
      key: const ValueKey<String>('file-preview-dialog'),
      insetPadding: const EdgeInsets.all(OmniSpace.lg),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 620,
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Padding(
          padding: const EdgeInsets.all(OmniSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  IconTile(
                    icon: isImage
                        ? Icons.image_outlined
                        : _textPreviewExtensions.contains(extension)
                        ? Icons.text_snippet_outlined
                        : Icons.insert_drive_file_outlined,
                    size: 40,
                  ),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: OmniSpace.xs),
                  IconButton(
                    key: const ValueKey<String>('file-preview-close'),
                    tooltip: l10n.tr('common.close'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: OmniSpace.md),
              Flexible(child: _buildBody(context, l10n, isImage)),
              const SizedBox(height: OmniSpace.sm),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.tr('common.close')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AppLocalizations l10n, bool isImage) {
    final theme = Theme.of(context);
    if (_loading) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(Icons.hourglass_empty, size: 18),
          const SizedBox(width: OmniSpace.sm),
          Text(l10n.tr('common.loading')),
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
                'dashboard.preview.missing',
                params: <String, String>{'name': p.basename(widget.path)},
              ),
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ],
      );
    }
    if (_error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr(
              'dashboard.preview.loadError',
              params: <String, String>{'error': '$_error'},
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          TextButton.icon(
            key: const ValueKey<String>('file-preview-retry'),
            onPressed: _load,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.tr('common.retry')),
          ),
        ],
      );
    }
    if (isImage) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: Image.file(
          File(widget.path),
          key: const ValueKey<String>('file-preview-image'),
          fit: BoxFit.contain,
          errorBuilder: (_, error, _) => Padding(
            padding: const EdgeInsets.all(OmniSpace.md),
            child: Text(
              l10n.tr(
                'dashboard.preview.loadError',
                params: <String, String>{'error': '$error'},
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ),
      );
    }
    if (_text != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_truncated) ...<Widget>[
            Text(
              l10n.tr(
                'dashboard.preview.truncated',
                params: <String, String>{'kb': '${maxPreviewBytes ~/ 1024}'},
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: OmniSpace.xs),
          ],
          Flexible(
            child: Container(
              constraints: const BoxConstraints(maxHeight: 320),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
              ),
              padding: const EdgeInsets.all(OmniSpace.md),
              child: SingleChildScrollView(
                child: SelectableText(
                  _text!,
                  key: const ValueKey<String>('file-preview-text'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.insert_drive_file_outlined,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Text(
                l10n.tr('dashboard.preview.binary'),
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: OmniSpace.sm),
        SelectableText(
          widget.path,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
