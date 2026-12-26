import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_models.dart';
import '../lan_drop/lan_drop_dialog.dart';
import 'job_stats_header.dart';

/// Поток последних заданий из Drift (обновляется реактивно).
final recentJobsProvider = StreamProvider<List<Job>>((ref) async* {
  final database = await ref.watch(databaseProvider.future);
  yield* database.watchRecentJobs();
});

/// Экран истории и очереди заданий.
class JobsScreen extends ConsumerWidget {
  const JobsScreen({super.key});

  Future<void> _clearFinished(BuildContext context, WidgetRef ref) async {
    final database = await ref.read(databaseProvider.future);
    final removed = await database.deleteFinishedJobs();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'jobs.cleared',
              params: <String, String>{'count': '$removed'},
            ),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final jobsAsync = ref.watch(recentJobsProvider);
    final jobs = jobsAsync.asData?.value ?? const <Job>[];
    final hasFinished = jobs.any(
      (job) => JobStatus.finished.contains(job.status),
    );
    ref.listen(recentJobsProvider, (previous, next) {
      if (next.hasValue) ref.invalidate(jobStatsProvider);
    });

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr('jobs.title'),
                    style: theme.textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.tr('jobs.subtitle'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              OutlinedButton.icon(
                onPressed: hasFinished
                    ? () => _clearFinished(context, ref)
                    : null,
                icon: const Icon(Icons.cleaning_services_outlined),
                label: Text(context.tr('jobs.clearFinished')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const JobStatsHeader(),
          const SizedBox(height: 12),
          Expanded(
            child: jobsAsync.when(
              loading: () => LoadingState(label: context.tr('common.loading')),
              error: (error, _) => ErrorState(
                message: context.tr(
                  'jobs.loadError',
                  params: <String, String>{'error': '$error'},
                ),
                onRetry: () => ref.invalidate(recentJobsProvider),
              ),
              data: (items) {
                if (items.isEmpty) {
                  return EmptyState(
                    icon: Icons.history_toggle_off,
                    title: context.tr('jobs.emptyTitle'),
                    message: context.tr('jobs.emptySubtitle'),
                  );
                }
                return ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => _JobTile(job: items[index]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _JobTile extends ConsumerWidget {
  const _JobTile({required this.job});

  final Job job;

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

  Color _statusColor(ColorScheme scheme) {
    switch (job.status) {
      case JobStatus.done:
        return scheme.primary;
      case JobStatus.failed:
        return scheme.error;
      case JobStatus.running:
        return scheme.tertiary;
      default:
        return scheme.onSurfaceVariant;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final color = _statusColor(theme.colorScheme);
    final statusKey = 'jobs.status.${job.status}';
    final outputs = job.status == JobStatus.done
        ? parseJobOutputJson(job.outputJson).outputs
        : const <String>[];
    final createdAt = DateTime.fromMillisecondsSinceEpoch(job.createdAt)
        .toLocal();
    final detailsParts = <String>[
      _formatDateTime(createdAt),
      if (job.durationMs != null) _formatDuration(job.durationMs!),
      if (job.bytesIn != null && job.bytesOut != null)
        '${_formatBytes(job.bytesIn!)} → ${_formatBytes(job.bytesOut!)}',
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: <Widget>[
            Icon(_statusIcon(), color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          job.kind,
                          style: theme.textTheme.titleSmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        context.tr(statusKey),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: color,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${detailsParts.join(' · ')} · ${job.id}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (job.status == JobStatus.running) ...<Widget>[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: job.progress > 0 ? job.progress : null,
                    ),
                  ],
                  if (job.error != null && job.error!.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      context.tr(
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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (outputs.isNotEmpty)
                  IconButton(
                    tooltip: context.tr('lanDrop.sendAction'),
                    icon: const Icon(Icons.qr_code_2),
                    onPressed: () => _sendLanDrop(context, ref, outputs),
                  ),
                IconButton(
                  tooltip: context.tr('jobs.details'),
                  icon: const Icon(Icons.info_outline),
                  onPressed: () => _showDetails(context, ref, job),
                ),
              ],
            ),
          ],
        ),
      ),
    );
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
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(context.tr('lanDrop.noFiles'))));
      return;
    }
    await showLanDropDialog(context, files: files);
  }

  Future<void> _showDetails(
    BuildContext context,
    WidgetRef ref,
    Job job,
  ) async {
    final database = await ref.read(databaseProvider.future);
    final logs = await database.jobLogsFor(job.id);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.7,
              ),
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  Text(
                    context.tr(
                      'jobs.detailsTitle',
                      params: <String, String>{'id': job.id},
                    ),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  _DetailRow(label: context.tr('jobs.kind'), value: job.kind),
                  _DetailRow(
                    label: context.tr('common.version'),
                    value: context.tr('jobs.status.${job.status}'),
                  ),
                  if (job.stage != null)
                    _DetailRow(
                      label: context.tr('jobs.stage'),
                      value: job.stage!,
                    ),
                  _DetailRow(
                    label: context.tr('jobs.progress'),
                    value: context.tr(
                      'jobs.progress',
                      params: <String, String>{
                        'percent':
                            '${(job.progress * 100).clamp(0, 100).round()}',
                      },
                    ),
                  ),
                  _DetailRow(
                    label: context.tr('jobs.createdAt'),
                    value: _formatDateTime(
                      DateTime.fromMillisecondsSinceEpoch(job.createdAt)
                          .toLocal(),
                    ),
                  ),
                  if (job.durationMs != null)
                    _DetailRow(
                      label: context.tr('jobs.duration'),
                      value: _formatDuration(job.durationMs!),
                    ),
                  if (job.bytesIn != null)
                    _DetailRow(
                      label: context.tr('jobs.bytesIn'),
                      value: _formatBytes(job.bytesIn!),
                    ),
                  if (job.bytesOut != null)
                    _DetailRow(
                      label: context.tr('jobs.bytesOut'),
                      value: _formatBytes(job.bytesOut!),
                    ),
                  if (job.error != null)
                    _DetailRow(
                      label: context.tr('common.error'),
                      value: job.error!,
                    ),
                  const SizedBox(height: 12),
                  Text(
                    context.tr('jobs.logs'),
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  if (logs.isEmpty)
                    Text(
                      context.tr('jobs.noLogs'),
                      style: theme.textTheme.bodySmall,
                    )
                  else
                    for (final log in logs)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '[${log.level}] ${log.message}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String _formatDateTime(DateTime value) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(value.day)}.${two(value.month)}.${value.year} '
        '${two(value.hour)}:${two(value.minute)}';
  }

  static String _formatDuration(int ms) {
    if (ms < 1000) return '$ms мс';
    final seconds = ms / 1000;
    if (seconds < 60) return '${seconds.toStringAsFixed(1)} с';
    final minutes = seconds ~/ 60;
    final rest = (seconds % 60).round();
    return '$minutes мин $rest с';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} ГБ';
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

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
            width: 120,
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
