import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/l10n/app_localizations.dart';
import '../archive_tools/archive_tools_screen.dart';
import '../convert/document_tools_screen.dart';
import '../image_tools/image_tools_screen.dart';
import '../media_tools/media_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../pdf_tools/pdf_tools_screen.dart';
import '../preview/safe_preview_screen.dart';
import '../shell/command_palette.dart';
import 'import_queue_controller.dart';

class _ImportAction {
  const _ImportAction({
    required this.id,
    required this.icon,
    required this.titleKey,
    required this.builder,
  });

  final String id;
  final IconData icon;
  final String titleKey;
  final WidgetBuilder builder;
}

const Set<String> _previewableExtensions = <String>{
  '.pdf',
  '.docx',
  '.eml',
  '.msg',
};

List<_ImportAction> _actionsForItem(ImportItem item) {
  final path = item.path;
  final actions = <_ImportAction>[];
  void add(String id, IconData icon, String titleKey, WidgetBuilder builder) {
    actions.add(
      _ImportAction(id: id, icon: icon, titleKey: titleKey, builder: builder),
    );
  }

  if (item.isDirectory) {
    add(
      'archives',
      Icons.folder_zip_outlined,
      'tools.archives.title',
      (_) => ArchiveToolsScreen(initialFiles: <String>[path]),
    );
    return actions;
  }
  switch (item.kindKey) {
    case 'dashboard.kind.image':
      add(
        'images',
        Icons.image_outlined,
        'tools.images.title',
        (_) => ImageToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'ocr',
        Icons.text_snippet_outlined,
        'tools.ocr.title',
        (_) => OcrToolsScreen(initialFiles: <String>[path]),
      );
    case 'dashboard.kind.pdf':
      add(
        'pdf',
        Icons.picture_as_pdf_outlined,
        'tools.pdf.title',
        (_) => PdfToolsScreen(initialFiles: <String>[path]),
      );
      add(
        'ocr',
        Icons.text_snippet_outlined,
        'tools.ocr.title',
        (_) => OcrToolsScreen(initialFiles: <String>[path]),
      );
    case 'dashboard.kind.media':
    case 'dashboard.kind.audio':
      add(
        'media',
        Icons.perm_media_outlined,
        'tools.media.title',
        (_) => MediaToolsScreen(initialFiles: <String>[path]),
      );
    case 'dashboard.kind.archive':
      add(
        'archives',
        Icons.folder_zip_outlined,
        'tools.archives.title',
        (_) => ArchiveToolsScreen(initialFiles: <String>[path]),
      );
    default:
      add(
        'documents',
        Icons.description_outlined,
        'tools.documents.title',
        (_) => DocumentToolsScreen(initialFiles: <String>[path]),
      );
  }
  if (_previewableExtensions.contains(p.extension(path).toLowerCase())) {
    add(
      'preview',
      Icons.verified_user_outlined,
      'tools.preview.title',
      (_) => SafePreviewScreen(initialFile: path),
    );
  }
  return actions;
}

