import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/jobs/job_queue.dart';
import '../../core/jobs/job_statistics.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';

/// Агрегированная статистика заданий из Drift (обновляется по кнопке и при
/// событиях очереди).
final jobStatsProvider = FutureProvider<JobStatistics>((ref) async {
  final database = await ref.watch(databaseProvider.future);
  return database.jobStatistics();
});

/// Карточка «Статистика» в верхней части экрана задач.
class JobStatsHeader extends ConsumerStatefulWidget {
  const JobStatsHeader({super.key});

  @override
  ConsumerState<JobStatsHeader> createState() => _JobStatsHeaderState();
}

class _JobStatsHeaderState extends ConsumerState<JobStatsHeader> {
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
          _queue = queue;
          queue.addListener(_onQueueChanged);
        },
        onError: (Object error, StackTrace stackTrace) {
          _attaching = false;
          AppLogger.debug(
            'jobs',
            'Очередь недоступна для автообновления статистики: $error',
          );
        },
      ),
    );
  }

  void _onQueueChanged() {
    if (!mounted) return;
    ref.invalidate(jobStatsProvider);
  }

  void _refresh() {
    _attachQueueIfReady();
    ref.invalidate(jobStatsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final statsAsync = ref.watch(jobStatsProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.query_stats_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('jobs.stats.title'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: l10n.tr('jobs.stats.refresh'),
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 4),
            statsAsync.when(
              skipLoadingOnRefresh: true,
              loading: () => Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('jobs.stats.loading')),
                ],
              ),
              error: (error, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.tr(
                      'jobs.stats.loadError',
                      params: <String, String>{'error': '$error'},
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(l10n.tr('common.retry')),
                  ),
                ],
              ),
              data: (stats) => stats.isEmpty
                  ? Text(
                      l10n.tr('jobs.stats.empty'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    )
                  : _buildStats(stats, l10n, theme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStats(
    JobStatistics stats,
    AppLocalizations l10n,
    ThemeData theme,
  ) {
    final tiles = <({String id, String label, String value})>[
      (id: 'done', label: l10n.tr('jobs.stats.done'), value: '${stats.done}'),
      (
        id: 'total',
        label: l10n.tr('jobs.stats.total'),
        value: '${stats.total}',
      ),
      (
        id: 'failed',
        label: l10n.tr('jobs.stats.failed'),
        value: '${stats.failed}',
      ),
      (
        id: 'cancelled',
        label: l10n.tr('jobs.stats.cancelled'),
        value: '${stats.cancelled}',
      ),
      (
        id: 'active',
        label: l10n.tr('jobs.stats.active'),
        value: '${stats.queued + stats.running}',
      ),
      (
        id: 'saved',
        label: l10n.tr('jobs.stats.saved'),
        value: _formatBytes(stats.savedBytes, l10n),
      ),
      (
        id: 'in',
        label: l10n.tr('jobs.stats.bytesIn'),
        value: _formatBytes(stats.totalBytesIn, l10n),
      ),
      (
        id: 'out',
        label: l10n.tr('jobs.stats.bytesOut'),
        value: _formatBytes(stats.totalBytesOut, l10n),
      ),
      (
        id: 'avgDuration',
        label: l10n.tr('jobs.stats.avgDuration'),
        value: _formatDuration(stats.averageDurationMs, stats.done, l10n),
      ),
      (
        id: 'avgSpeed',
        label: l10n.tr('jobs.stats.avgSpeed'),
        value: _formatSpeed(stats.averageBytesPerSecond, stats.done, l10n),
      ),
      (
        id: 'success',
        label: l10n.tr('jobs.stats.success'),
        value: stats.total > 0
            ? '${stats.successPercent.toStringAsFixed(1)}%'
            : l10n.tr('jobs.stats.none'),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 360.0;
            final columns = width >= 760
                ? 4
                : width >= 460
                ? 3
                : 2;
            const spacing = 12.0;
            final tileWidth = (width - spacing * (columns - 1)) / columns;
            return Wrap(
              spacing: spacing,
              runSpacing: 8,
              children: <Widget>[
                for (final tile in tiles)
                  SizedBox(
                    width: tileWidth > 0 ? tileWidth : width,
                    child: _StatTile(
                      id: tile.id,
                      label: tile.label,
                      value: tile.value,
                    ),
                  ),
              ],
            );
          },
        ),
        if (stats.paused > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              l10n.tr(
                'jobs.stats.paused',
                params: <String, String>{'count': '${stats.paused}'},
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  static String _formatBytes(int bytes, AppLocalizations l10n) {
    if (bytes < 1024) return '$bytes ${l10n.tr('common.unit.bytes')}';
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

  static String _formatDuration(double ms, int done, AppLocalizations l10n) {
    if (done <= 0 || !ms.isFinite || ms <= 0) {
      return l10n.tr('jobs.stats.none');
    }
    final rounded = ms.round();
    if (rounded < 1000) {
      return '$rounded ${l10n.tr('jobs.stats.unit.ms')}';
    }
    final seconds = rounded / 1000;
    if (seconds < 60) {
      return '${seconds.toStringAsFixed(1)} ${l10n.tr('jobs.stats.unit.s')}';
    }
    final minutes = rounded ~/ 60000;
    final rest = ((rounded % 60000) / 1000).round();
    return '$minutes ${l10n.tr('jobs.stats.unit.min')} '
        '$rest ${l10n.tr('jobs.stats.unit.s')}';
  }

  static String _formatSpeed(
    double bytesPerSecond,
    int done,
    AppLocalizations l10n,
  ) {
    if (done <= 0 || !bytesPerSecond.isFinite || bytesPerSecond <= 0) {
      return l10n.tr('jobs.stats.none');
    }
    final suffix = l10n.tr('jobs.stats.perSecond');
    if (bytesPerSecond < 1024) {
      return '${bytesPerSecond.round()} ${l10n.tr('common.unit.bytes')}$suffix';
    }
    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} '
          '${l10n.tr('common.unit.kb')}$suffix';
    }
    if (bytesPerSecond < 1024 * 1024 * 1024) {
      return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} '
          '${l10n.tr('common.unit.mb')}$suffix';
    }
    return '${(bytesPerSecond / (1024 * 1024 * 1024)).toStringAsFixed(2)} '
        '${l10n.tr('common.unit.gb')}$suffix';
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.id, required this.label, required this.value});

  final String id;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: Container(
        key: ValueKey<String>('jobs-stat-$id'),
        constraints: const BoxConstraints(minWidth: 80),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
      ),
    );
  }
}
