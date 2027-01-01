import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/deps/dependency_catalog.dart';
import '../../core/deps/dependency_installer.dart';
import '../../core/deps/dependency_manifest.dart';
import '../../core/error/app_exception.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/process/cancellation.dart';
import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import '../../core/widgets/status_views.dart';
import '../../engines/base_engine.dart';

/// Переводит ошибку установки компонента в понятное пользователю сообщение.
///
/// Известные исключения сопоставляются с локализованными строками; сообщения
/// [DependencyException] уже написаны по-русски и показываются как есть без
/// технических стеков и сырых `Exception.toString()`.
String describeDependencyInstallError(AppLocalizations l10n, Object error) {
  if (error is DependencyException) {
    final message = error.message.trim();
    return message.isEmpty ? l10n.tr('settings.deps.error.generic') : message;
  }
  if (error is CancelledException) {
    return l10n.tr('settings.deps.cancelled');
  }
  if (error is TimeoutException) {
    return l10n.tr('settings.deps.error.timeout');
  }
  if (error is SocketException ||
      error is HandshakeException ||
      error is HttpException) {
    return l10n.tr('settings.deps.error.network');
  }
  if (error is FileSystemException) {
    final detail = (error.osError?.message ?? error.message).trim();
    return l10n.tr(
      'settings.deps.error.disk',
      params: <String, String>{
        'error': detail.isEmpty ? l10n.tr('common.error') : detail,
      },
    );
  }
  if (error is FormatException) {
    return l10n.tr('settings.deps.error.corrupt');
  }
  return l10n.tr('settings.deps.error.generic');
}

/// Секция «Компоненты»: нейтральные названия зависимостей, health-check и
/// установка из нашего репозитория по кнопкам «Установить» / «Установить все»
/// с отменой и прогрессом только для устанавливаемого сейчас компонента.
class EnginesSection extends ConsumerStatefulWidget {
  const EnginesSection({super.key});

  @override
  ConsumerState<EnginesSection> createState() => _EnginesSectionState();
}

class _EnginesSectionState extends ConsumerState<EnginesSection> {
  /// Прогресс только активного компонента (в пакетном режиме — один).
  final Map<String, DependencyInstallProgress> _progress =
      <String, DependencyInstallProgress>{};
  final Map<String, String> _errors = <String, String>{};
  final Set<String> _queued = <String>{};
  final Set<String> _completed = <String>{};
  bool _batchBusy = false;
  bool _singleBusy = false;
  bool _cancelling = false;
  CancellationToken? _cancelToken;

  bool get _busy => _batchBusy || _singleBusy;

  @override
  void dispose() {
    _cancelToken?.cancel('Раздел настроек закрыт');
    super.dispose();
  }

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

  void _cancelInstallation() {
    final token = _cancelToken;
    if (token == null || _cancelling) return;
    setState(() => _cancelling = true);
    token.cancel('Отменено пользователем');
  }

  void _resetInstallState() {
    _progress.clear();
    _queued.clear();
    _completed.clear();
    _cancelToken = null;
    _cancelling = false;
    _batchBusy = false;
    _singleBusy = false;
  }

