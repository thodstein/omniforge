import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/content/donor_content.dart';
import '../../core/content/fileconverter_presets.dart';
import '../../core/content/format_catalog.dart';
import '../../core/content/user_presets_store.dart';
import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../integration/api/api_models.dart';
import '../jobs/job_kind_labels.dart';
import '../jobs/job_result_sheet.dart';
import '../jobs/jobs_screen.dart';
import '../shell/command_palette.dart';
import '../shell/shell_tab_provider.dart';
import '../tools/format_catalog_sheet.dart';
import '../tools/tool_catalog.dart';
import '../tools/tools_home_screen.dart';
import 'file_preview_dialog.dart';
import 'import_queue_controller.dart';
import 'queue_actions.dart';
import 'recent_files_provider.dart';

/// Каталог быстрых пресетов File Converter: встроенные ассеты и
/// пользовательские пресеты из БД (пользовательские с тем же `id` заменяют
/// встроенные).
///
/// В тестах переопределяется готовым списком (ассеты могут быть отключены
/// флагом `--no-test-assets`).
final fileConverterPresetsProvider = FutureProvider<List<FileConverterPreset>>((
  ref,
) async {
  final builtIn = await FileConverterPresetCatalog.loadFromAssets();
  List<FileConverterPreset> user = const <FileConverterPreset>[];
  try {
    user = await ref.watch(userConversionPresetsProvider.future);
  } on Object catch (error) {
    AppLogger.warn(
      'dashboard',
      'Не удалось загрузить пользовательские пресеты: $error',
    );
  }
  return mergePresets(builtIn, user);
});

/// Категории фильтра быстрых пресетов.
enum _PresetCategory { all, video, audio, image, other }

const Set<String> _videoTargets = <String>{
  'mp4',
  'mkv',
  'webm',
  'ogv',
  'avi',
  'gif',
};

const Set<String> _audioTargets = <String>{
  'mp3',
  'wav',
  'flac',
  'ogg',
  'aac',
  'm4a',
};

const Set<String> _imageTargets = <String>{
  'png',
  'jpg',
  'jpeg',
  'webp',
  'avif',
  'ico',
  'bmp',
  'tiff',
};

_PresetCategory _presetCategory(FileConverterPreset preset) {
  final target = preset.targetFormat.toLowerCase();
  if (_videoTargets.contains(target)) return _PresetCategory.video;
  if (_audioTargets.contains(target)) return _PresetCategory.audio;
  if (_imageTargets.contains(target)) return _PresetCategory.image;
  return _PresetCategory.other;
}

Map<String, int> _inputExtensionCounts(List<ImportItem> items) {
  final counts = <String, int>{};
  for (final item in items) {
    if (item.isDirectory) continue;
    final extension = p
        .extension(item.path)
        .toLowerCase()
        .replaceFirst('.', '');
    if (extension.isEmpty) continue;
    counts[extension] = (counts[extension] ?? 0) + 1;
  }
  return counts;
}

int _matchingPresetCount(
  FileConverterPreset preset,
  Map<String, int> extensionCounts,
) {
  var total = 0;
  for (final extension in preset.inputExtensions) {
    total += extensionCounts[extension.toLowerCase()] ?? 0;
  }
  return total;
}

enum _QueueMenuAction { selectAll, clearSelection, removeSelected, clearList }

