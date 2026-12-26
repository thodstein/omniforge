import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import 'update_controller.dart';

/// Секция «Обновления» в настройках: единственная точка запуска сетевой
/// проверки обновлений (только по нажатию кнопки).
class UpdateSection extends ConsumerStatefulWidget {
  const UpdateSection({super.key});

  @override
  ConsumerState<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends ConsumerState<UpdateSection> {
  late final UpdateController _controller;

  @override
  void initState() {
    super.initState();
    _controller = UpdateController(service: ref.read(updateServiceProvider));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final version = ref.watch(currentVersionProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.system_update_alt,
              title: l10n.tr('updates.title'),
              subtitle: l10n.tr('updates.offlineNote'),
            ),
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Icon(
                  Icons.verified_outlined,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr(
                      'updates.current',
                      params: <String, String>{
                        'version': version.build > 0
                            ? '${version.semver} (сборка ${version.build})'
                            : version.semver,
                      },
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => _buildBody(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final phase = _controller.phase;
    final manifest = _controller.manifest;
    final children = <Widget>[];

    switch (phase) {
      case UpdatePhase.checking:
        children.addAll(<Widget>[
          Row(
            children: <Widget>[
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Text(l10n.tr('updates.checking')),
            ],
          ),
        ]);
      case UpdatePhase.downloading:
        final percent = ((_controller.progress ?? 0) * 100)
            .clamp(0, 100)
            .round();
        children.addAll(<Widget>[
          LinearProgressIndicator(value: _controller.progress),
          const SizedBox(height: 8),
          Text(
            l10n.tr(
              'updates.downloading',
              params: <String, String>{'percent': '$percent'},
            ),
          ),
        ]);
      case UpdatePhase.available:
        if (manifest != null) {
          final asset = manifest.assetFor(_controller.service.platformKey);
          children.addAll(<Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.new_releases_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr(
                      'updates.available',
                      params: <String, String>{
                        'version': manifest.displayVersion,
                      },
                    ),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            if (asset != null && asset.sizeLabel.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                l10n.tr(
                  'updates.size',
                  params: <String, String>{'size': asset.sizeLabel},
                ),
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (manifest.notes.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Text(l10n.tr('updates.notes'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.4,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(manifest.notes, style: theme.textTheme.bodySmall),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _controller.downloadAndInstall,
              icon: const Icon(Icons.download_outlined),
              label: Text(l10n.tr('updates.download')),
            ),
          ]);
        }
      case UpdatePhase.upToDate:
        children.addAll(<Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.check_circle_outline,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(l10n.tr('updates.upToDate'))),
            ],
          ),
        ]);
      case UpdatePhase.done:
        children.addAll(<Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.check_circle, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _controller.message ?? l10n.tr('updates.done'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ]);
      case UpdatePhase.error:
        children.addAll(<Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('updates.errorTitle'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  _controller.message ?? l10n.tr('common.error'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ]);
      case UpdatePhase.idle:
        break;
    }

    final showCheckButton = !_controller.busy && phase != UpdatePhase.available;
    if (manifest != null && _controller.manifestSource != null) {
      children.addAll(<Widget>[
        const SizedBox(height: 10),
        SelectableText(
          l10n.tr(
            'updates.source',
            params: <String, String>{'url': _controller.manifestSource!},
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ]);
    }

    if (showCheckButton) {
      children.addAll(<Widget>[
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: _controller.checkForUpdates,
          icon: const Icon(Icons.refresh),
          label: Text(
            phase == UpdatePhase.error
                ? l10n.tr('updates.retry')
                : l10n.tr('updates.check'),
          ),
        ),
      ]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