  Future<void> _installOne(DependencyPackage package) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final token = CancellationToken();
    setState(() {
      _singleBusy = true;
      _cancelToken = token;
      _cancelling = false;
      _errors.remove(package.id);
      _queued.clear();
      _completed.clear();
      _progress
        ..clear()
        ..[package.id] = DependencyInstallProgress(
          packageId: package.id,
          stage: DependencyInstallStage.manifest,
        );
    });
    try {
      final installer = ref.read(dependencyInstallerProvider);
      await installer.installPackage(
        package,
        cancel: token,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _progress
              ..clear()
              ..[package.id] = progress;
          });
        },
      );
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      setState(() {
        _resetInstallState();
      });
      _showSnack(
        l10n.tr(
          'settings.deps.installSuccess',
          params: <String, String>{'name': l10n.tr(package.titleKey)},
        ),
      );
    } on CancelledException {
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      setState(_resetInstallState);
      _showSnack(l10n.tr('settings.deps.cancelled'));
    } on Object catch (error) {
      if (!mounted) return;
      final message = describeDependencyInstallError(l10n, error);
      setState(() {
        _resetInstallState();
        _errors[package.id] = message;
      });
      _showSnack(
        l10n.tr(
          'settings.deps.installError',
          params: <String, String>{'error': message},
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
    final token = CancellationToken();
    setState(() {
      _batchBusy = true;
      _cancelToken = token;
      _cancelling = false;
      _errors.clear();
      _progress.clear();
      _completed.clear();
      _queued
        ..clear()
        ..addAll(missing.map((package) => package.id));
    });
    try {
      final installer = ref.read(dependencyInstallerProvider);
      final result = await installer.installAll(
        missing,
        cancel: token,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            if (progress.stage == DependencyInstallStage.done) {
              _completed.add(progress.packageId);
              _queued.remove(progress.packageId);
              _progress.remove(progress.packageId);
            } else {
              _queued.remove(progress.packageId);
              _progress
                ..clear()
                ..[progress.packageId] = progress;
            }
          });
        },
      );
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      if (token.isCancelled) {
        setState(_resetInstallState);
        _showSnack(l10n.tr('settings.deps.cancelled'));
        return;
      }
      setState(() {
        _resetInstallState();
        for (final entry in result.failures.entries) {
          _errors[entry.key] = describeDependencyInstallError(
            l10n,
            entry.value,
          );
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
    } on CancelledException {
      if (!mounted) return;
      ref.invalidate(engineHealthProvider);
      setState(_resetInstallState);
      _showSnack(l10n.tr('settings.deps.cancelled'));
    } on Object catch (error) {
      if (!mounted) return;
      final message = describeDependencyInstallError(l10n, error);
      setState(_resetInstallState);
      _showSnack(
        l10n.tr(
          'settings.deps.installError',
          params: <String, String>{'error': message},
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
                  onPressed: _busy
                      ? null
                      : () => ref.invalidate(engineHealthProvider),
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
                    Text(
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
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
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
                        if (_busy)
                          OutlinedButton.icon(
                            key: const ValueKey<String>('deps-cancel-button'),
                            onPressed: _cancelling ? null : _cancelInstallation,
                            icon: const Icon(Icons.cancel_outlined, size: 18),
                            label: Text(l10n.tr('settings.deps.cancel')),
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
    final tokens = context.omniTokens;
    final scheme = theme.colorScheme;
    final progress = _progress[package.id];
    final installing = progress != null;
    final queued = _queued.contains(package.id);
    final completed = _completed.contains(package.id);
    final isReady = installed || completed;
    final error = _errors[package.id];
    final versions = _versionsFor(package, healths);
    final title = l10n.tr(package.titleKey);
    final description = l10n.tr(package.descriptionKey);
    final statusText = installing
        ? l10n.tr('settings.deps.installing')
        : queued
        ? l10n.tr('settings.deps.queued')
        : isReady
        ? l10n.tr('settings.deps.installed')
        : l10n.tr('settings.deps.missing');
    final statusTone = installing
        ? PillTone.primary
        : queued
        ? PillTone.neutral
        : isReady
        ? PillTone.confirmed
        : PillTone.neutral;
    final statusIcon = installing
        ? Icons.downloading
        : queued
        ? Icons.schedule
        : isReady
        ? Icons.check_circle_outline
        : Icons.radio_button_unchecked;
    return Semantics(
      container: true,
      child: Container(
        key: ValueKey<String>('dep-row-${package.id}'),
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
          border: Border.all(
            color: isReady ? tokens.confirmed : scheme.outline,
            width: isReady ? 1.6 : 1,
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
                    color: isReady
                        ? tokens.confirmedContainer
                        : scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    _iconFor(package.id),
                    color: isReady ? tokens.confirmed : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(title, style: theme.textTheme.titleSmall),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: OmniSpace.sm,
                        runSpacing: OmniSpace.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          StatusPill(
                            key: ValueKey<String>('dep-status-${package.id}'),
                            label: statusText,
                            icon: statusIcon,
                            tone: statusTone,
                          ),
                          if (versions != null)
                            Text(
                              '${l10n.tr('settings.engines.version')}: $versions',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        description,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            error,
                            key: ValueKey<String>('dep-error-${package.id}'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!isReady) ...<Widget>[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    key: ValueKey<String>('dep-install-${package.id}'),
                    onPressed: _busy || installing || queued
                        ? null
                        : () => _installOne(package),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text(l10n.tr('settings.deps.install')),
                  ),
                ],
              ],
            ),
            if (installing) ...<Widget>[
              const SizedBox(height: 8),
              Semantics(
                label:
                    '${l10n.tr('settings.deps.installing')} '
                    '${_stageLabel(progress.stage, l10n)} '
                    '${(progress.fraction * 100).round()}%',
                excludeSemantics: true,
                child: LinearProgressIndicator(
                  key: ValueKey<String>('dep-progress-${package.id}'),
                  value: progress.fraction > 0 ? progress.fraction : null,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _stageLabel(progress.stage, l10n),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Text(
                    '${(progress.fraction * 100).round()}%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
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
