import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/content/donor_content.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';

/// Секция «О программе»: версия и сборка, напоминание об офлайн-режиме,
/// список доноров из [kDonorSources] и ссылка на `docs/09_DONORS.md`.
///
/// Атрибуция доноров выводится только здесь и не попадает в рабочие экраны.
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
            const SizedBox(height: OmniSpace.xl),
            SectionTitle(
              icon: Icons.handshake_outlined,
              title: l10n.tr('settings.about.donorsTitle'),
              subtitle: l10n.tr('settings.about.donorsNote'),
            ),
            const SizedBox(height: OmniSpace.md),
            for (var index = 0; index < kDonorSources.length; index++)
              Padding(
                padding: const EdgeInsets.only(bottom: OmniSpace.sm),
                child: _DonorCard(index: index, source: kDonorSources[index]),
              ),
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

class _DonorCard extends StatelessWidget {
  const _DonorCard({required this.index, required this.source});

  final int index;
  final DonorSource source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context;
    final detailStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return SurfacePanel(
      key: ValueKey<String>('about-donor-$index'),
      tone: SurfaceTone.subtle,
      padding: const EdgeInsets.all(OmniSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(source.project, style: theme.textTheme.titleSmall),
          const SizedBox(height: OmniSpace.xs),
          Text(
            '${l10n.tr('settings.about.repository')}: ${source.repository}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: AppTheme.monoFont,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${l10n.tr('settings.about.license')}: ${source.license}',
            style: detailStyle,
          ),
          const SizedBox(height: 2),
          Text(
            '${l10n.tr('settings.about.what')}: ${source.what}',
            style: detailStyle,
          ),
        ],
      ),
    );
  }
}
