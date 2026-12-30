import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/deps/dependency_catalog.dart';
import '../../core/deps/dependency_installer.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import '../../engines/base_engine.dart';

/// Секция «Компоненты»: нейтральные названия зависимостей, health-check и
/// установка из нашего репозитория по кнопкам «Установить» / «Установить все».
class EnginesSection extends ConsumerStatefulWidget {
  const EnginesSection({super.key});

  @override
  ConsumerState<EnginesSection> createState() => _EnginesSectionState();
}

class _EnginesSectionState extends ConsumerState<EnginesSection> {
  final Map<String, DependencyInstallProgress> _progress =
      <String, DependencyInstallProgress>{};
  final Map<String, String> _errors = <String, String>{};
  bool _batchBusy = false;
  bool _singleBusy = false;

  bool get _busy => _batchBusy || _singleBusy;

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool _isInstalled(DependencyPackage package, List<EngineHealth> healths) {
    if (package.engineIds.isEmpty) {
      return ref.read(dependencyInstallerProvider).hasRequiredFiles(package);
    }
    for (final id in package.engineIds) {
      final found = healths.where((h) => h.engineId == id);
      if (found.isEmpty) return false;
      if (!found.any((h) => h.available)) return false;
    }
    return true;
  }

  String? _versionsFor(DependencyPackage package, List<EngineHealth> healths) {
    final versions = <String>[];
    for (final id in package.engineIds) {
      for (final health in healths) {
        if (health.engineId != id) continue;
        final version = health.version?.trim() ?? '';
        if (version.isNotEmpty && !versions.contains(version)) {
          versions.add(version);
        }
      }
    }
    return versions.isEmpty ? null : versions.join(' · ');
  }

  String _stageLabel(DependencyInstallStage stage, AppLocalizations l10n) {
    switch (stage) {
      case DependencyInstallStage.manifest:
        return l10n.tr('settings.deps.stage.manifest');
      case DependencyInstallStage.download:
        return l10n.tr('settings.deps.stage.download');
      case DependencyInstallStage.verify:
        return l10n.tr('settings.deps.stage.verify');
      case DependencyInstallStage.extract:
        return l10n.tr('settings.deps.stage.extract');
      case DependencyInstallStage.done:
        return l10n.tr('settings.deps.installed');
    }
  }

