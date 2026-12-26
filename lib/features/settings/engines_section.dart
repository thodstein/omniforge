import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import '../../engines/base_engine.dart';

/// Секция «Движки»: health-check портативных CLI-движков в `engines/`.
class EnginesSection extends ConsumerWidget {
  const EnginesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = context;
    final healthAsync = ref.watch(engineHealthProvider);
    final registry = ref.watch(engineRegistryProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: SectionHeader(
                    icon: Icons.memory,
                    title: l10n.tr('settings.engines.title'),
                    subtitle: l10n.tr('settings.engines.note'),
                  ),
                ),
                IconButton(
                  tooltip: l10n.tr('settings.engines.refresh'),
                  onPressed: () => ref.invalidate(engineHealthProvider),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 12),
            healthAsync.when(
              loading: () => Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: LinearProgressIndicator(
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              error: (error, _) => ErrorState(
                message: l10n.tr(
                  'settings.engines.loadError',
                  params: <String, String>{'error': '$error'},
                ),
                onRetry: () => ref.invalidate(engineHealthProvider),
              ),
              data: (healths) {
                final ready = healths.where((h) => h.available).length;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr(
                        'settings.engines.count',
                        params: <String, String>{
                          'ready': '$ready',
                          'total': '${healths.length}',
                        },
                      ),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final health in healths)
                      _EngineRow(
                        health: health,
                        title:
                            registry.byId(health.engineId)?.displayName ??
                            health.engineId,
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _EngineRow extends StatelessWidget {
  const _EngineRow({required this.health, required this.title});

  final EngineHealth health;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final color = health.available
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    final statusText = health.available
        ? l10n.tr('settings.engines.ready')
        : l10n.tr('settings.engines.missing');
    final version = health.version;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              health.available
                  ? Icons.check_circle_outline
                  : Icons.radio_button_unchecked,
              color: color,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: theme.textTheme.bodyMedium),
                if (version != null && version.isNotEmpty)
                  Text(
                    '${l10n.tr('settings.engines.version')}: $version',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                if (!health.available && health.message.isNotEmpty)
                  Text(
                    health.message,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            statusText,
            style: theme.textTheme.labelMedium?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}