/// Рабочая область: приём файлов (drag-and-drop, выбор, Share Intent) и
/// список подготовленных к обработке элементов.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  bool _dragging = false;

  bool get _supportsDesktopDrop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  Future<void> _addPaths(Iterable<String> paths) async {
    if (paths.isEmpty) return;
    final added = await ref.read(importQueueProvider.notifier).addPaths(paths);
    if (!mounted) return;
    if (added > 0) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'dashboard.addedFiles',
              params: <String, String>{'count': '$added'},
            ),
          ),
        ),
      );
    }
  }

  Future<void> _pickFiles() async {
    try {
      final selected = await FilePicker.pickFiles(
        dialogTitle: context.tr('dashboard.chooseFiles'),
      );
      final paths = selected
          .map((file) => file.path)
          .whereType<String>()
          .toList(growable: false);
      await _addPaths(paths);
    } on Object catch (error) {
      _showPickerError(error);
    }
  }

  Future<void> _pickFolder() async {
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: context.tr('dashboard.chooseFolder'),
      );
      if (uri == null) return;
      if (uri.scheme == 'file') {
        await _addPaths(<String>[uri.toFilePath()]);
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('dashboard.folderUnsupported'))),
        );
      }
    } on Object catch (error) {
      _showPickerError(error);
    }
  }

  void _showPickerError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tr(
            'dashboard.pickerError',
            params: <String, String>{'error': '$error'},
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final items = ref.watch(importQueueProvider);

    final dropArea = _DropArea(
      dragging: _dragging,
      onTap: _pickFiles,
      title: l10n.tr(
        _dragging ? 'dashboard.dropActive' : 'dashboard.dropTitle',
      ),
      subtitle: l10n.tr('dashboard.dropSubtitle'),
    );

    return ListView(
      padding: const EdgeInsets.all(20),
      children: <Widget>[
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 12,
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('dashboard.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.tr('app.tagline'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (_supportsDesktopDrop)
                  OutlinedButton.icon(
                    onPressed: _pickFolder,
                    icon: const Icon(Icons.folder_open_outlined),
                    label: Text(l10n.tr('dashboard.chooseFolder')),
                  ),
                FilledButton.icon(
                  onPressed: _pickFiles,
                  icon: const Icon(Icons.note_add_outlined),
                  label: Text(l10n.tr('dashboard.chooseFiles')),
                ),
                IconButton.outlined(
                  key: const ValueKey<String>('dashboard-open-palette'),
                  tooltip: l10n.tr('shell.commandPalette'),
                  onPressed: () => showCommandPalette(context, ref),
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_supportsDesktopDrop)
          DropTarget(
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (detail) async {
              setState(() => _dragging = false);
              await _addPaths(detail.files.map((file) => file.path));
            },
            child: dropArea,
          )
        else
          dropArea,
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            l10n.tr('dashboard.queueTitle'),
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.tr(
                              'dashboard.queueCount',
                              params: <String, String>{
                                'count': '${items.length}',
                              },
                            ),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: items.isEmpty
                          ? null
                          : () =>
                                ref.read(importQueueProvider.notifier).clear(),
                      icon: const Icon(Icons.clear_all),
                      label: Text(l10n.tr('dashboard.clearList')),
                    ),
                  ],
                ),
                const Divider(height: 20),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        l10n.tr('dashboard.queueEmpty'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                else
                  Column(
                    children: <Widget>[
                      for (var i = 0; i < items.length; i++)
                        _ImportTile(
                          item: items[i],
                          actions: _actionsForItem(items[i]),
                          onOpenAction: (action) => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: action.builder),
                          ),
                          onRemove: () => ref
                              .read(importQueueProvider.notifier)
                              .removeAt(i),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.lightbulb_outline,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      l10n.tr('dashboard.howto.title'),
                      style: theme.textTheme.titleSmall,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  l10n.tr('dashboard.howto.step1'),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('dashboard.howto.step2'),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('dashboard.howto.step3'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DropArea extends StatelessWidget {
  const _DropArea({
    required this.dragging,
    required this.onTap,
    required this.title,
    required this.subtitle,
  });

  final bool dragging;
  final VoidCallback onTap;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderColor = dragging
        ? theme.colorScheme.primary
        : theme.colorScheme.outlineVariant;
    return Material(
      color: dragging
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
          : theme.colorScheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borderColor, width: dragging ? 2 : 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
          child: Column(
            children: <Widget>[
              Icon(
                dragging
                    ? Icons.file_download_outlined
                    : Icons.cloud_upload_outlined,
                size: 44,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportTile extends StatelessWidget {
  const _ImportTile({
    required this.item,
    required this.actions,
    required this.onOpenAction,
    required this.onRemove,
  });

  final ImportItem item;
  final List<_ImportAction> actions;
  final ValueChanged<_ImportAction> onOpenAction;
  final VoidCallback onRemove;

  IconData _iconFor(String kindKey) {
    switch (kindKey) {
      case 'dashboard.kind.image':
        return Icons.image_outlined;
      case 'dashboard.kind.pdf':
        return Icons.picture_as_pdf_outlined;
      case 'dashboard.kind.document':
        return Icons.description_outlined;
      case 'dashboard.kind.archive':
        return Icons.folder_zip_outlined;
      case 'dashboard.kind.media':
        return Icons.movie_outlined;
      case 'dashboard.kind.audio':
        return Icons.audiotrack_outlined;
      case 'dashboard.kind.text':
        return Icons.text_snippet_outlined;
      case 'dashboard.kind.folder':
        return Icons.folder_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
  }

  @override
  Widget build(BuildContext context) {
    final size = _formatSize(item.sizeBytes);
    final kind = context.tr(item.kindKey);
    return ListTile(
      leading: Icon(_iconFor(item.kindKey)),
      title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        size.isEmpty ? kind : '$kind · $size',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          PopupMenuButton<_ImportAction>(
            key: ValueKey<String>('dashboard-action-${item.name}'),
            tooltip: context.tr('dashboard.actions'),
            icon: const Icon(Icons.open_in_new),
            onSelected: onOpenAction,
            itemBuilder: (menuContext) => <PopupMenuEntry<_ImportAction>>[
              for (final action in actions)
                PopupMenuItem<_ImportAction>(
                  value: action,
                  child: Row(
                    children: <Widget>[
                      Icon(action.icon, size: 18),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          context.tr(
                            'dashboard.openIn',
                            params: <String, String>{
                              'tool': context.tr(action.titleKey),
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          IconButton(
            tooltip: context.tr('dashboard.removeItem'),
            onPressed: onRemove,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}
