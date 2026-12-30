import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/content/donor_content.dart';
import '../../core/content/fileconverter_presets.dart';
import '../../core/content/format_catalog.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../archive_tools/archive_tools_screen.dart';
import '../convert/document_tools_screen.dart';
import '../image_tools/image_tools_screen.dart';
import '../media_tools/media_tools_screen.dart';
import '../ocr/ocr_tools_screen.dart';
import '../pdf_tools/pdf_tools_screen.dart';
import '../preview/safe_preview_screen.dart';
import '../shell/command_palette.dart';
import '../shell/shell_tab_provider.dart';
import '../tools/format_catalog_sheet.dart';
import '../tools/tool_catalog.dart';
import '../tools/tools_home_screen.dart';
import 'import_queue_controller.dart';

/// Каталог быстрых пресетов File Converter, загружаемый из ассетов.
///
/// В тестах переопределяется готовым списком (ассеты могут быть отключены
/// флагом `--no-test-assets`).
final fileConverterPresetsProvider = FutureProvider<List<FileConverterPreset>>((
  ref,
) async {
  return FileConverterPresetCatalog.loadFromAssets();
});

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

/// Рабочая область: приём файлов (drag-and-drop, выбор, Share Intent),
/// очередь импорта, быстрые пресеты, подборки, советы и справочник форматов.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  bool _dragging = false;
  int _tipIndex = 0;
  String? _applyingPresetId;

  bool get _supportsDesktopDrop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  String get _languageCode =>
      donorLanguage(Localizations.maybeLocaleOf(context)?.languageCode ?? 'ru');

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

  Future<void> _applyPreset(FileConverterPreset preset) async {
    if (_applyingPresetId != null) return;
    final l10n = AppLocalizations.of(context);
    final lang = _languageCode;
    final items = ref.read(importQueueProvider);
    final matching = <ImportItem>[];
    var skipped = 0;
    for (final item in items) {
      if (!item.isDirectory &&
          preset.acceptsExtension(p.extension(item.path))) {
        matching.add(item);
      } else {
        skipped++;
      }
    }
    final messenger = ScaffoldMessenger.of(context);
    if (matching.isEmpty) {
      final extensions = preset.inputExtensions
          .map((extension) => '.$extension')
          .join(', ');
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'dashboard.presets.noFiles',
                params: <String, String>{
                  'title': preset.title(lang),
                  'extensions': extensions,
                },
              ),
            ),
          ),
        );
      return;
    }
    setState(() => _applyingPresetId = preset.id);
    var placed = 0;
    var failed = 0;
    try {
      final queue = await ref.read(jobQueueProvider.future);
      for (final item in matching) {
        final input = <String, Object?>{
          'source': item.path,
          'targetFormat': preset.targetFormat,
          for (final entry in preset.jobInput.entries)
            if (entry.key != 'targetFormat') entry.key: entry.value,
        };
        try {
          await queue.enqueue(JobRequest(kind: 'convert.file', input: input));
          placed++;
        } on Object catch (error) {
          failed++;
          AppLogger.warn(
            'dashboard',
            'Не удалось поставить пресет «${preset.id}» для ${item.name}: '
                '$error',
          );
        }
      }
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'dashboard.presets.applied',
                params: <String, String>{
                  'placed': '$placed',
                  'skipped': '${skipped + failed}',
                },
              ),
            ),
          ),
        );
    } on Object catch (error) {
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'dashboard.presets.error',
                params: <String, String>{'error': '$error'},
              ),
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _applyingPresetId = null);
    }
  }

  void _nextTip() {
    if (kDonorTips.isEmpty) return;
    setState(() => _tipIndex = (_tipIndex + 1) % kDonorTips.length);
  }

  void _openAllTools() {
    ref.read(selectedTabProvider.notifier).select(1);
  }

  void _openCollection(ToolCollection collection) {
    final lang = _languageCode;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (routeContext) => Scaffold(
          appBar: AppBar(
            leading: const BackButton(),
            title: Text(collection.title(lang)),
          ),
          body: ToolsHomeScreen(initialCollectionId: collection.id),
        ),
      ),
    );
  }

  void _openTool(ToolEntry tool) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: tool.builder));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final items = ref.watch(importQueueProvider);
    final presetsAsync = ref.watch(fileConverterPresetsProvider);
    final lang = _languageCode;
    final tip = kDonorTips.isEmpty
        ? null
        : kDonorTips[_tipIndex % kDonorTips.length];
    final dropArea = _DropArea(
      dragging: _dragging,
      onTap: _pickFiles,
      title: l10n.tr(
        _dragging ? 'dashboard.dropActive' : 'dashboard.dropTitle',
      ),
      subtitle: l10n.tr('dashboard.dropSubtitle'),
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xl - 4,
        OmniSpace.xl - 4,
        OmniSpace.xl - 4,
        OmniSpace.xxl,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: OmniSpace.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _DashboardHero(
                supportsFolder: _supportsDesktopDrop,
                onAddFiles: _pickFiles,
                onPickFolder: _pickFolder,
                onOpenPalette: () => showCommandPalette(context, ref),
              ),
              const SizedBox(height: OmniSpace.lg),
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
              const SizedBox(height: OmniSpace.lg),
              _QueuePanel(
                items: items,
                onClear: () => ref.read(importQueueProvider.notifier).clear(),
                onOpenAction: (action) =>
                    Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: action.builder)),
                onRemove: (index) =>
                    ref.read(importQueueProvider.notifier).removeAt(index),
              ),
              const SizedBox(height: OmniSpace.lg),
              _PresetsPanel(
                presetsAsync: presetsAsync,
                lang: lang,
                applyingId: _applyingPresetId,
                onApply: _applyPreset,
                onRetry: () => ref.invalidate(fileConverterPresetsProvider),
              ),
              const SizedBox(height: OmniSpace.lg),
              _CollectionsPanel(lang: lang, onOpenCollection: _openCollection),
              if (tip != null) ...<Widget>[
                const SizedBox(height: OmniSpace.lg),
                _TipPanel(tip: tip, lang: lang, onNext: _nextTip),
              ],
              const SizedBox(height: OmniSpace.lg),
              _QuickToolsPanel(onOpenAll: _openAllTools, onOpenTool: _openTool),
              const SizedBox(height: OmniSpace.lg),
              const _HowToPanel(),
              const SizedBox(height: OmniSpace.lg),
              _FormatsPanel(lang: lang),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardHero extends StatelessWidget {
  const _DashboardHero({
    required this.supportsFolder,
    required this.onAddFiles,
    required this.onPickFolder,
    required this.onOpenPalette,
  });

  final bool supportsFolder;
  final VoidCallback onAddFiles;
  final VoidCallback onPickFolder;
  final VoidCallback onOpenPalette;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.omniTokens;
    final l10n = context;
    return Container(
      key: const ValueKey<String>('dashboard-hero'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: <Color>[tokens.heroGradientStart, tokens.heroGradientEnd],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
      ),
      padding: const EdgeInsets.all(OmniSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr('dashboard.title'),
            style: theme.textTheme.headlineMedium?.copyWith(
              color: Colors.white,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            l10n.tr('app.tagline'),
            style: theme.textTheme.bodyLarge?.copyWith(
              color: Colors.white.withValues(alpha: 0.86),
            ),
          ),
          const SizedBox(height: OmniSpace.xl),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              FilledButton.icon(
                key: const ValueKey<String>('dashboard-hero-add-files'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: tokens.heroGradientStart,
                ),
                onPressed: onAddFiles,
                icon: const Icon(Icons.add),
                label: Text(l10n.tr('dashboard.hero.addFiles')),
              ),
              if (supportsFolder)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                  onPressed: onPickFolder,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(l10n.tr('dashboard.chooseFolder')),
                ),
              OutlinedButton.icon(
                key: const ValueKey<String>('dashboard-open-palette'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45)),
                ),
                onPressed: onOpenPalette,
                icon: const Icon(Icons.search),
                label: Text(l10n.tr('shell.commandPalette')),
              ),
            ],
          ),
        ],
      ),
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
    final scheme = theme.colorScheme;
    final tokens = context.omniTokens;
    return Semantics(
      button: true,
      label: title,
      child: Material(
        color: dragging
            ? scheme.primaryContainer.withValues(alpha: 0.6)
            : scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusLg),
          side: BorderSide(
            color: dragging ? tokens.signal : scheme.outlineVariant,
            width: dragging ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.xl,
              vertical: OmniSpace.xl,
            ),
            child: Column(
              children: <Widget>[
                IconTile(
                  icon: dragging
                      ? Icons.file_download_outlined
                      : Icons.upload_file_outlined,
                  size: 52,
                  tone: dragging ? IconTileTone.signal : IconTileTone.primary,
                ),
                const SizedBox(height: OmniSpace.md),
                Text(
                  title,
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QueuePanel extends StatelessWidget {
  const _QueuePanel({
    required this.items,
    required this.onClear,
    required this.onOpenAction,
    required this.onRemove,
  });

  final List<ImportItem> items;
  final VoidCallback onClear;
  final ValueChanged<_ImportAction> onOpenAction;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: SectionTitle(
                  icon: Icons.inbox_outlined,
                  title: l10n.tr('dashboard.queueTitle'),
                  subtitle: l10n.tr(
                    'dashboard.queueCount',
                    params: <String, String>{'count': '${items.length}'},
                  ),
                ),
              ),
              const SizedBox(width: OmniSpace.sm),
              TextButton.icon(
                key: const ValueKey<String>('dashboard-clear-list'),
                onPressed: items.isEmpty ? null : onClear,
                icon: const Icon(Icons.clear_all),
                label: Text(l10n.tr('dashboard.clearList')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          const Divider(height: 1),
          if (items.isEmpty)
            EmptyHint(
              icon: Icons.inbox_outlined,
              title: l10n.tr('dashboard.queueEmpty'),
              message: l10n.tr('dashboard.queueEmptyHint'),
            )
          else
            Column(
              children: <Widget>[
                for (var i = 0; i < items.length; i++) ...<Widget>[
                  _ImportTile(
                    item: items[i],
                    actions: _actionsForItem(items[i]),
                    onOpenAction: onOpenAction,
                    onRemove: () => onRemove(i),
                  ),
                  if (i < items.length - 1) const Divider(height: 1),
                ],
              ],
            ),
        ],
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
    final theme = Theme.of(context);
    final size = _formatSize(item.sizeBytes);
    final kind = context.tr(item.kindKey);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
      child: Row(
        children: <Widget>[
          IconTile(
            icon: _iconFor(item.kindKey),
            size: 38,
            tone: IconTileTone.neutral,
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  size.isEmpty ? kind : '$kind · $size',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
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

class _PresetsPanel extends StatelessWidget {
  const _PresetsPanel({
    required this.presetsAsync,
    required this.lang,
    required this.applyingId,
    required this.onApply,
    required this.onRetry,
  });

  final AsyncValue<List<FileConverterPreset>> presetsAsync;
  final String lang;
  final String? applyingId;
  final ValueChanged<FileConverterPreset> onApply;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.bolt_outlined,
            title: l10n.tr('dashboard.presets.title'),
            subtitle: l10n.tr('dashboard.presets.subtitle'),
          ),
          const SizedBox(height: OmniSpace.md),
          presetsAsync.when(
            skipLoadingOnRefresh: true,
            loading: () => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('common.loading'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: OmniSpace.sm),
                Row(
                  children: <Widget>[
                    for (var i = 0; i < 2; i++) ...<Widget>[
                      if (i > 0) const SizedBox(width: OmniSpace.md),
                      Expanded(child: _SkeletonBox(height: 88)),
                    ],
                  ],
                ),
              ],
            ),
            error: (error, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr(
                    'dashboard.presets.loadError',
                    params: <String, String>{'error': '$error'},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
                const SizedBox(height: OmniSpace.sm),
                OutlinedButton.icon(
                  key: const ValueKey<String>('dashboard-presets-retry'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: Text(l10n.tr('common.retry')),
                ),
              ],
            ),
            data: (presets) {
              if (presets.isEmpty) {
                return EmptyHint(
                  icon: Icons.bolt_outlined,
                  title: l10n.tr('dashboard.presets.empty'),
                );
              }
              return SizedBox(
                height: 200,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: presets.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(width: OmniSpace.md),
                  itemBuilder: (context, index) {
                    final preset = presets[index];
                    return SizedBox(
                      width: 344,
                      child: _PresetCard(
                        preset: preset,
                        lang: lang,
                        busy: applyingId != null,
                        applying: applyingId == preset.id,
                        onApply: () => onApply(preset),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PresetCard extends StatelessWidget {
  const _PresetCard({
    required this.preset,
    required this.lang,
    required this.busy,
    required this.applying,
    required this.onApply,
  });

  final FileConverterPreset preset;
  final String lang;
  final bool busy;
  final bool applying;
  final VoidCallback onApply;

  IconData _targetIcon(String target) {
    switch (target) {
      case 'mp4':
        return Icons.movie_outlined;
      case 'mp3':
        return Icons.audiotrack_outlined;
      case 'wav':
        return Icons.graphic_eq_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconTile(
                icon: _targetIcon(preset.targetFormat),
                size: 38,
                tone: IconTileTone.signal,
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      preset.title(lang),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      preset.description(lang),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              StatusPill(
                label: '.${preset.targetFormat}',
                tone: PillTone.signal,
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: FilledButton.tonalIcon(
                  key: ValueKey<String>('dashboard-preset-apply-${preset.id}'),
                  onPressed: busy ? null : onApply,
                  icon: Icon(
                    applying
                        ? Icons.hourglass_top_outlined
                        : Icons.playlist_add_check,
                    size: 18,
                  ),
                  label: Text(
                    l10n.tr('dashboard.presets.apply'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CollectionsPanel extends StatelessWidget {
  const _CollectionsPanel({required this.lang, required this.onOpenCollection});

  final String lang;
  final ValueChanged<ToolCollection> onOpenCollection;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.collections_bookmark_outlined,
            title: l10n.tr('dashboard.collections.title'),
            subtitle: l10n.tr('dashboard.collections.subtitle'),
          ),
          const SizedBox(height: OmniSpace.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final columns = width >= 900
                  ? 3
                  : width >= 560
                  ? 2
                  : 1;
              const spacing = OmniSpace.md;
              final cardWidth = (width - spacing * (columns - 1)) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: <Widget>[
                  for (final collection in kToolCollections)
                    SizedBox(
                      width: cardWidth > 0 ? cardWidth : width,
                      child: _CollectionCard(
                        collection: collection,
                        lang: lang,
                        onTap: () => onOpenCollection(collection),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.collection,
    required this.lang,
    required this.onTap,
  });

  final ToolCollection collection;
  final String lang;
  final VoidCallback onTap;

  IconData get _icon {
    switch (collection.id) {
      case 'pdf-suite':
        return Icons.picture_as_pdf_outlined;
      case 'scan-ocr':
        return Icons.document_scanner_outlined;
      case 'media-images':
        return Icons.photo_library_outlined;
      case 'convert-archive':
        return Icons.folder_zip_outlined;
      case 'utilities':
        return Icons.build_circle_outlined;
      default:
        return Icons.collections_bookmark_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final count = collection.toolIds
        .where((id) => ToolCatalog.byId(id) != null)
        .length;
    return SurfacePanel(
      key: ValueKey<String>('dashboard-collection-${collection.id}'),
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      onTap: onTap,
      semanticLabel: collection.title(lang),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          IconTile(icon: _icon, size: 40),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  collection.title(lang),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  collection.description(lang),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: OmniSpace.sm),
                StatusPill(
                  label: l10n.tr(
                    'tools.collection.count',
                    params: <String, String>{'count': '$count'},
                  ),
                  tone: PillTone.primary,
                ),
              ],
            ),
          ),
          const SizedBox(width: OmniSpace.xs),
          Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
        ],
      ),
    );
  }
}

class _TipPanel extends StatelessWidget {
  const _TipPanel({
    required this.tip,
    required this.lang,
    required this.onNext,
  });

  final DonorTip tip;
  final String lang;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      tone: SurfaceTone.subtle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.lightbulb_outline,
            title: l10n.tr('dashboard.tips.title'),
            trailing: TextButton.icon(
              key: const ValueKey<String>('dashboard-tip-next'),
              onPressed: onNext,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(l10n.tr('dashboard.tips.next')),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(tip.title(lang), style: theme.textTheme.titleSmall),
          const SizedBox(height: OmniSpace.xs),
          Text(tip.body(lang), style: theme.textTheme.bodyMedium),
          const SizedBox(height: OmniSpace.sm),
          Text(
            l10n.tr(
              'common.source',
              params: <String, String>{'source': tip.source},
            ),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickToolsPanel extends StatelessWidget {
  const _QuickToolsPanel({required this.onOpenAll, required this.onOpenTool});

  final VoidCallback onOpenAll;
  final ValueChanged<ToolEntry> onOpenTool;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final quickTools = ToolCatalog.entries.take(6).toList(growable: false);
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.bolt_outlined,
            title: l10n.tr('dashboard.quickTools.title'),
            trailing: TextButton(
              key: const ValueKey<String>('dashboard-open-tools'),
              onPressed: onOpenAll,
              child: Text(l10n.tr('tools.all.title')),
            ),
          ),
          const SizedBox(height: OmniSpace.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final columns = width >= 900
                  ? 3
                  : width >= 520
                  ? 2
                  : 1;
              const spacing = OmniSpace.md;
              final tileWidth = (width - spacing * (columns - 1)) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: <Widget>[
                  for (final tool in quickTools)
                    SizedBox(
                      width: tileWidth > 0 ? tileWidth : width,
                      child: ActionTile(
                        key: ValueKey<String>('dashboard-quick-${tool.id}'),
                        icon: tool.icon,
                        title: l10n.tr(tool.titleKey),
                        subtitle: l10n.tr(
                          'tools.category.${tool.category.name}',
                        ),
                        onTap: () => onOpenTool(tool),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _HowToPanel extends StatelessWidget {
  const _HowToPanel();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final steps = <String>[
      l10n.tr('dashboard.howto.step1'),
      l10n.tr('dashboard.howto.step2'),
      l10n.tr('dashboard.howto.step3'),
    ];
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.route_outlined,
            title: l10n.tr('dashboard.howto.title'),
          ),
          const SizedBox(height: OmniSpace.md),
          for (final step in steps)
            Padding(
              padding: const EdgeInsets.only(bottom: OmniSpace.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Icon(
                      Icons.subdirectory_arrow_right,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: Text(
                      step,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
      ),
    );
  }
}

class _FormatsPanel extends StatelessWidget {
  const _FormatsPanel({required this.lang});

  final String lang;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.category_outlined,
            title: l10n.tr('dashboard.formats.title'),
            subtitle: l10n.tr('dashboard.formats.cardSubtitle'),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            l10n.tr(
              'dashboard.formats.summary',
              params: <String, String>{
                'families': '${kFormatFamilies.length}',
                'extensions': '${allCatalogFormatExtensions().length}',
              },
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: <Widget>[
              for (final family in kFormatFamilies)
                StatusPill(label: family.title(lang)),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          OutlinedButton.icon(
            key: const ValueKey<String>('dashboard-open-formats'),
            onPressed: () => showFormatCatalogSheet(context),
            icon: const Icon(Icons.menu_book_outlined),
            label: Text(l10n.tr('dashboard.formats.open')),
          ),
        ],
      ),
    );
  }
}
