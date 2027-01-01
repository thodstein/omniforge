import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/jobs/job_queue.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_models.dart';
import '../lan_drop/lan_drop_dialog.dart';
import 'job_kind_labels.dart';
import 'job_output_actions.dart';
import 'job_result_sheet.dart';
import 'job_stats_header.dart';

export 'job_output_actions.dart'
    show formatJobSizeChange, openJobOutputFile, revealJobOutput;

/// Поток последних заданий из Drift (обновляется реактивно).
final recentJobsProvider = StreamProvider<List<Job>>((ref) async* {
  final database = await ref.watch(databaseProvider.future);
  yield* database.watchRecentJobs();
});

enum _JobsFilter { all, active, done, failed }

enum _JobAction {
  cancel,
  retry,
  reveal,
  copyPaths,
  copyError,
  copyLogs,
  lanDrop,
  details,
}

/// Экран истории и очереди заданий.
class JobsScreen extends ConsumerStatefulWidget {
  const JobsScreen({super.key});

  @override
  ConsumerState<JobsScreen> createState() => _JobsScreenState();
}

class _JobsScreenState extends ConsumerState<JobsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _selectedIds = <String>{};
  _JobsFilter _filter = _JobsFilter.all;
  String _query = '';
  bool _batchBusy = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _clearFinished(bool hasFinished) async {
    if (!hasFinished) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('jobs.clearConfirmTitle')),
        content: Text(l10n.tr('jobs.clearConfirmBody')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('jobs-clear-confirm-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('jobs.clearFinished')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final database = ref.read(databaseProvider).asData?.value;
    if (database == null) {
      _showSnack(context.tr('common.dbNotReady'));
      return;
    }
    final removed = await database.deleteFinishedJobs();
    if (!mounted) return;
    setState(_selectedIds.clear);
    _showSnack(
      context.tr('jobs.cleared', params: <String, String>{'count': '$removed'}),
    );
  }

  bool _matchesFilter(Job job) {
    switch (_filter) {
      case _JobsFilter.all:
        break;
      case _JobsFilter.active:
        if (job.status != JobStatus.queued &&
            job.status != JobStatus.running &&
            job.status != JobStatus.paused) {
          return false;
        }
      case _JobsFilter.done:
        if (job.status != JobStatus.done) return false;
      case _JobsFilter.failed:
        if (job.status != JobStatus.failed &&
            job.status != JobStatus.cancelled) {
          return false;
        }
    }
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return true;
    final kindLabel = localizedJobKind(job.kind, AppLocalizations.of(context));
    final haystack = <String>[
      job.kind,
      kindLabel,
      job.id,
      job.error ?? '',
      job.stage ?? '',
    ].join(' ').toLowerCase();
    return query
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .every(haystack.contains);
  }

  bool _isActive(Job job) =>
      job.status == JobStatus.queued ||
      job.status == JobStatus.running ||
      job.status == JobStatus.paused;

  bool _canRetry(Job job) =>
      job.status == JobStatus.failed ||
      job.status == JobStatus.cancelled ||
      job.status == JobStatus.done;

  List<String> _outputsOf(Job job) => job.status == JobStatus.done
      ? parseJobOutputJson(job.outputJson).outputs
      : const <String>[];

  void _toggleSelected(String id) {
    setState(() {
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
  }

  void _selectAll(List<Job> jobs) {
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(jobs.map((job) => job.id));
    });
  }

  void _clearSelection() {
    if (_selectedIds.isEmpty) return;
    setState(_selectedIds.clear);
  }

  Map<String, Object?>? _decodeInput(Job job) {
    try {
      final decoded = jsonDecode(job.inputJson);
      if (decoded is! Map) return null;
      return decoded.map<String, Object?>(
        (key, value) => MapEntry<String, Object?>('$key', value),
      );
    } on Object {
      return null;
    }
  }

  Future<bool> _retryJob(Job job) async {
    final input = _decodeInput(job);
    if (input == null) return false;
    try {
      final queue = await ref.read(jobQueueProvider.future);
      await queue.enqueue(
        JobRequest(
          kind: job.kind,
          input: input,
          pipelineId: job.pipelineId,
          priority: job.priority,
        ),
      );
      return true;
    } on Object catch (error) {
      AppLogger.warn('jobs', 'Не удалось повторить задание ${job.id}: $error');
      return false;
    }
  }

  Future<void> _batchCancel(List<Job> jobs) async {
    if (_batchBusy) return;
    final l10n = AppLocalizations.of(context);
    final targets = jobs.where(_isActive).toList(growable: false);
    if (targets.isEmpty) return;
    setState(() => _batchBusy = true);
    var cancelled = 0;
    try {
      final queue = await ref.read(jobQueueProvider.future);
      for (final job in targets) {
        try {
          await queue.cancel(job.id);
          cancelled++;
        } on Object catch (error) {
          AppLogger.warn('jobs', 'Отмена ${job.id}: $error');
        }
      }
    } on Object catch (error) {
      if (mounted) {
        _showSnack(
          l10n.tr(
            'jobs.actionError',
            params: <String, String>{'error': '$error'},
          ),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
    if (!mounted) return;
    _showSnack(
      l10n.tr(
        'jobs.batch.cancelled',
        params: <String, String>{'count': '$cancelled'},
      ),
    );
  }

  Future<void> _batchRetry(List<Job> jobs) async {
    if (_batchBusy) return;
    final l10n = AppLocalizations.of(context);
    final targets = jobs.where(_canRetry).toList(growable: false);
    if (targets.isEmpty) return;
    setState(() => _batchBusy = true);
    var requeued = 0;
    try {
      for (final job in targets) {
        if (await _retryJob(job)) requeued++;
      }
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
    if (!mounted) return;
    _showSnack(
      l10n.tr(
        'jobs.batch.requeued',
        params: <String, String>{'count': '$requeued'},
      ),
    );
  }

  Future<void> _batchCopyPaths(List<Job> jobs) async {
    final l10n = AppLocalizations.of(context);
    final paths = <String>[for (final job in jobs) ..._outputsOf(job)];
    if (paths.isEmpty) {
      _showSnack(l10n.tr('jobs.batch.noPaths'));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: paths.join('\n')));
      if (!mounted) return;
      _showSnack(l10n.tr('jobs.pathsCopied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final jobsAsync = ref.watch(recentJobsProvider);
    final jobs = jobsAsync.asData?.value ?? const <Job>[];
    final knownIds = <String>{for (final job in jobs) job.id};
    final selectedIds = _selectedIds.where(knownIds.contains).toSet();
    final selectedJobs = jobs
        .where((job) => selectedIds.contains(job.id))
        .toList(growable: false);
    final hasFinished = jobs.any(
      (job) => JobStatus.finished.contains(job.status),
    );
    final filtered = jobs.where(_matchesFilter).toList(growable: false);
    ref.listen(recentJobsProvider, (previous, next) {
      if (next.hasValue) ref.invalidate(jobStatsProvider);
    });

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: OmniSpace.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              WorkspaceHeader(
                title: l10n.tr('jobs.title'),
                subtitle: l10n.tr('jobs.subtitle'),
                actions: <Widget>[
                  const _QueuePauseButton(),
                  OutlinedButton.icon(
                    key: const ValueKey<String>('jobs-clear-finished-button'),
                    onPressed: hasFinished
                        ? () => _clearFinished(hasFinished)
                        : null,
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: Text(l10n.tr('jobs.clearFinished')),
                  ),
                ],
              ),
              const SizedBox(height: OmniSpace.md),
              const JobStatsHeader(),
              SurfacePanel(
                tone: SurfaceTone.subtle,
                padding: const EdgeInsets.all(OmniSpace.md),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final search = TextField(
                      key: const ValueKey<String>('jobs-search-field'),
                      controller: _searchController,
                      decoration: InputDecoration(
                        labelText: l10n.tr('jobs.searchHint'),
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: l10n.tr('common.clear'),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _query = '');
                                },
                                icon: const Icon(Icons.close),
                              ),
                        isDense: true,
                      ),
                      onChanged: (value) => setState(() => _query = value),
                    );
                    final filters = Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        for (final filter in _JobsFilter.values)
                          ChoiceChip(
                            key: ValueKey<String>('jobs-filter-${filter.name}'),
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            label: Text(l10n.tr('jobs.filter.${filter.name}')),
                            selected: _filter == filter,
                            onSelected: (_) => setState(() => _filter = filter),
                          ),
                      ],
                    );
                    final selectionActions = Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        TextButton.icon(
                          key: const ValueKey<String>('jobs-select-all'),
                          onPressed: filtered.isEmpty
                              ? null
                              : () => _selectAll(filtered),
                          icon: const Icon(Icons.checklist, size: 18),
                          label: Text(l10n.tr('jobs.selection.selectAll')),
                        ),
                        if (selectedIds.isNotEmpty)
                          TextButton.icon(
                            key: const ValueKey<String>('jobs-clear-selection'),
                            onPressed: _clearSelection,
                            icon: const Icon(Icons.close, size: 18),
                            label: Text(l10n.tr('jobs.selection.clear')),
                          ),
                      ],
                    );
                    if (constraints.maxWidth >= 720) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(child: search),
                              const SizedBox(width: OmniSpace.md),
                              filters,
                            ],
                          ),
                          const SizedBox(height: 4),
                          selectionActions,
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        search,
                        const SizedBox(height: OmniSpace.sm),
                        filters,
                        const SizedBox(height: 4),
                        selectionActions,
                      ],
                    );
                  },
                ),
              ),
              if (selectedIds.isNotEmpty) ...<Widget>[
                const SizedBox(height: OmniSpace.sm),
                SurfacePanel(
                  key: const ValueKey<String>('jobs-selection-bar'),
                  tone: SurfaceTone.subtle,
                  padding: const EdgeInsets.all(OmniSpace.md),
                  child: Wrap(
                    spacing: OmniSpace.sm,
                    runSpacing: OmniSpace.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      StatusPill(
                        label: l10n.tr(
                          'jobs.selection.selected',
                          params: <String, String>{
                            'count': '${selectedIds.length}',
                          },
                        ),
                        tone: PillTone.primary,
                      ),
                      TextButton.icon(
                        key: const ValueKey<String>('jobs-batch-cancel'),
                        onPressed: _batchBusy
                            ? null
                            : () => _batchCancel(selectedJobs),
                        icon: const Icon(Icons.cancel_outlined, size: 18),
                        label: Text(l10n.tr('jobs.selection.cancel')),
                      ),
                      TextButton.icon(
                        key: const ValueKey<String>('jobs-batch-retry'),
                        onPressed: _batchBusy
                            ? null
                            : () => _batchRetry(selectedJobs),
                        icon: const Icon(Icons.replay, size: 18),
                        label: Text(l10n.tr('jobs.selection.retry')),
                      ),
                      TextButton.icon(
                        key: const ValueKey<String>('jobs-batch-copy-paths'),
                        onPressed: () => _batchCopyPaths(selectedJobs),
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: Text(l10n.tr('jobs.copyPaths')),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: OmniSpace.md),
              Expanded(
                child: jobsAsync.when(
                  loading: () => LoadingState(label: l10n.tr('common.loading')),
                  error: (error, _) => ErrorState(
                    message: l10n.tr(
                      'jobs.loadError',
                      params: <String, String>{'error': '$error'},
                    ),
                    onRetry: () => ref.invalidate(recentJobsProvider),
                  ),
                  data: (items) {
                    if (items.isEmpty) {
                      return EmptyState(
                        icon: Icons.history_toggle_off,
                        title: l10n.tr('jobs.emptyTitle'),
                        message: l10n.tr('jobs.emptySubtitle'),
                      );
                    }
                    if (filtered.isEmpty) {
                      return EmptyState(
                        icon: Icons.filter_alt_off_outlined,
                        title: l10n.tr('jobs.noMatchTitle'),
                        message: l10n.tr('jobs.noMatchSubtitle'),
                        action: OutlinedButton.icon(
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _query = '';
                              _filter = _JobsFilter.all;
                            });
                          },
                          icon: const Icon(Icons.restart_alt),
                          label: Text(l10n.tr('jobs.resetFilters')),
                        ),
                      );
                    }
                    return ListView.separated(
                      padding: const EdgeInsets.only(bottom: OmniSpace.xl),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: OmniSpace.sm),
                      itemBuilder: (context, index) {
                        final job = filtered[index];
                        return _JobTile(
                          key: ValueKey<String>('job-tile-${job.id}'),
                          job: job,
                          selected: selectedIds.contains(job.id),
                          onToggleSelected: () => _toggleSelected(job.id),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Кнопка постановки очереди на паузу / возобновления (если очередь создана).
///
/// Пауза не прерывает текущие задания, но не запускает новые, а конвейеры
/// ждут между шагами до возобновления или отмены.
class _QueuePauseButton extends ConsumerStatefulWidget {
  const _QueuePauseButton();

  @override
  ConsumerState<_QueuePauseButton> createState() => _QueuePauseButtonState();
}

class _QueuePauseButtonState extends ConsumerState<_QueuePauseButton> {
  JobQueueService? _queue;
  bool _attaching = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attachQueueIfReady();
    });
  }

  @override
  void dispose() {
    _queue?.removeListener(_onQueueChanged);
    _queue = null;
    super.dispose();
  }

  void _attachQueueIfReady() {
    if (!mounted || _queue != null || _attaching) return;
    final container = ProviderScope.containerOf(context, listen: false);
    // ignore: deprecated_member_use
    if (!container.exists(jobQueueProvider)) return;
    _attaching = true;
    final future = ref.read(jobQueueProvider.future);
    unawaited(
      future.then(
        (queue) {
          _attaching = false;
          if (!mounted) return;
          setState(() => _queue = queue);
          queue.addListener(_onQueueChanged);
        },
        onError: (Object error, StackTrace stackTrace) {
          _attaching = false;
          AppLogger.debug(
            'jobs',
            'Очередь недоступна для кнопки паузы: $error',
          );
        },
      ),
    );
  }

  void _onQueueChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _togglePause() async {
    var active = _queue;
    if (active == null) {
      final JobQueueService loaded;
      try {
        loaded = await ref.read(jobQueueProvider.future);
      } on Object catch (error) {
        AppLogger.warn('jobs', 'Очередь недоступна: $error');
        return;
      }
      if (!mounted) return;
      _queue = loaded;
      loaded.addListener(_onQueueChanged);
      active = loaded;
    }
    active.togglePause();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final queue = _queue;
    final paused = queue?.isPaused ?? false;
    return OutlinedButton.icon(
      key: const ValueKey<String>('jobs-pause-queue-button'),
      onPressed: _togglePause,
      icon: Icon(paused ? Icons.play_arrow : Icons.pause),
      label: Text(context.tr(paused ? 'jobs.resumeQueue' : 'jobs.pauseQueue')),
    );
  }
}

class _JobTile extends ConsumerWidget {
  const _JobTile({
    super.key,
    required this.job,
    required this.selected,
    required this.onToggleSelected,
  });

  final Job job;
  final bool selected;
  final VoidCallback onToggleSelected;

  IconData _statusIcon() {
    switch (job.status) {
      case JobStatus.queued:
        return Icons.schedule;
      case JobStatus.running:
        return Icons.autorenew;
      case JobStatus.paused:
        return Icons.pause_circle_outline;
      case JobStatus.done:
        return Icons.check_circle_outline;
      case JobStatus.failed:
        return Icons.error_outline;
      case JobStatus.cancelled:
        return Icons.cancel_outlined;
      default:
        return Icons.help_outline;
    }
  }

  IconTileTone _statusTone() {
    switch (job.status) {
      case JobStatus.done:
        return IconTileTone.confirmed;
      case JobStatus.failed:
        return IconTileTone.error;
      case JobStatus.running:
        return IconTileTone.primary;
      case JobStatus.paused:
        return IconTileTone.signal;
      default:
        return IconTileTone.neutral;
    }
  }

  PillTone _pillTone() {
    switch (job.status) {
      case JobStatus.done:
        return PillTone.confirmed;
      case JobStatus.failed:
        return PillTone.error;
      case JobStatus.running:
        return PillTone.primary;
      case JobStatus.paused:
        return PillTone.warning;
      default:
        return PillTone.neutral;
    }
  }

  bool get _isActive =>
      job.status == JobStatus.queued ||
      job.status == JobStatus.running ||
      job.status == JobStatus.paused;

  bool get _canRetry =>
      job.status == JobStatus.failed ||
      job.status == JobStatus.cancelled ||
      job.status == JobStatus.done;

  List<String> _outputs() => job.status == JobStatus.done
      ? parseJobOutputJson(job.outputJson).outputs
      : const <String>[];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final statusKey = 'jobs.status.${job.status}';
    final outputs = _outputs();
    final createdAt = DateTime.fromMillisecondsSinceEpoch(job.createdAt)
        .toLocal();
    final detailsParts = <String>[
      formatJobDateTime(createdAt),
      if (job.durationMs != null) formatJobDuration(job.durationMs!, l10n),
      if (job.bytesIn != null && job.bytesOut != null)
        '${formatJobBytes(job.bytesIn!, l10n)} → ${formatJobBytes(job.bytesOut!, l10n)}',
    ];
    final kindLabel = localizedJobKind(job.kind, l10n);
    final eta = _etaLabel(l10n);
    final hasError = job.error != null && job.error!.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          OmniSpace.xs,
          OmniSpace.xs,
          OmniSpace.xs,
          OmniSpace.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Checkbox(
              key: ValueKey<String>('job-select-${job.id}'),
              value: selected,
              onChanged: (_) => onToggleSelected(),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              semanticLabel: l10n.tr(
                'jobs.selection.toggle',
                params: <String, String>{'id': job.id},
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: IconTile(
                icon: _statusIcon(),
                size: 38,
                tone: _statusTone(),
              ),
            ),
            const SizedBox(width: OmniSpace.sm),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          kindLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        StatusPill(
                          label: l10n.tr(statusKey),
                          tone: _pillTone(),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      '${detailsParts.join(' · ')} · ${job.id}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (job.status == JobStatus.running) ...<Widget>[
                      const SizedBox(height: OmniSpace.sm),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
                        child: LinearProgressIndicator(
                          value: job.progress > 0 ? job.progress : null,
                        ),
                      ),
                      if (eta != null) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          l10n.tr(
                            'jobs.eta',
                            params: <String, String>{'eta': eta},
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                    if (hasError) ...<Widget>[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        l10n.tr(
                          'jobs.error',
                          params: <String, String>{'error': job.error!},
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            _buildPrimaryAction(context, ref, outputs),
            PopupMenuButton<_JobAction>(
              key: ValueKey<String>('job-actions-${job.id}'),
              tooltip: l10n.tr('jobs.actions'),
              icon: const Icon(Icons.more_vert),
              onSelected: (action) => _onAction(context, ref, action, outputs),
              itemBuilder: (menuContext) => <PopupMenuEntry<_JobAction>>[
                if (outputs.isNotEmpty)
                  PopupMenuItem<_JobAction>(
                    key: ValueKey<String>('job-open-folder-${job.id}'),
                    value: _JobAction.reveal,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.folder_open_outlined),
                      title: Text(l10n.tr('jobs.openFolder')),
                    ),
                  ),
                if (outputs.isNotEmpty)
                  PopupMenuItem<_JobAction>(
                    key: ValueKey<String>('job-copy-paths-${job.id}'),
                    value: _JobAction.copyPaths,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.copy_all_outlined),
                      title: Text(l10n.tr('jobs.copyPaths')),
                    ),
                  ),
                if (hasError)
                  PopupMenuItem<_JobAction>(
                    key: ValueKey<String>('job-copy-error-${job.id}'),
                    value: _JobAction.copyError,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.copy_outlined),
                      title: Text(l10n.tr('jobs.copyError')),
                    ),
                  ),
                PopupMenuItem<_JobAction>(
                  key: ValueKey<String>('job-copy-logs-${job.id}'),
                  value: _JobAction.copyLogs,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.receipt_long_outlined),
                    title: Text(l10n.tr('jobs.copyLogs')),
                  ),
                ),
                if (outputs.isNotEmpty)
                  PopupMenuItem<_JobAction>(
                    key: ValueKey<String>('job-lan-drop-${job.id}'),
                    value: _JobAction.lanDrop,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.qr_code_2),
                      title: Text(l10n.tr('lanDrop.sendAction')),
                    ),
                  ),
                if (_canRetry)
                  PopupMenuItem<_JobAction>(
                    key: ValueKey<String>('job-retry-${job.id}'),
                    value: _JobAction.retry,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.replay),
                      title: Text(l10n.tr('jobs.retry')),
                    ),
                  ),
                PopupMenuItem<_JobAction>(
                  key: ValueKey<String>('job-details-${job.id}'),
                  value: _JobAction.details,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.tr('jobs.details')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPrimaryAction(
    BuildContext context,
    WidgetRef ref,
    List<String> outputs,
  ) {
    final l10n = AppLocalizations.of(context);
    final key = ValueKey<String>('job-primary-${job.id}');
    if (job.status == JobStatus.done && outputs.isNotEmpty) {
      return IconButton(
        key: key,
        tooltip: l10n.tr('jobs.result.openAction'),
        onPressed: () => showJobResultSheet(context, job),
        icon: const Icon(Icons.article_outlined),
      );
    }
    if (_isActive) {
      return IconButton(
        key: key,
        tooltip: l10n.tr('jobs.cancel'),
        onPressed: () => _cancel(context, ref),
        icon: const Icon(Icons.cancel_outlined),
      );
    }
    if (_canRetry && job.status != JobStatus.done) {
      return IconButton(
        key: key,
        tooltip: l10n.tr('jobs.retry'),
        onPressed: () => _retry(context, ref),
        icon: const Icon(Icons.replay),
      );
    }
    return IconButton(
      key: key,
      tooltip: l10n.tr('jobs.details'),
      onPressed: () => _showDetails(context, ref),
      icon: const Icon(Icons.info_outline),
    );
  }

  String? _etaLabel(AppLocalizations l10n) {
    if (job.status != JobStatus.running) return null;
    final progress = job.progress;
    if (progress <= 0.01 || progress >= 1) return null;
    final started = job.startedAt ?? job.createdAt;
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - started;
    if (elapsed <= 0) return null;
    final remaining = (elapsed * (1 - progress) / progress).round();
    if (remaining <= 0) return null;
    return formatJobDuration(remaining, l10n);
  }

  Future<void> _onAction(
    BuildContext context,
    WidgetRef ref,
    _JobAction action,
    List<String> outputs,
  ) async {
    switch (action) {
      case _JobAction.cancel:
        await _cancel(context, ref);
      case _JobAction.retry:
        await _retry(context, ref);
      case _JobAction.reveal:
        await _reveal(context, outputs);
      case _JobAction.copyPaths:
        await _copyPaths(context, outputs);
      case _JobAction.copyError:
        await _copyError(context);
      case _JobAction.copyLogs:
        await _copyLogs(context, ref);
      case _JobAction.lanDrop:
        await _sendLanDrop(context, ref, outputs);
      case _JobAction.details:
        await _showDetails(context, ref);
    }
  }

  Future<void> _reveal(BuildContext context, List<String> outputs) async {
    if (outputs.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await revealJobOutput(outputs.first);
    } on Object catch (error) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.openFolderError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    try {
      final queue = await ref.read(jobQueueProvider.future);
      await queue.cancel(job.id);
      if (!context.mounted) return;
      _showSnack(context, l10n.tr('jobs.cancelRequested'));
    } on Object catch (error) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final Map<String, Object?> input;
    try {
      final decoded = jsonDecode(job.inputJson);
      if (decoded is! Map) {
        throw const FormatException('Ожидался JSON-объект параметров задания');
      }
      input = decoded.map<String, Object?>(
        (key, value) => MapEntry<String, Object?>('$key', value),
      );
    } on Object {
      if (!context.mounted) return;
      _showSnack(context, l10n.tr('jobs.retryInvalidInput'));
      return;
    }
    try {
      final queue = await ref.read(jobQueueProvider.future);
      final jobId = await queue.enqueue(
        JobRequest(
          kind: job.kind,
          input: input,
          pipelineId: job.pipelineId,
          priority: job.priority,
        ),
      );
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr('jobs.requeued', params: <String, String>{'id': jobId}),
      );
    } on Object catch (error) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyPaths(BuildContext context, List<String> outputs) async {
    final l10n = AppLocalizations.of(context);
    if (outputs.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: outputs.join('\n')));
      if (!context.mounted) return;
      _showSnack(context, l10n.tr('jobs.pathsCopied'));
    } on Object catch (error) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _copyError(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final error = job.error;
    if (error == null || error.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: error));
      if (!context.mounted) return;
      _showSnack(context, l10n.tr('jobs.errorCopied'));
    } on Object catch (copyError) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$copyError'},
        ),
      );
    }
  }

  Future<void> _copyLogs(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    try {
      final database = ref.read(databaseProvider).asData?.value;
      if (database == null) {
        if (!context.mounted) return;
        _showSnack(context, l10n.tr('common.dbNotReady'));
        return;
      }
      final logs = await database.jobLogsFor(job.id);
      if (!context.mounted) return;
      if (logs.isEmpty) {
        _showSnack(context, l10n.tr('jobs.noLogs'));
        return;
      }
      final text = logs
          .map((log) => '[${log.level}] ${log.message}')
          .join('\n');
      await Clipboard.setData(ClipboardData(text: text));
      if (!context.mounted) return;
      _showSnack(context, l10n.tr('jobs.logsCopied'));
    } on Object catch (error) {
      if (!context.mounted) return;
      _showSnack(
        context,
        l10n.tr(
          'jobs.actionError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  void _showSnack(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sendLanDrop(
    BuildContext context,
    WidgetRef ref,
    List<String> outputs,
  ) async {
    final files = <File>[];
    for (final path in outputs) {
      final file = File(path);
      if (await file.exists()) {
        files.add(file);
      }
    }
    if (!context.mounted) return;
    if (files.isEmpty) {
      _showSnack(context, AppLocalizations.of(context).tr('lanDrop.noFiles'));
      return;
    }
    await showLanDropDialog(context, files: files);
  }

  Future<void> _showDetails(BuildContext context, WidgetRef ref) async {
    final database = ref.read(databaseProvider).asData?.value;
    if (database == null) {
      if (!context.mounted) return;
      _showSnack(context, AppLocalizations.of(context).tr('common.dbNotReady'));
      return;
    }
    final logs = await database.jobLogsFor(job.id);
    if (!context.mounted) return;
    final l10n = AppLocalizations.of(context);
    final outputs = _outputs();
    final sizeChange =
        job.bytesIn != null && job.bytesOut != null && job.bytesIn! > 0
        ? formatJobSizeChange(job.bytesIn!, job.bytesOut!)
        : null;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final eta = _etaLabel(l10n);
        return SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: <Widget>[
                      Text(
                        l10n.tr(
                          'jobs.detailsTitle',
                          params: <String, String>{'id': job.id},
                        ),
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: OmniSpace.md),
                      _DetailRow(
                        label: l10n.tr('jobs.kind'),
                        value: localizedJobKind(job.kind, l10n),
                      ),
                      _DetailRow(
                        label: l10n.tr('jobs.statusLabel'),
                        value: l10n.tr('jobs.status.${job.status}'),
                      ),
                      if (job.stage != null)
                        _DetailRow(
                          label: l10n.tr('jobs.stage'),
                          value: job.stage!,
                        ),
                      _DetailRow(
                        label: l10n.tr('jobs.progressLabel'),
                        value: l10n.tr(
                          'jobs.progress',
                          params: <String, String>{
                            'percent':
                                '${(job.progress * 100).clamp(0, 100).round()}',
                          },
                        ),
                      ),
                      if (eta != null)
                        _DetailRow(label: l10n.tr('jobs.etaLabel'), value: eta),
                      _DetailRow(
                        label: l10n.tr('jobs.createdAt'),
                        value: formatJobDateTime(
                          DateTime.fromMillisecondsSinceEpoch(job.createdAt)
                              .toLocal(),
                        ),
                      ),
                      if (job.durationMs != null)
                        _DetailRow(
                          label: l10n.tr('jobs.duration'),
                          value: formatJobDuration(job.durationMs!, l10n),
                        ),
                      if (job.bytesIn != null)
                        _DetailRow(
                          label: l10n.tr('jobs.bytesIn'),
                          value: formatJobBytes(job.bytesIn!, l10n),
                        ),
                      if (job.bytesOut != null)
                        _DetailRow(
                          label: l10n.tr('jobs.bytesOut'),
                          value: formatJobBytes(job.bytesOut!, l10n),
                        ),
                      if (sizeChange != null)
                        _DetailRow(
                          key: const ValueKey<String>('job-size-change'),
                          label: l10n.tr('jobs.sizeChange'),
                          value: sizeChange,
                        ),
                      if (outputs.isNotEmpty) ...<Widget>[
                        const SizedBox(height: OmniSpace.md),
                        Text(
                          l10n.tr('jobs.outputs'),
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: OmniSpace.xs),
                        Wrap(
                          spacing: OmniSpace.sm,
                          runSpacing: OmniSpace.xs,
                          children: <Widget>[
                            TextButton.icon(
                              key: const ValueKey<String>(
                                'job-copy-paths-button',
                              ),
                              onPressed: () =>
                                  _copyPaths(sheetContext, outputs),
                              icon: const Icon(
                                Icons.copy_all_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.tr('jobs.copyPaths')),
                            ),
                            TextButton.icon(
                              key: const ValueKey<String>(
                                'job-open-folder-button',
                              ),
                              onPressed: () => _reveal(sheetContext, outputs),
                              icon: const Icon(
                                Icons.folder_open_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.tr('jobs.openFolder')),
                            ),
                          ],
                        ),
                        for (final path in outputs)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: SelectableText(
                              path,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                      ],
                      if (job.error != null) ...<Widget>[
                        const SizedBox(height: OmniSpace.md),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                l10n.tr('common.error'),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: job.error!),
                                );
                                if (!sheetContext.mounted) return;
                                _showSnack(
                                  sheetContext,
                                  l10n.tr('jobs.errorCopied'),
                                );
                              },
                              icon: const Icon(Icons.copy, size: 18),
                              label: Text(l10n.tr('jobs.copyError')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          job.error!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ],
                      const SizedBox(height: OmniSpace.md),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              l10n.tr('jobs.logs'),
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          if (logs.isNotEmpty)
                            TextButton.icon(
                              onPressed: () async {
                                final text = logs
                                    .map(
                                      (log) => '[${log.level}] ${log.message}',
                                    )
                                    .join('\n');
                                await Clipboard.setData(
                                  ClipboardData(text: text),
                                );
                                if (!sheetContext.mounted) return;
                                _showSnack(
                                  sheetContext,
                                  l10n.tr('jobs.logsCopied'),
                                );
                              },
                              icon: const Icon(
                                Icons.copy_all_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.tr('jobs.copyLogs')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (logs.isEmpty)
                        Text(
                          l10n.tr('jobs.noLogs'),
                          style: theme.textTheme.bodySmall,
                        )
                      else
                        for (final log in logs)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: SelectableText(
                              '[${log.level}] ${log.message}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

String formatJobDateTime(DateTime value) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(value.day)}.${two(value.month)}.${value.year} '
      '${two(value.hour)}:${two(value.minute)}';
}

String formatJobDuration(int ms, AppLocalizations l10n) {
  if (ms < 1000) {
    return '$ms ${l10n.tr('jobs.stats.unit.ms')}';
  }
  final seconds = ms / 1000;
  if (seconds < 60) {
    return '${seconds.toStringAsFixed(1)} ${l10n.tr('jobs.stats.unit.s')}';
  }
  final minutes = seconds ~/ 60;
  final rest = (seconds % 60).round();
  return '$minutes ${l10n.tr('jobs.stats.unit.min')} '
      '$rest ${l10n.tr('jobs.stats.unit.s')}';
}

String formatJobBytes(int bytes, AppLocalizations l10n) {
  if (bytes < 1024) {
    return '$bytes ${l10n.tr('common.unit.bytes')}';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} ${l10n.tr('common.unit.kb')}';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} '
        '${l10n.tr('common.unit.mb')}';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} '
      '${l10n.tr('common.unit.gb')}';
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 140,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}
