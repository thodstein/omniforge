import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/pipeline/pipeline_templates.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/watch/watch_folder_providers.dart';
import '../../core/widgets/status_views.dart';
import '../shell/shell_tab_provider.dart';
import 'pipeline_editor_screen.dart';
import 'pipeline_run_dialog.dart';
import 'schedules_screen.dart';

/// Хаб «Пайплайны»: список сохранённых пайплайнов, избранное, шаблоны,
/// переход в редактор графа и запуск через очередь заданий.
class PipelinesScreen extends ConsumerStatefulWidget {
  const PipelinesScreen({
    super.key,
    this.initialRunFiles = const <String>[],
    this.initialRunOutputDir,
  });

  /// Предзаполненные файлы и каталог результатов для диалога запуска
  /// (используется тестами и переходами из других экранов).
  final List<String> initialRunFiles;
  final String? initialRunOutputDir;

  @override
  ConsumerState<PipelinesScreen> createState() => _PipelinesScreenState();
}

class _PipelinesScreenState extends ConsumerState<PipelinesScreen> {
  final TextEditingController _searchController = TextEditingController();
  List<Pipeline> _pipelines = const <Pipeline>[];
  String _query = '';
  bool _loading = true;
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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

  Future<void> _load() async {
    try {
      final database = await ref.read(databaseProvider.future);
      final items = await database.listPipelines();
      if (!mounted) return;
      setState(() {
        _pipelines = items;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _openEditor({Pipeline? pipeline}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => PipelineEditorScreen(
          pipeline: pipeline,
          initialRunFiles: widget.initialRunFiles,
          initialRunOutputDir: widget.initialRunOutputDir,
        ),
      ),
    );
    if (!mounted || saved != true) return;
    await _load();
    if (!mounted) return;
    _showSnack(context.tr('pipelines.saved'));
  }

  Future<void> _createFromTemplate(PipelineTemplate template) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final database = await ref.read(databaseProvider.future);
      final existing = await database.listPipelines();
      final usedIds = <String>{for (final pipeline in existing) pipeline.id};
      final usedNames = <String>{
        for (final pipeline in existing) pipeline.name,
      };
      var id = template.id;
      var idSuffix = 2;
      while (usedIds.contains(id)) {
        id = '${template.id}-$idSuffix';
        idSuffix++;
      }
      var name = template.name;
      var nameSuffix = 2;
      while (usedNames.contains(name)) {
        name = '${template.name} ($nameSuffix)';
        nameSuffix++;
      }
      await database.savePipeline(
        id: id,
        name: name,
        description: template.description,
        graphJson: template.graph.encode(),
      );
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        context.tr(
          'pipelines.templates.created',
          params: <String, String>{'name': name},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        context.tr(
          'pipelines.saveError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _duplicatePipeline(Pipeline pipeline) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final database = await ref.read(databaseProvider.future);
      final existing = await database.listPipelines();
      final usedIds = <String>{for (final item in existing) item.id};
      final usedNames = <String>{for (final item in existing) item.name};
      var id = '${pipeline.id}-copy';
      var idSuffix = 2;
      while (usedIds.contains(id)) {
        id = '${pipeline.id}-copy-$idSuffix';
        idSuffix++;
      }
      var name = '${pipeline.name} (копия)';
      var nameSuffix = 2;
      while (usedNames.contains(name)) {
        name = '${pipeline.name} (копия $nameSuffix)';
        nameSuffix++;
      }
      await database.savePipeline(
        id: id,
        name: name,
        description: pipeline.description,
        graphJson: pipeline.graphJson,
      );
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        context.tr(
          'pipelines.duplicated',
          params: <String, String>{'name': name},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        context.tr(
          'pipelines.saveError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _toggleFavorite(Pipeline pipeline) async {
    try {
      final database = await ref.read(databaseProvider.future);
      await database.setPipelineFavorite(pipeline.id, !pipeline.isFavorite);
      await _load();
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        context.tr(
          'pipelines.favoriteError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _deletePipeline(Pipeline pipeline) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('pipelines.deleteTitle')),
        content: Text(
          l10n.tr(
            'pipelines.deleteMessage',
            params: <String, String>{'name': pipeline.name},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final database = await ref.read(databaseProvider.future);
      final linkedRules = (await database.listWatchFolders())
          .where((rule) => rule.pipelineId == pipeline.id)
          .toList(growable: false);
      await database.deletePipeline(pipeline.id);
      if (linkedRules.isNotEmpty) {
        // Правила горячих папок удаляются каскадно; перезагружаем watcher'ы,
        // чтобы не оставались «призрачные» наблюдатели удалённого пайплайна.
        try {
          final service = await ref.read(watchFolderServiceProvider.future);
          await service.reload();
        } on Object catch (error) {
          AppLogger.warn(
            'pipelines',
            'Не удалось перезагрузить горячие папки после удаления пайплайна: '
                '$error',
          );
        }
      }
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _showSnack(l10n.tr('pipelines.deleted'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'pipelines.deleteError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _runPipeline(Pipeline pipeline) async {
    final l10n = AppLocalizations.of(context);
    final jobId = await showPipelineRunDialog(
      context,
      pipelineId: pipeline.id,
      pipelineName: pipeline.name,
      initialFiles: widget.initialRunFiles,
      initialOutputDir: widget.initialRunOutputDir,
    );
    if (!mounted || jobId == null) return;
    _showSnack(
      l10n.tr('pipelines.run.queued', params: <String, String>{'id': jobId}),
      action: SnackBarAction(
        label: l10n.tr('pipelines.openJobs'),
        onPressed: _openJobs,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? _pipelines
        : _pipelines
              .where((pipeline) => pipeline.name.toLowerCase().contains(query))
              .toList(growable: false);

    final schedulesLabel = () {
      final value = context.tr('schedules.openSchedules');
      return value == 'schedules.openSchedules' ? 'Расписания' : value;
    }();
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('pipelines.title')),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('pipelines-open-schedules'),
            tooltip: schedulesLabel,
            icon: const Icon(Icons.schedule_outlined),
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SchedulesScreen(),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: <Widget>[
                Text(
                  l10n.tr('pipelines.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('pipelines.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SizedBox(
                      width: 320,
                      child: TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          labelText: l10n.tr('pipelines.search'),
                          prefixIcon: const Icon(Icons.search),
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (value) => setState(() => _query = value),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _openEditor(),
                      icon: const Icon(Icons.add),
                      label: Text(l10n.tr('pipelines.create')),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_loading)
                  Row(
                    children: <Widget>[
                      const Icon(Icons.hourglass_empty, size: 18),
                      const SizedBox(width: 8),
                      Text(l10n.tr('common.loading')),
                    ],
                  )
                else if (_error != null)
                  ErrorState(
                    message: l10n.tr(
                      'pipelines.loadError',
                      params: <String, String>{'error': '$_error'},
                    ),
                    onRetry: _load,
                  )
                else ...<Widget>[
                  Text(
                    l10n.tr('pipelines.saved.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (_pipelines.isEmpty)
                    EmptyState(
                      icon: Icons.account_tree_outlined,
                      title: l10n.tr('pipelines.saved.emptyTitle'),
                      message: l10n.tr('pipelines.saved.emptySubtitle'),
                      action: FilledButton.icon(
                        onPressed: _busy ? null : () => _openEditor(),
                        icon: const Icon(Icons.add),
                        label: Text(l10n.tr('pipelines.createBlank')),
                      ),
                    )
                  else if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        l10n.tr('pipelines.saved.noMatch'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    for (final pipeline in filtered)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _PipelineTile(
                          pipeline: pipeline,
                          busy: _busy,
                          onFavorite: () => _toggleFavorite(pipeline),
                          onRun: () => _runPipeline(pipeline),
                          onEdit: () => _openEditor(pipeline: pipeline),
                          onDuplicate: () => _duplicatePipeline(pipeline),
                          onDelete: () => _deletePipeline(pipeline),
                        ),
                      ),
                  const SizedBox(height: 20),
                  Text(
                    l10n.tr('pipelines.templates.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  for (final template in PipelineTemplates.all)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                template.name,
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                template.description,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _createFromTemplate(template),
                                icon: const Icon(Icons.playlist_add_outlined),
                                label: Text(
                                  l10n.tr('pipelines.templates.create'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PipelineTile extends StatelessWidget {
  const _PipelineTile({
    required this.pipeline,
    required this.busy,
    required this.onFavorite,
    required this.onRun,
    required this.onEdit,
    required this.onDuplicate,
    required this.onDelete,
  });

  final Pipeline pipeline;
  final bool busy;
  final VoidCallback onFavorite;
  final VoidCallback onRun;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                IconButton(
                  tooltip: l10n.tr(
                    pipeline.isFavorite
                        ? 'pipelines.unfavorite'
                        : 'pipelines.favorite',
                  ),
                  onPressed: busy ? null : onFavorite,
                  icon: Icon(
                    pipeline.isFavorite ? Icons.star : Icons.star_border,
                    color: pipeline.isFavorite
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(pipeline.name, style: theme.textTheme.titleMedium),
                        if (pipeline.description.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            pipeline.description,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        const SizedBox(height: 2),
                        Text(
                          pipeline.id,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                TextButton.icon(
                  onPressed: busy ? null : onRun,
                  icon: const Icon(Icons.play_arrow_outlined),
                  label: Text(l10n.tr('pipelines.run')),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onEdit,
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(l10n.tr('pipelines.edit')),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onDuplicate,
                  icon: const Icon(Icons.copy_all_outlined),
                  label: Text(l10n.tr('pipelines.duplicate')),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onDelete,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.tr('pipelines.delete')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
