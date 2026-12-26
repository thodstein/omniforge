import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/storage/app_database.dart';
import '../../core/widgets/status_views.dart';
import '../../platform/windows_shell.dart';

/// Ключи настроек системной интеграции в `app_settings`.
abstract final class IntegrationKeys {
  static const String contextMenu = 'integration.contextMenu';
  static const String tray = 'integration.tray';
}

/// Секция настроек «Интеграция с системой»: контекстное меню Проводника
/// (топ-5 избранных пайплайнов) и значок в системном трее Windows; на других
/// платформах — пояснение о фоновом сервисе/плитке Android.
class IntegrationSection extends ConsumerStatefulWidget {
  const IntegrationSection({super.key});

  @override
  ConsumerState<IntegrationSection> createState() => _IntegrationSectionState();
}

class _IntegrationSectionState extends ConsumerState<IntegrationSection> {
  bool _loaded = false;
  bool _busy = false;
  bool _contextMenuEnabled = false;
  bool _trayEnabled = false;
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _describeError(Object error) {
    if (error is WindowsShellException) return error.message;
    if (error is PlatformException) {
      final message = (error.message ?? '').trim();
      return message.isEmpty
          ? 'Ошибка системной интеграции (${error.code})'
          : message;
    }
    if (error is ArgumentError) {
      final message = '${error.message ?? ''}'.trim();
      return message.isEmpty ? '$error' : message;
    }
    final text = '$error'.trim();
    return text.isEmpty ? 'неизвестная ошибка' : text;
  }

  Future<void> _load() async {
    try {
      final database = await ref.read(databaseProvider.future);
      final contextMenu = await database.getSetting(
        IntegrationKeys.contextMenu,
      );
      final tray = await database.getSetting(IntegrationKeys.tray);
      if (!mounted) return;
      setState(() {
        _contextMenuEnabled = contextMenu == 'true';
        _trayEnabled = tray == 'true';
        _loadError = null;
        _loaded = true;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error;
        _loaded = true;
      });
    }
  }

  List<PipelineMenuItem> _menuItems(List<Pipeline> favorites) {
    return <PipelineMenuItem>[
      for (final pipeline in favorites)
        PipelineMenuItem(id: pipeline.id, title: pipeline.name),
    ];
  }

  Future<void> _registerFromFavorites() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final shell = ref.read(windowsShellProvider);
    setState(() => _busy = true);
    try {
      final database = await ref.read(databaseProvider.future);
      final favorites = await database.favoritePipelines(limit: 5);
      if (!mounted) return;
      if (favorites.isEmpty) {
        setState(() => _busy = false);
        _showSnack(l10n.tr('settings.integration.contextMenuEmpty'));
        return;
      }
      final items = _menuItems(favorites);
      await shell.registerContextMenu(items);
      await database.setSetting(IntegrationKeys.contextMenu, 'true');
      if (!mounted) return;
      setState(() {
        _contextMenuEnabled = true;
        _busy = false;
      });
      _showSnack(
        l10n.tr(
          'settings.integration.contextMenuUpdated',
          params: <String, String>{'count': '${items.length}'},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'settings.integration.contextMenuError',
          params: <String, String>{'error': _describeError(error)},
        ),
      );
    }
  }

  Future<void> _clearContextMenu() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final shell = ref.read(windowsShellProvider);
    setState(() => _busy = true);
    try {
      await shell.clearContextMenu();
      final database = await ref.read(databaseProvider.future);
      await database.setSetting(IntegrationKeys.contextMenu, 'false');
      if (!mounted) return;
      setState(() {
        _contextMenuEnabled = false;
        _busy = false;
      });
      _showSnack(l10n.tr('settings.integration.contextMenuDisabled'));
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'settings.integration.contextMenuError',
          params: <String, String>{'error': _describeError(error)},
        ),
      );
    }
  }

  Future<void> _setContextMenu(bool value) async {
    if (value) {
      await _registerFromFavorites();
    } else {
      await _clearContextMenu();
    }
  }

  Future<void> _setTray(bool value) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final shell = ref.read(windowsShellProvider);
    setState(() => _busy = true);
    try {
      final result = await shell.setTrayEnabled(
        enabled: value,
        tooltip: 'OmniForge',
      );
      if (!result.ok || result.enabled != value) {
        final message = (result.message ?? '').trim();
        throw WindowsShellException(
          'TRAY_ERROR',
          message.isEmpty
              ? l10n.tr('settings.integration.trayUnavailable')
              : message,
        );
      }
      final database = await ref.read(databaseProvider.future);
      await database.setSetting(IntegrationKeys.tray, value ? 'true' : 'false');
      if (!mounted) return;
      setState(() {
        _trayEnabled = value;
        _busy = false;
      });
      _showSnack(
        l10n.tr(
          value
              ? 'settings.integration.trayOn'
              : 'settings.integration.trayOff',
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(
        l10n.tr(
          'settings.integration.trayError',
          params: <String, String>{'error': _describeError(error)},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final shell = ref.watch(windowsShellProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.extension_outlined,
              title: l10n.tr('settings.integration.title'),
              subtitle: l10n.tr('settings.integration.subtitle'),
            ),
            const SizedBox(height: 12),
            if (!shell.isSupported)
              Text(
                l10n.tr(
                  Platform.isAndroid
                      ? 'settings.integration.androidNote'
                      : 'settings.integration.windowsOnly',
                ),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else if (_loadError != null)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.tr(
                      'settings.integration.loadError',
                      params: <String, String>{
                        'error': _describeError(_loadError!),
                      },
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.tr('common.retry')),
                  ),
                ],
              )
            else if (!_loaded)
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Text(l10n.tr('common.loading')),
                ],
              )
            else ...<Widget>[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('settings.integration.contextMenu')),
                subtitle: Text(l10n.tr('settings.integration.contextMenuHint')),
                value: _contextMenuEnabled,
                onChanged: _busy ? null : _setContextMenu,
              ),
              Padding(
                padding: const EdgeInsets.only(left: 0),
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _registerFromFavorites,
                  icon: const Icon(Icons.refresh),
                  label: Text(l10n.tr('settings.integration.refreshMenu')),
                ),
              ),
              const SizedBox(height: 8),
              const Divider(),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('settings.integration.tray')),
                subtitle: Text(l10n.tr('settings.integration.trayHint')),
                value: _trayEnabled,
                onChanged: _busy ? null : _setTray,
              ),
              if (_busy)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: <Widget>[
                      const Icon(Icons.hourglass_empty, size: 18),
                      const SizedBox(width: 8),
                      Text(l10n.tr('settings.integration.busy')),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