  Future<void> _installOne(DependencyPackage package) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _singleBusy = true;
      _errors.remove(package.id);
      _progress[package.id] = DependencyInstallProgress(
        packageId: package.id,
        stage: DependencyInstallStage.manifest,
      );
    });
    try {
      final installer = ref.read(dependencyInstallerProvider);
      await installer.installPackage(
        package,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress[package.id] = progress);
        },
      );
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      setState(() {
        _progress.remove(package.id);
        _singleBusy = false;
      });
      _showSnack(
        l10n.tr(
          'settings.deps.installSuccess',
          params: <String, String>{'name': l10n.tr(package.titleKey)},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _progress.remove(package.id);
        _errors[package.id] = '$error';
        _singleBusy = false;
      });
      _showSnack(
        l10n.tr(
          'settings.deps.installError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _installAll(List<DependencyPackage> missing) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    if (missing.isEmpty) {
      _showSnack(l10n.tr('settings.deps.notNeeded'));
      return;
    }
    setState(() {
      _batchBusy = true;
      _errors.clear();
      for (final package in missing) {
        _progress[package.id] = DependencyInstallProgress(
          packageId: package.id,
          stage: DependencyInstallStage.manifest,
        );
      }
    });
    try {
      final installer = ref.read(dependencyInstallerProvider);
      final result = await installer.installAll(
        missing,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress[progress.packageId] = progress);
        },
      );
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      setState(() {
        _batchBusy = false;
        _progress.clear();
        for (final entry in result.failures.entries) {
          _errors[entry.key] = '${entry.value}';
        }
      });
      if (result.failures.isEmpty) {
        _showSnack(
          l10n.tr(
            'settings.deps.installAllSuccess',
            params: <String, String>{'count': '${result.installed.length}'},
          ),
        );
      } else {
        _showSnack(
          l10n.tr(
            'settings.deps.installPartial',
            params: <String, String>{
              'installed': '${result.installed.length}',
              'failed': '${result.failures.length}',
            },
          ),
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _batchBusy = false;
        _progress.clear();
      });
      _showSnack(
        l10n.tr(
          'settings.deps.installError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final healthAsync = ref.watch(engineHealthProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: SectionHeader(
                    icon: Icons.extension_outlined,
                    title: l10n.tr('settings.deps.title'),
                    subtitle: l10n.tr('settings.deps.note'),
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
                final missing = <DependencyPackage>[
                  for (final package in kDependencyPackages)
                    if (!_isInstalled(package, healths)) package,
                ];
                final ready = kDependencyPackages.length - missing.length;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            l10n.tr(
                              'settings.deps.readyCount',
                              params: <String, String>{
                                'ready': '$ready',
                                'total': '${kDependencyPackages.length}',
                              },
                            ),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          key: const ValueKey<String>(
                            'deps-install-all-button',
                          ),
                          onPressed: missing.isEmpty || _busy
                              ? null
                              : () => _installAll(missing),
                          icon: _batchBusy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.download_for_offline_outlined),
                          label: Text(l10n.tr('settings.deps.installAll')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final package in kDependencyPackages)
                      _buildPackageTile(
                        package: package,
                        healths: healths,
                        installed: _isInstalled(package, healths),
                        theme: theme,
                        l10n: l10n,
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

  Widget _buildPackageTile({
    required DependencyPackage package,
    required List<EngineHealth> healths,
    required bool installed,
    required ThemeData theme,
    required AppLocalizations l10n,
  }) {
    final progress = _progress[package.id];
    final installing = progress != null;
    final error = _errors[package.id];
    final versions = _versionsFor(package, healths);
    final title = l10n.tr(package.titleKey);
    final description = l10n.tr(package.descriptionKey);
    final statusColor = installed
        ? theme.colorScheme.primary
        : theme.colorScheme.onSurfaceVariant;
    final statusText = installing
        ? l10n.tr('settings.deps.installing')
        : installed
        ? l10n.tr('settings.deps.installed')
        : l10n.tr('settings.deps.missing');
    return Container(
      key: ValueKey<String>('dep-row-${package.id}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: installed
              ? theme.colorScheme.primary.withValues(alpha: 0.35)
              : theme.colorScheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: installed
                      ? theme.colorScheme.primaryContainer
                      : theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _iconFor(package.id),
                  color: installed
                      ? theme.colorScheme.onPrimaryContainer
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(title, style: theme.textTheme.titleSmall),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          installed
                              ? Icons.check_circle_outline
                              : Icons.radio_button_unchecked,
                          size: 18,
                          color: statusColor,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            statusText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: statusColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (versions != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '${l10n.tr('settings.engines.version')}: $versions',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          error,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (!installed)
                OutlinedButton.icon(
                  key: ValueKey<String>('dep-install-${package.id}'),
                  onPressed: _busy || installing
                      ? null
                      : () => _installOne(package),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(l10n.tr('settings.deps.install')),
                ),
            ],
          ),
          if (installing) ...<Widget>[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: progress.fraction > 0 ? progress.fraction : null,
              borderRadius: BorderRadius.circular(4),
            ),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _stageLabel(progress.stage, l10n),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  '${(progress.fraction * 100).round()}%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  IconData _iconFor(String packageId) {
    switch (packageId) {
      case 'archive':
        return Icons.folder_zip_outlined;
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'graphics':
        return Icons.image_outlined;
      case 'media':
        return Icons.perm_media_outlined;
      case 'documents':
        return Icons.description_outlined;
      case 'markup':
        return Icons.article_outlined;
      case 'djvu':
        return Icons.menu_book_outlined;
      case 'ocr':
        return Icons.document_scanner_outlined;
      case 'speech':
        return Icons.mic_none_outlined;
      default:
        return Icons.extension_outlined;
    }
  }
}