/// Рабочая область: приём файлов (drag-and-drop, выбор, Share Intent),
/// очередь импорта с контекстными операциями, быстрые пресеты, недавние
/// результаты и файлы, компактные подборки/советы/форматы.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  bool _dragging = false;
  int _tipIndex = 0;
  String? _applyingPresetId;
  int _applyingDone = 0;
  int _applyingTotal = 0;
  final Set<String> _selectedPaths = <String>{};
  final TextEditingController _presetSearchController = TextEditingController();
  String _presetQuery = '';
  _PresetCategory _presetCategoryFilter = _PresetCategory.all;

  bool get _supportsDesktopDrop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  String get _languageCode =>
      donorLanguage(Localizations.maybeLocaleOf(context)?.languageCode ?? 'ru');

  @override
  void dispose() {
    _presetSearchController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addPaths(Iterable<String> paths) async {
    if (paths.isEmpty) return;
    final added = await ref.read(importQueueProvider.notifier).addPaths(paths);
    if (!mounted) return;
    if (added > 0) {
      _showSnack(
        context.tr(
          'dashboard.addedFiles',
          params: <String, String>{'count': '$added'},
        ),
      );
    }
  }

  Future<void> _addRecentFile(RecentFile file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (!mounted) return;
    if (type == FileSystemEntityType.notFound) {
      _showSnack(
        context.tr(
          'dashboard.preview.missing',
          params: <String, String>{'name': file.name},
        ),
      );
      return;
    }
    final added = await ref.read(importQueueProvider.notifier).addPaths(
      <String>[file.path],
    );
    if (!mounted) return;
    if (added > 0) {
      _showSnack(
        context.tr(
          'dashboard.addedFiles',
          params: <String, String>{'count': '$added'},
        ),
      );
    } else {
      _showSnack(context.tr('dashboard.recentFiles.alreadyQueued'));
    }
  }

  Future<void> _removeRecentFile(RecentFile file) async {
    ref.read(hiddenRecentFilesProvider.notifier).hide(file.path);
    final database = ref.read(databaseProvider).asData?.value;
    if (database == null) {
      _showSnack(context.tr('common.dbNotReady'));
      return;
    }
    try {
      await database.removeRecentFile(file.path);
      ref.invalidate(recentFilesProvider);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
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
        _showSnack(context.tr('dashboard.folderUnsupported'));
      }
    } on Object catch (error) {
      _showPickerError(error);
    }
  }

  void _showPickerError(Object error) {
    if (!mounted) return;
    _showSnack(
      context.tr(
        'dashboard.pickerError',
        params: <String, String>{'error': '$error'},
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
    if (matching.isEmpty) {
      final extensions = preset.inputExtensions
          .map((extension) => '.$extension')
          .join(', ');
      _showSnack(
        l10n.tr(
          'dashboard.presets.noFiles',
          params: <String, String>{
            'title': preset.title(lang),
            'extensions': extensions,
          },
        ),
      );
      return;
    }
    setState(() {
      _applyingPresetId = preset.id;
      _applyingDone = 0;
      _applyingTotal = matching.length;
    });
    var placed = 0;
    var failed = 0;
    try {
      final queue = await ref.read(jobQueueProvider.future);
      for (var index = 0; index < matching.length; index++) {
        final item = matching[index];
        final input = preset.effectiveJobInput(
          sourcePath: item.path,
          numberIndex: index + 1,
          numberMax: matching.length,
        );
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
        if (mounted) {
          setState(() => _applyingDone++);
        } else {
          _applyingDone++;
        }
      }
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'dashboard.presets.applied',
          params: <String, String>{
            'placed': '$placed',
            'skipped': '${skipped + failed}',
          },
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'dashboard.presets.error',
          params: <String, String>{'error': '$error'},
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _applyingPresetId = null;
          _applyingDone = 0;
          _applyingTotal = 0;
        });
      }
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

  void _openQueueAction(QueueAction action, ImportItem item) {
    if (action.isPreview) {
      unawaited(showFilePreviewDialog(context, item.path, title: item.name));
      return;
    }
    final builder = action.builder;
    if (builder == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(builder: builder));
  }

  void _toggleSelected(String path) {
    setState(() {
      if (!_selectedPaths.add(path)) _selectedPaths.remove(path);
    });
  }

  void _selectAll(List<ImportItem> items) {
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(items.map((item) => item.path));
    });
  }

  void _clearSelection() {
    if (_selectedPaths.isEmpty) return;
    setState(_selectedPaths.clear);
  }

  void _removeAt(int index) {
    final items = ref.read(importQueueProvider);
    if (index < 0 || index >= items.length) return;
    final path = items[index].path;
    ref.read(importQueueProvider.notifier).removeAt(index);
    if (_selectedPaths.remove(path)) setState(() {});
  }

  void _removeSelected(Set<String> selected) {
    if (selected.isEmpty) return;
    ref.read(importQueueProvider.notifier).removePaths(selected);
    setState(() => _selectedPaths.removeAll(selected));
  }

  void _clearQueue() {
    ref.read(importQueueProvider.notifier).clear();
    if (_selectedPaths.isNotEmpty) {
      setState(_selectedPaths.clear);
    }
  }

  Future<void> _revealResult(String path) async {
    try {
      await revealJobOutput(path);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'jobs.openFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyResultPath(String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
      if (!mounted) return;
      _showSnack(context.tr('jobs.result.pathCopied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final items = ref.watch(importQueueProvider);
    final presetsAsync = ref.watch(fileConverterPresetsProvider);
    final recentFilesAsync = ref.watch(recentFilesProvider);
    final hiddenRecentPaths = ref.watch(hiddenRecentFilesProvider);
    final recentJobsAsync = ref.watch(recentJobsProvider);
    final lang = _languageCode;
    final tip = kDonorTips.isEmpty
        ? null
        : kDonorTips[_tipIndex % kDonorTips.length];
    final queuePaths = <String>{for (final item in items) item.path};
    final selected = _selectedPaths.where(queuePaths.contains).toSet();
    final extensionCounts = _inputExtensionCounts(items);
    final dropTitle = l10n.tr(
      _dragging ? 'dashboard.dropActive' : 'dashboard.dropTitle',
    );
    final dropSubtitle = l10n.tr('dashboard.dropSubtitle');
    final dropChild = items.isEmpty
        ? _DropArea(
            dragging: _dragging,
            onTap: _pickFiles,
            title: dropTitle,
            subtitle: dropSubtitle,
          )
        : _CompactDropBar(
            dragging: _dragging,
            onTap: _pickFiles,
            title: dropTitle,
          );
    final dropZone = _supportsDesktopDrop
        ? DropTarget(
            onDragEntered: (_) {
              if (mounted) setState(() => _dragging = true);
            },
            onDragExited: (_) {
              if (mounted) setState(() => _dragging = false);
            },
            onDragDone: (detail) async {
              if (mounted) setState(() => _dragging = false);
              await _addPaths(detail.files.map((file) => file.path));
            },
            child: dropChild,
          )
        : dropChild;
    return SingleChildScrollView(
      key: const ValueKey<String>('dashboard-scroll'),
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
              _DashboardHeader(
                supportsFolder: _supportsDesktopDrop,
                onAddFiles: _pickFiles,
                onPickFolder: _pickFolder,
                onOpenPalette: () => showCommandPalette(context, ref),
                onOpenFormats: () => showFormatCatalogSheet(context),
              ),
              const SizedBox(height: OmniSpace.lg),
              dropZone,
              const SizedBox(height: OmniSpace.lg),
              _QueuePanel(
                items: items,
                selectedPaths: selected,
                onToggleSelected: _toggleSelected,
                onSelectAll: () => _selectAll(items),
                onClearSelection: _clearSelection,
                onRemoveSelected: () => _removeSelected(selected),
                onClear: _clearQueue,
                onOpenAction: _openQueueAction,
                onRemove: _removeAt,
              ),
              const SizedBox(height: OmniSpace.lg),
              _PresetsPanel(
                presetsAsync: presetsAsync,
                lang: lang,
                extensionCounts: extensionCounts,
                applyingId: _applyingPresetId,
                applyingDone: _applyingDone,
                applyingTotal: _applyingTotal,
                searchController: _presetSearchController,
                query: _presetQuery,
                category: _presetCategoryFilter,
                onQueryChanged: (value) => setState(() => _presetQuery = value),
                onCategoryChanged: (value) =>
                    setState(() => _presetCategoryFilter = value),
                onApply: _applyPreset,
                onRetry: () => ref.invalidate(fileConverterPresetsProvider),
              ),
              const SizedBox(height: OmniSpace.lg),
              _RecentPanels(
                jobsAsync: recentJobsAsync,
                filesAsync: recentFilesAsync,
                queuedPaths: queuePaths,
                hiddenRecentPaths: hiddenRecentPaths,
                onOpenResult: (job) {
                  unawaited(showJobResultSheet(context, job));
                },
                onRevealResult: _revealResult,
                onCopyResultPath: _copyResultPath,
                onAddRecent: _addRecentFile,
                onRemoveRecent: _removeRecentFile,
                onRetryJobs: () => ref.invalidate(recentJobsProvider),
                onRetryFiles: () => ref.invalidate(recentFilesProvider),
              ),
              const SizedBox(height: OmniSpace.lg),
              _SecondaryArea(
                compact: items.isNotEmpty,
                lang: lang,
                tip: tip,
                onNextTip: _nextTip,
                onOpenCollection: _openCollection,
                onOpenTool: _openTool,
                onOpenAllTools: _openAllTools,
                onOpenFormats: () => showFormatCatalogSheet(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardHeader extends StatelessWidget {
  const _DashboardHeader({
    required this.supportsFolder,
    required this.onAddFiles,
    required this.onPickFolder,
    required this.onOpenPalette,
    required this.onOpenFormats,
  });

  final bool supportsFolder;
  final VoidCallback onAddFiles;
  final VoidCallback onPickFolder;
  final VoidCallback onOpenPalette;
  final VoidCallback onOpenFormats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Column(
      key: const ValueKey<String>('dashboard-hero'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(
            l10n.tr('dashboard.title'),
            style: theme.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          l10n.tr('app.tagline'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: OmniSpace.md),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FilledButton.icon(
              key: const ValueKey<String>('dashboard-hero-add-files'),
              onPressed: onAddFiles,
              icon: const Icon(Icons.add),
              label: Text(l10n.tr('dashboard.hero.addFiles')),
            ),
            if (supportsFolder)
              OutlinedButton.icon(
                key: const ValueKey<String>('dashboard-choose-folder'),
                onPressed: onPickFolder,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(l10n.tr('dashboard.chooseFolder')),
              ),
            Tooltip(
              message: l10n.tr('shell.commandPalette'),
              child: OutlinedButton.icon(
                key: const ValueKey<String>('dashboard-open-palette'),
                onPressed: onOpenPalette,
                icon: const Icon(Icons.search),
                label: Text(l10n.tr('shell.commandPaletteShort')),
              ),
            ),
            Tooltip(
              message: l10n.tr('dashboard.formats.open'),
              child: OutlinedButton.icon(
                key: const ValueKey<String>('dashboard-open-formats'),
                onPressed: onOpenFormats,
                icon: const Icon(Icons.menu_book_outlined),
                label: Text(l10n.tr('dashboard.formats.title')),
              ),
            ),
          ],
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
            color: dragging ? tokens.signal : scheme.outline,
            width: dragging ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey<String>('dashboard-drop-area'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.xl,
              vertical: OmniSpace.lg,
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

class _CompactDropBar extends StatelessWidget {
  const _CompactDropBar({
    required this.dragging,
    required this.onTap,
    required this.title,
  });

  final bool dragging;
  final VoidCallback onTap;
  final String title;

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
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          side: BorderSide(
            color: dragging ? tokens.signal : scheme.outline,
            width: dragging ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey<String>('dashboard-drop-compact'),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OmniSpace.md,
                vertical: OmniSpace.sm,
              ),
              child: Row(
                children: <Widget>[
                  IconTile(
                    icon: dragging
                        ? Icons.file_download_outlined
                        : Icons.upload_file_outlined,
                    size: 32,
                    tone: dragging ? IconTileTone.signal : IconTileTone.primary,
                  ),
                  const SizedBox(width: OmniSpace.md),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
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
}

class _QueuePanel extends StatelessWidget {
  const _QueuePanel({
    required this.items,
    required this.selectedPaths,
    required this.onToggleSelected,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRemoveSelected,
    required this.onClear,
    required this.onOpenAction,
    required this.onRemove,
  });

  final List<ImportItem> items;
  final Set<String> selectedPaths;
  final ValueChanged<String> onToggleSelected;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final VoidCallback onRemoveSelected;
  final VoidCallback onClear;
  final void Function(QueueAction action, ImportItem item) onOpenAction;
  final ValueChanged<int> onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final allSelected =
        items.isNotEmpty && selectedPaths.length == items.length;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    // Оценка высоты плитки с запасом на перенос чипов и крупный текст: список
    // получает ограниченную высоту, но плитка не должна обрезаться вьюпортом
    // (иначе вложенный scroll неверно позиционирует элемент при ensureVisible).
    final rowExtent = 250.0 * textScale.clamp(1.0, 2.0);
    final maxListHeight = math.min(
      MediaQuery.sizeOf(context).height * 0.46,
      440.0,
    );
    final listHeight = items.isEmpty
        ? 0.0
        : math.min(
            maxListHeight,
            math.max(rowExtent, items.length * rowExtent),
          );
    return SurfacePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.inbox_outlined,
            title: l10n.tr('dashboard.queueTitle'),
            subtitle: l10n.tr(
              'dashboard.queueCount',
              params: <String, String>{'count': '${items.length}'},
            ),
            trailing: Wrap(
              spacing: OmniSpace.xs,
              runSpacing: OmniSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-select-all'),
                  onPressed: items.isEmpty
                      ? null
                      : (allSelected ? onClearSelection : onSelectAll),
                  icon: Icon(
                    allSelected
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                  ),
                  label: Text(
                    l10n.tr(
                      allSelected
                          ? 'dashboard.clearSelection'
                          : 'dashboard.selectAll',
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-clear-list'),
                  onPressed: items.isEmpty ? null : onClear,
                  icon: const Icon(Icons.clear_all),
                  label: Text(l10n.tr('dashboard.clearList')),
                ),
                PopupMenuButton<_QueueMenuAction>(
                  key: const ValueKey<String>('dashboard-queue-overflow'),
                  tooltip: l10n.tr('dashboard.queueOverflow'),
                  onSelected: (action) {
                    switch (action) {
                      case _QueueMenuAction.selectAll:
                        onSelectAll();
                      case _QueueMenuAction.clearSelection:
                        onClearSelection();
                      case _QueueMenuAction.removeSelected:
                        onRemoveSelected();
                      case _QueueMenuAction.clearList:
                        onClear();
                    }
                  },
                  itemBuilder: (menuContext) =>
                      <PopupMenuEntry<_QueueMenuAction>>[
                        PopupMenuItem<_QueueMenuAction>(
                          key: const ValueKey<String>(
                            'dashboard-queue-menu-select-all',
                          ),
                          value: _QueueMenuAction.selectAll,
                          enabled: items.isNotEmpty && !allSelected,
                          child: Text(l10n.tr('dashboard.selectAll')),
                        ),
                        PopupMenuItem<_QueueMenuAction>(
                          key: const ValueKey<String>(
                            'dashboard-queue-menu-clear-selection',
                          ),
                          value: _QueueMenuAction.clearSelection,
                          enabled: selectedPaths.isNotEmpty,
                          child: Text(l10n.tr('dashboard.clearSelection')),
                        ),
                        PopupMenuItem<_QueueMenuAction>(
                          key: const ValueKey<String>(
                            'dashboard-queue-menu-remove-selected',
                          ),
                          value: _QueueMenuAction.removeSelected,
                          enabled: selectedPaths.isNotEmpty,
                          child: Text(l10n.tr('dashboard.removeSelected')),
                        ),
                        PopupMenuItem<_QueueMenuAction>(
                          key: const ValueKey<String>(
                            'dashboard-queue-menu-clear-list',
                          ),
                          value: _QueueMenuAction.clearList,
                          enabled: items.isNotEmpty,
                          child: Text(l10n.tr('dashboard.clearList')),
                        ),
                      ],
                ),
              ],
            ),
          ),
          if (selectedPaths.isNotEmpty) ...<Widget>[
            const SizedBox(height: OmniSpace.sm),
            Wrap(
              key: const ValueKey<String>('dashboard-selection-bar'),
              spacing: OmniSpace.sm,
              runSpacing: OmniSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                StatusPill(
                  label: l10n.tr(
                    'dashboard.queue.selected',
                    params: <String, String>{
                      'count': '${selectedPaths.length}',
                    },
                  ),
                  tone: PillTone.primary,
                ),
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-remove-selected'),
                  onPressed: onRemoveSelected,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.tr('dashboard.removeSelected')),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-clear-selection'),
                  onPressed: onClearSelection,
                  icon: const Icon(Icons.close),
                  label: Text(l10n.tr('dashboard.clearSelection')),
                ),
              ],
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          const Divider(height: 1),
          if (items.isEmpty)
            EmptyHint(
              icon: Icons.inbox_outlined,
              title: l10n.tr('dashboard.queueEmpty'),
              message: l10n.tr('dashboard.queueEmptyHint'),
            )
          else
            SizedBox(
              height: listHeight,
              child: ListView.separated(
                key: const ValueKey<String>('dashboard-queue-list'),
                padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
                itemCount: items.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final item = items[index];
                  return _ImportTile(
                    key: ValueKey<String>('dashboard-queue-item-$index'),
                    item: item,
                    actions: queueActionsForItem(item),
                    selected: selectedPaths.contains(item.path),
                    onToggleSelected: () => onToggleSelected(item.path),
                    onOpenAction: (action) => onOpenAction(action, item),
                    onRemove: () => onRemove(index),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _ImportTile extends StatelessWidget {
  const _ImportTile({
    super.key,
    required this.item,
    required this.actions,
    required this.selected,
    required this.onToggleSelected,
    required this.onOpenAction,
    required this.onRemove,
  });

  final ImportItem item;
  final List<QueueAction> actions;
  final bool selected;
  final VoidCallback onToggleSelected;
  final ValueChanged<QueueAction> onOpenAction;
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final size = _formatSize(item.sizeBytes, AppLocalizations.of(context));
    final kind = l10n.tr(item.kindKey);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Checkbox(
            key: ValueKey<String>('dashboard-queue-check-${item.name}'),
            value: selected,
            onChanged: (_) => onToggleSelected(),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            semanticLabel: l10n.tr(
              'dashboard.queue.itemSemantics',
              params: <String, String>{'name': item.name},
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: IconTile(
              icon: _iconFor(item.kindKey),
              size: 36,
              tone: IconTileTone.neutral,
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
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
                const SizedBox(height: OmniSpace.xs),
                Wrap(
                  spacing: OmniSpace.xs,
                  runSpacing: OmniSpace.xs,
                  children: <Widget>[
                    for (final action in actions)
                      ActionChip(
                        key: ValueKey<String>(
                          'dashboard-chip-${item.name}-${action.id}',
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        avatar: Icon(action.icon, size: 16),
                        label: Text(
                          l10n.tr(action.chipKey),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        tooltip: l10n.tr(
                          'dashboard.openIn',
                          params: <String, String>{
                            'tool': l10n.tr(action.titleKey),
                          },
                        ),
                        onPressed: () => onOpenAction(action),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              PopupMenuButton<QueueAction>(
                key: ValueKey<String>('dashboard-action-${item.name}'),
                tooltip: l10n.tr('dashboard.actions'),
                icon: const Icon(Icons.open_in_new),
                onSelected: onOpenAction,
                itemBuilder: (menuContext) => <PopupMenuEntry<QueueAction>>[
                  for (final action in actions)
                    PopupMenuItem<QueueAction>(
                      key: ValueKey<String>(
                        'dashboard-menu-${item.name}-${action.id}',
                      ),
                      value: action,
                      child: Row(
                        children: <Widget>[
                          Icon(action.icon, size: 18),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              l10n.tr(
                                'dashboard.openIn',
                                params: <String, String>{
                                  'tool': l10n.tr(action.titleKey),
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
                tooltip: l10n.tr('dashboard.removeItem'),
                onPressed: onRemove,
                icon: const Icon(Icons.close),
              ),
            ],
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
    required this.extensionCounts,
    required this.applyingId,
    required this.applyingDone,
    required this.applyingTotal,
    required this.searchController,
    required this.query,
    required this.category,
    required this.onQueryChanged,
    required this.onCategoryChanged,
    required this.onApply,
    required this.onRetry,
  });

  final AsyncValue<List<FileConverterPreset>> presetsAsync;
  final String lang;
  final Map<String, int> extensionCounts;
  final String? applyingId;
  final int applyingDone;
  final int applyingTotal;
  final TextEditingController searchController;
  final String query;
  final _PresetCategory category;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<_PresetCategory> onCategoryChanged;
  final ValueChanged<FileConverterPreset> onApply;
  final VoidCallback onRetry;

  List<FileConverterPreset> _filtered(List<FileConverterPreset> presets) {
    final tokens = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    return presets
        .where((preset) {
          if (category != _PresetCategory.all &&
              _presetCategory(preset) != category) {
            return false;
          }
          if (tokens.isEmpty) return true;
          final haystack = <String>[
            preset.titleRu,
            preset.titleEn,
            preset.descriptionRu,
            preset.descriptionEn,
            preset.sourceName,
            preset.targetFormat,
            ...preset.inputExtensions,
          ].join(' ').toLowerCase();
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final progress = applyingTotal > 0
        ? (applyingDone / applyingTotal).clamp(0.0, 1.0).toDouble()
        : 0.0;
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
          TextField(
            key: const ValueKey<String>('dashboard-preset-search'),
            controller: searchController,
            decoration: InputDecoration(
              labelText: l10n.tr('dashboard.presets.search'),
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: l10n.tr('common.clear'),
                      onPressed: () {
                        searchController.clear();
                        onQueryChanged('');
                      },
                      icon: const Icon(Icons.close),
                    ),
            ),
            onChanged: onQueryChanged,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: <Widget>[
              for (final item in _PresetCategory.values)
                ChoiceChip(
                  key: ValueKey<String>(
                    'dashboard-preset-category-${item.name}',
                  ),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  label: Text(
                    l10n.tr('dashboard.presets.category.${item.name}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  selected: category == item,
                  onSelected: (_) => onCategoryChanged(item),
                ),
            ],
          ),
          if (applyingId != null) ...<Widget>[
            const SizedBox(height: OmniSpace.md),
            Text(
              l10n.tr(
                'dashboard.presets.applying',
                params: <String, String>{
                  'done': '$applyingDone',
                  'total': '$applyingTotal',
                },
              ),
              key: const ValueKey<String>('dashboard-preset-applying'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: OmniSpace.xs),
            ClipRRect(
              borderRadius: BorderRadius.circular(OmniSpace.xs),
              child: LinearProgressIndicator(value: progress, minHeight: 6),
            ),
          ],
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
              final filtered = _filtered(presets);
              if (filtered.isEmpty) {
                return EmptyHint(
                  icon: Icons.search_off,
                  title: l10n.tr('dashboard.presets.emptyFilter'),
                  action: OutlinedButton.icon(
                    key: const ValueKey<String>('dashboard-presets-reset'),
                    onPressed: () {
                      searchController.clear();
                      onQueryChanged('');
                      onCategoryChanged(_PresetCategory.all);
                    },
                    icon: const Icon(Icons.restart_alt),
                    label: Text(l10n.tr('dashboard.presets.resetFilter')),
                  ),
                );
              }
              final textScale = MediaQuery.textScalerOf(context)
                  .scale(1.0)
                  .clamp(1.0, 2.5);
              final cardHeight = 148.0 + (textScale - 1.0) * 96.0;
              return LayoutBuilder(
                builder: (context, constraints) {
                  final maxWidth = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : 320.0;
                  final cardWidth = maxWidth >= 720
                      ? 320.0
                      : math.min(340.0, maxWidth);
                  return SizedBox(
                    height: cardHeight,
                    child: ListView.separated(
                      key: const ValueKey<String>('dashboard-presets-list'),
                      scrollDirection: Axis.horizontal,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(width: OmniSpace.md),
                      itemBuilder: (context, index) {
                        final preset = filtered[index];
                        final matching = _matchingPresetCount(
                          preset,
                          extensionCounts,
                        );
                        return SizedBox(
                          width: cardWidth,
                          child: _PresetCard(
                            preset: preset,
                            lang: lang,
                            matchingCount: matching,
                            busy: applyingId != null,
                            applying: applyingId == preset.id,
                            onApply: () => onApply(preset),
                          ),
                        );
                      },
                    ),
                  );
                },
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
    required this.matchingCount,
    required this.busy,
    required this.applying,
    required this.onApply,
  });

  final FileConverterPreset preset;
  final String lang;
  final int matchingCount;
  final bool busy;
  final bool applying;
  final VoidCallback onApply;

  IconData _targetIcon(String target) {
    switch (target) {
      case 'mp4':
      case 'mkv':
      case 'webm':
      case 'ogv':
      case 'avi':
      case 'gif':
        return Icons.movie_outlined;
      case 'mp3':
      case 'wav':
      case 'flac':
      case 'ogg':
      case 'aac':
        return Icons.audiotrack_outlined;
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'webp':
      case 'avif':
      case 'ico':
        return Icons.image_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final enabled = !busy && matchingCount > 0;
    final label = matchingCount > 0
        ? l10n.tr(
            'dashboard.presets.applyCount',
            params: <String, String>{'count': '$matchingCount'},
          )
        : l10n.tr('dashboard.presets.apply');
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
                      maxLines: 2,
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
                  onPressed: enabled ? onApply : null,
                  icon: Icon(
                    applying
                        ? Icons.hourglass_top_outlined
                        : Icons.playlist_add_check,
                    size: 18,
                  ),
                  label: Text(
                    label,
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

class _RecentPanels extends StatelessWidget {
  const _RecentPanels({
    required this.jobsAsync,
    required this.filesAsync,
    required this.queuedPaths,
    required this.hiddenRecentPaths,
    required this.onOpenResult,
    required this.onRevealResult,
    required this.onCopyResultPath,
    required this.onAddRecent,
    required this.onRemoveRecent,
    required this.onRetryJobs,
    required this.onRetryFiles,
  });

  final AsyncValue<List<Job>> jobsAsync;
  final AsyncValue<List<RecentFile>> filesAsync;
  final Set<String> queuedPaths;
  final Set<String> hiddenRecentPaths;
  final ValueChanged<Job> onOpenResult;
  final ValueChanged<String> onRevealResult;
  final ValueChanged<String> onCopyResultPath;
  final ValueChanged<RecentFile> onAddRecent;
  final ValueChanged<RecentFile> onRemoveRecent;
  final VoidCallback onRetryJobs;
  final VoidCallback onRetryFiles;

  @override
  Widget build(BuildContext context) {
    final results = _RecentResultsPanel(
      jobsAsync: jobsAsync,
      onOpenResult: onOpenResult,
      onRevealResult: onRevealResult,
      onCopyResultPath: onCopyResultPath,
      onRetry: onRetryJobs,
    );
    final files = _RecentFilesPanel(
      filesAsync: filesAsync,
      queuedPaths: queuedPaths,
      hiddenPaths: hiddenRecentPaths,
      onAddRecent: onAddRecent,
      onRemoveRecent: onRemoveRecent,
      onRetry: onRetryFiles,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 900) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: results),
              const SizedBox(width: OmniSpace.lg),
              Expanded(child: files),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            results,
            const SizedBox(height: OmniSpace.lg),
            files,
          ],
        );
      },
    );
  }
}

class _RecentResultsPanel extends StatelessWidget {
  const _RecentResultsPanel({
    required this.jobsAsync,
    required this.onOpenResult,
    required this.onRevealResult,
    required this.onCopyResultPath,
    required this.onRetry,
  });

  final AsyncValue<List<Job>> jobsAsync;
  final ValueChanged<Job> onOpenResult;
  final ValueChanged<String> onRevealResult;
  final ValueChanged<String> onCopyResultPath;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      key: const ValueKey<String>('dashboard-recent-results'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.history,
            title: l10n.tr('dashboard.recent.title'),
            subtitle: l10n.tr('dashboard.recent.subtitle'),
          ),
          const SizedBox(height: OmniSpace.sm),
          jobsAsync.when(
            skipLoadingOnRefresh: true,
            loading: () => Row(
              children: <Widget>[
                const Icon(Icons.hourglass_empty, size: 18),
                const SizedBox(width: OmniSpace.sm),
                Expanded(child: Text(l10n.tr('common.loading'))),
              ],
            ),
            error: (error, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr(
                    'jobs.loadError',
                    params: <String, String>{'error': '$error'},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
                const SizedBox(height: OmniSpace.xs),
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-recent-jobs-retry'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(l10n.tr('common.retry')),
                ),
              ],
            ),
            data: (jobs) {
              final completed = <({Job job, List<String> outputs})>[];
              for (final job in jobs) {
                if (job.status != JobStatus.done) continue;
                final outputs = parseJobOutputJson(job.outputJson).outputs;
                if (outputs.isEmpty) continue;
                completed.add((job: job, outputs: outputs));
                if (completed.length >= 5) break;
              }
              if (completed.isEmpty) {
                return EmptyHint(
                  icon: Icons.task_alt_outlined,
                  title: l10n.tr('dashboard.recent.empty'),
                  message: l10n.tr('dashboard.recent.emptyHint'),
                );
              }
              return Column(
                children: <Widget>[
                  for (var i = 0; i < completed.length; i++) ...<Widget>[
                    if (i > 0) const Divider(height: 1),
                    _RecentResultTile(
                      job: completed[i].job,
                      outputs: completed[i].outputs,
                      onOpen: () => onOpenResult(completed[i].job),
                      onReveal: () =>
                          onRevealResult(completed[i].outputs.first),
                      onCopyPath: () =>
                          onCopyResultPath(completed[i].outputs.first),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RecentResultTile extends StatelessWidget {
  const _RecentResultTile({
    required this.job,
    required this.outputs,
    required this.onOpen,
    required this.onReveal,
    required this.onCopyPath,
  });

  final Job job;
  final List<String> outputs;
  final VoidCallback onOpen;
  final VoidCallback onReveal;
  final VoidCallback onCopyPath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final kindLabel = localizedJobKind(job.kind, l10n);
    final outputName = p.basename(outputs.first);
    final createdAt = DateTime.fromMillisecondsSinceEpoch(job.createdAt)
        .toLocal();
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey<String>('dashboard-recent-result-${job.id}'),
        borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
        onTap: onOpen,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: OmniSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: IconTile(
                    icon: Icons.check_circle_outline,
                    size: 34,
                    tone: IconTileTone.confirmed,
                  ),
                ),
                const SizedBox(width: OmniSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        kindLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$outputName · ${formatJobDateTime(createdAt)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    IconButton(
                      key: ValueKey<String>(
                        'dashboard-recent-result-reveal-${job.id}',
                      ),
                      tooltip: l10n.tr('jobs.openFolder'),
                      onPressed: onReveal,
                      icon: const Icon(Icons.folder_open_outlined),
                    ),
                    IconButton(
                      key: ValueKey<String>(
                        'dashboard-recent-result-copy-${job.id}',
                      ),
                      tooltip: l10n.tr('jobs.result.copyPath'),
                      onPressed: onCopyPath,
                      icon: const Icon(Icons.copy_outlined),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentFilesPanel extends StatelessWidget {
  const _RecentFilesPanel({
    required this.filesAsync,
    required this.queuedPaths,
    required this.hiddenPaths,
    required this.onAddRecent,
    required this.onRemoveRecent,
    required this.onRetry,
  });

  final AsyncValue<List<RecentFile>> filesAsync;
  final Set<String> queuedPaths;
  final Set<String> hiddenPaths;
  final ValueChanged<RecentFile> onAddRecent;
  final ValueChanged<RecentFile> onRemoveRecent;
  final VoidCallback onRetry;

  IconData _iconFor(String kind) {
    switch (kind) {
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return SurfacePanel(
      key: const ValueKey<String>('dashboard-recent-files'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SectionTitle(
            icon: Icons.history_toggle_off,
            title: l10n.tr('dashboard.recentFiles.title'),
            subtitle: l10n.tr('dashboard.recentFiles.subtitle'),
          ),
          const SizedBox(height: OmniSpace.sm),
          filesAsync.when(
            skipLoadingOnRefresh: true,
            loading: () => Row(
              children: <Widget>[
                const Icon(Icons.hourglass_empty, size: 18),
                const SizedBox(width: OmniSpace.sm),
                Expanded(child: Text(l10n.tr('common.loading'))),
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
                const SizedBox(height: OmniSpace.xs),
                TextButton.icon(
                  key: const ValueKey<String>('dashboard-recent-files-retry'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(l10n.tr('common.retry')),
                ),
              ],
            ),
            data: (files) {
              final visible = files
                  .where(
                    (file) =>
                        !queuedPaths.contains(file.path) &&
                        !hiddenPaths.contains(file.path),
                  )
                  .toList(growable: false);
              if (visible.isEmpty) {
                return EmptyHint(
                  icon: Icons.history_toggle_off,
                  title: l10n.tr('dashboard.recentFiles.empty'),
                  message: l10n.tr('dashboard.recentFiles.emptyHint'),
                );
              }
              return Column(
                children: <Widget>[
                  for (var i = 0; i < visible.length; i++) ...<Widget>[
                    if (i > 0) const Divider(height: 1),
                    Builder(
                      builder: (context) {
                        final file = visible[i];
                        final size = _formatSize(
                          file.sizeBytes,
                          AppLocalizations.of(context),
                        );
                        final kind = l10n.tr(file.kind);
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            IconTile(
                              icon: _iconFor(file.kind),
                              size: 34,
                              tone: IconTileTone.neutral,
                            ),
                            const SizedBox(width: OmniSpace.sm),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    file.name,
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
                            IconButton(
                              key: ValueKey<String>(
                                'dashboard-recent-file-add-${file.path}',
                              ),
                              tooltip: l10n.tr('dashboard.recentFiles.add'),
                              onPressed: () => onAddRecent(file),
                              icon: const Icon(Icons.playlist_add),
                            ),
                            IconButton(
                              key: ValueKey<String>(
                                'dashboard-recent-file-remove-${file.path}',
                              ),
                              tooltip: l10n.tr('dashboard.recentFiles.remove'),
                              onPressed: () => onRemoveRecent(file),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SecondaryArea extends StatelessWidget {
  const _SecondaryArea({
    required this.compact,
    required this.lang,
    required this.tip,
    required this.onNextTip,
    required this.onOpenCollection,
    required this.onOpenTool,
    required this.onOpenAllTools,
    required this.onOpenFormats,
  });

  final bool compact;
  final String lang;
  final DonorTip? tip;
  final VoidCallback onNextTip;
  final ValueChanged<ToolCollection> onOpenCollection;
  final ValueChanged<ToolEntry> onOpenTool;
  final VoidCallback onOpenAllTools;
  final VoidCallback onOpenFormats;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return SurfacePanel(
        key: const ValueKey<String>('dashboard-secondary-compact'),
        tone: SurfaceTone.subtle,
        padding: const EdgeInsets.all(OmniSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _CollectionsBlock(lang: lang, onOpenCollection: onOpenCollection),
            if (tip != null) ...<Widget>[
              const Divider(height: OmniSpace.xl),
              _TipBlock(tip: tip!, lang: lang, onNext: onNextTip),
            ],
            const Divider(height: OmniSpace.xl),
            _FormatsBlock(
              lang: lang,
              onOpen: onOpenFormats,
              showFamilies: false,
            ),
          ],
        ),
      );
    }
    return Column(
      key: const ValueKey<String>('dashboard-secondary-full'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SurfacePanel(
          child: _CollectionsBlock(
            lang: lang,
            onOpenCollection: onOpenCollection,
          ),
        ),
        if (tip != null) ...<Widget>[
          const SizedBox(height: OmniSpace.lg),
          SurfacePanel(
            tone: SurfaceTone.subtle,
            child: _TipBlock(tip: tip!, lang: lang, onNext: onNextTip),
          ),
        ],
        const SizedBox(height: OmniSpace.lg),
        _QuickToolsPanel(onOpenAll: onOpenAllTools, onOpenTool: onOpenTool),
        const SizedBox(height: OmniSpace.lg),
        const _HowToPanel(),
        const SizedBox(height: OmniSpace.lg),
        SurfacePanel(
          child: _FormatsBlock(
            lang: lang,
            onOpen: onOpenFormats,
            showFamilies: true,
          ),
        ),
      ],
    );
  }
}

class _CollectionsBlock extends StatelessWidget {
  const _CollectionsBlock({required this.lang, required this.onOpenCollection});

  final String lang;
  final ValueChanged<ToolCollection> onOpenCollection;

  IconData _iconFor(String id) {
    switch (id) {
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
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          icon: Icons.collections_bookmark_outlined,
          title: l10n.tr('dashboard.collections.title'),
          subtitle: l10n.tr('dashboard.collections.subtitle'),
        ),
        const SizedBox(height: OmniSpace.md),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          children: <Widget>[
            for (final collection in kToolCollections)
              ActionChip(
                key: ValueKey<String>('dashboard-collection-${collection.id}'),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                avatar: Icon(_iconFor(collection.id), size: 18),
                label: Text(
                  collection.title(lang),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: () => onOpenCollection(collection),
              ),
          ],
        ),
      ],
    );
  }
}

class _TipBlock extends StatelessWidget {
  const _TipBlock({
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
    return Column(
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
        Text(tip.body(lang), style: theme.textTheme.bodySmall),
      ],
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

class _FormatsBlock extends StatelessWidget {
  const _FormatsBlock({
    required this.lang,
    required this.onOpen,
    required this.showFamilies,
  });

  final String lang;
  final VoidCallback onOpen;
  final bool showFamilies;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          icon: Icons.category_outlined,
          title: l10n.tr('dashboard.formats.title'),
          subtitle: l10n.tr('dashboard.formats.cardSubtitle'),
        ),
        const SizedBox(height: OmniSpace.xs),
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
        if (showFamilies) ...<Widget>[
          const SizedBox(height: OmniSpace.md),
          Wrap(
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: <Widget>[
              for (final family in kFormatFamilies)
                StatusPill(label: family.title(lang)),
            ],
          ),
        ],
        const SizedBox(height: OmniSpace.sm),
        Tooltip(
          message: l10n.tr('dashboard.formats.open'),
          child: OutlinedButton.icon(
            key: const ValueKey<String>('dashboard-open-formats-secondary'),
            onPressed: onOpen,
            icon: const Icon(Icons.menu_book_outlined),
            label: Text(
              l10n.tr('dashboard.formats.button'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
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

String _formatSize(int bytes, AppLocalizations l10n) {
  if (bytes <= 0) return '';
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
