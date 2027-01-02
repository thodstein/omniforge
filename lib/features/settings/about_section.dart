import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';

/// Секция «О программе»: версия и сборка, напоминание об офлайн-режиме.
///
/// Пользовательские поверхности не содержат сведений о сторонних источниках:
/// все возможности выглядят как нативные функции OmniForge, а внутренняя
/// трассировка ведётся только в `docs/09_DONORS.md`.
class AboutSection extends ConsumerWidget {
  const AboutSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context;
    final version = ref.watch(currentVersionProvider);
    final versionLabel = version.build > 0
        ? l10n.tr(
            'shell.versionBuild',
            params: <String, String>{
              'version': version.semver,
              'build': '${version.build}',
            },
          )
        : version.semver;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.info_outline,
              title: l10n.tr('settings.data.about'),
              subtitle: l10n.tr('settings.about.subtitle'),
            ),
            const SizedBox(height: OmniSpace.lg),
            _OfflineCard(versionLabel: versionLabel),
          ],
        ),
      ),
    );
  }
}

class _OfflineCard extends ConsumerWidget {
  const _OfflineCard({required this.versionLabel});

  final String versionLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = context.omniTokens;
    final l10n = context;
    final version = ref.watch(currentVersionProvider);
    return SurfacePanel(
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: OmniSpace.md,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              MetricTile(
                icon: Icons.tag,
                label: l10n.tr('common.version'),
                value: version.semver,
              ),
              if (version.build > 0)
                MetricTile(
                  icon: Icons.build_outlined,
                  label: l10n.tr('settings.about.build'),
                  value: '${version.build}',
                ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.verified_user_outlined,
                size: 18,
                color: tokens.confirmed,
              ),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      l10n.tr(
                        'settings.data.aboutText',
                        params: <String, String>{'version': versionLabel},
                      ),
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      l10n.tr('settings.about.offlineNote'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
