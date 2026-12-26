import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_config.dart';
import '../../integration/api/api_models.dart';
import '../../integration/api/api_providers.dart';

/// Секция настроек «Локальный API»: состояние сервера, порт, LAN-режим,
/// токен доступа и управление жизненным циклом [ApiServerController].
class ApiSection extends ConsumerStatefulWidget {
  const ApiSection({super.key});

  @override
  ConsumerState<ApiSection> createState() => _ApiSectionState();
}

class _ApiSectionState extends ConsumerState<ApiSection> {
  final TextEditingController _portController = TextEditingController();
  bool _portInitialized = false;
  bool _applying = false;
  String? _portError;
  String? _actionError;

  @override
  void dispose() {
    _portController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _describeError(Object error, AppLocalizations l10n) {
    if (error is ApiServerException) return error.message;
    if (error is ApiConfigException) return error.message;
    if (error is ArgumentError) {
      final message = '${error.message ?? ''}'.trim();
      if (message.isNotEmpty) return message;
    }
    final text = '$error'.trim();
    return text.isEmpty ? l10n.tr('settings.api.invalidPort') : text;
  }

  Future<void> _apply({bool? enabled, bool? allowLan}) async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    final current = ref.read(apiServerControllerProvider).asData?.value;
    final rawPort = _portController.text.trim();
    final port = int.tryParse(rawPort);
    if (port == null ||
        port < ApiSettingKeys.minPort ||
        port > ApiSettingKeys.maxPort) {
      setState(() {
        _portError = l10n.tr('settings.api.invalidPort');
        _actionError = null;
      });
      return;
    }
    final targetEnabled = enabled ?? current?.enabled ?? false;
    final targetAllowLan = allowLan ?? current?.allowLan ?? false;
    setState(() {
      _portError = null;
      _actionError = null;
      _applying = true;
    });
    try {
      await ref
          .read(apiServerControllerProvider.notifier)
          .applyConfig(
            enabled: targetEnabled,
            allowLan: targetAllowLan,
            port: port,
          );
      if (!mounted) return;
      final updated = ref.read(apiServerControllerProvider).asData?.value;
      setState(() {
        _applying = false;
        _portController.text = '${updated?.port ?? port}';
      });
      final startError = updated?.error;
      if (startError != null && startError.isNotEmpty) {
        _showSnack(
          l10n.tr(
            'settings.api.actionError',
            params: <String, String>{'error': startError},
          ),
        );
      } else {
        _showSnack(l10n.tr('settings.api.updated'));
      }
    } on Object catch (error) {
      if (!mounted) return;
      final message = _describeError(error, l10n);
      setState(() {
        _applying = false;
        _actionError = message;
      });
      _showSnack(
        l10n.tr(
          'settings.api.actionError',
          params: <String, String>{'error': message},
        ),
      );
    }
  }

  Future<void> _refresh() async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      await ref.read(apiServerControllerProvider.notifier).refresh();
      if (!mounted) return;
      setState(() => _applying = false);
      final updated = ref.read(apiServerControllerProvider).asData?.value;
      if (updated != null && _portController.text.trim().isEmpty) {
        _portController.text = '${updated.port}';
      }
    } on Object catch (error) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() => _applying = false);
      _showSnack(
        l10n.tr(
          'settings.api.actionError',
          params: <String, String>{'error': _describeError(error, l10n)},
        ),
      );
    }
  }

  Future<void> _copyToken(String token) async {
    if (token.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: token));
      if (!mounted) return;
      _showSnack(l10n.tr('settings.api.tokenCopied'));
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'settings.api.copyError',
          params: <String, String>{'error': '$error'},
        ),
      );
    }
  }

  Future<void> _confirmRegenerate() async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('settings.api.regenerateTitle')),
        content: Text(l10n.tr('settings.api.regenerateMessage')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('settings.api.regenerateConfirm')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _applying = true;
      _portError = null;
      _actionError = null;
    });
    try {
      await ref.read(apiServerControllerProvider.notifier).regenerateToken();
      if (!mounted) return;
      setState(() => _applying = false);
      _showSnack(l10n.tr('settings.api.tokenRegenerated'));
    } on Object catch (error) {
      if (!mounted) return;
      final message = _describeError(error, l10n);
      setState(() {
        _applying = false;
        _actionError = message;
      });
      _showSnack(
        l10n.tr(
          'settings.api.actionError',
          params: <String, String>{'error': message},
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final stateAsync = ref.watch(apiServerControllerProvider);
    final state = stateAsync.asData?.value;
    if (state != null && !_portInitialized) {
      _portInitialized = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_portController.text.isEmpty) {
          _portController.text = '${state.port}';
        }
      });
    }
    final busy = _applying || (state?.busy ?? false);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.hub_outlined,
              title: l10n.tr('settings.api.title'),
              subtitle: l10n.tr('settings.api.subtitle'),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.tr('settings.api.description'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.tr(
                'settings.api.cliHint',
                params: <String, String>{
                  'url':
                      state?.loopbackUrl ??
                      'http://127.0.0.1:${state?.port ?? ApiSettingKeys.defaultPort}',
                },
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 12),
            const Divider(),
            const SizedBox(height: 8),
            stateAsync.when(
              loading: () => Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(l10n.tr('common.loading'))),
                ],
              ),
              error: (error, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.tr(
                      'settings.api.loadError',
                      params: <String, String>{
                        'error': _describeError(error, l10n),
                      },
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () =>
                        ref.invalidate(apiServerControllerProvider),
                    icon: const Icon(Icons.refresh),
                    label: Text(l10n.tr('common.retry')),
                  ),
                ],
              ),
              data: (value) =>
                  _buildContent(context, theme, l10n, value, busy: busy),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
    ApiServerState state, {
    required bool busy,
  }) {
    final Color statusColor;
    final IconData statusIcon;
    final String statusLabel;
    if (state.error != null && state.error!.isNotEmpty) {
      statusColor = theme.colorScheme.error;
      statusIcon = Icons.error_outline;
      statusLabel = l10n.tr('settings.api.status.error');
    } else if (state.running) {
      statusColor = theme.colorScheme.primary;
      statusIcon = Icons.check_circle_outline;
      statusLabel = l10n.tr('settings.api.status.running');
    } else {
      statusColor = theme.colorScheme.onSurfaceVariant;
      statusIcon = Icons.pause_circle_outline;
      statusLabel = l10n.tr('settings.api.status.stopped');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(statusIcon, color: statusColor, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${l10n.tr('settings.api.status')}: $statusLabel',
                style: theme.textTheme.titleSmall?.copyWith(color: statusColor),
              ),
            ),
          ],
        ),
        if (state.error != null && state.error!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  color: theme.colorScheme.onErrorContainer,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (busy) ...<Widget>[
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              const Icon(Icons.hourglass_empty, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(l10n.tr('settings.api.busy'))),
            ],
          ),
        ],
        if (state.running && state.loopbackUrl != null) ...<Widget>[
          const SizedBox(height: 12),
          Text(
            l10n.tr('settings.api.address'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 4),
          SelectableText(
            state.loopbackUrl!,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: 'monospace',
            ),
          ),
        ],
        if (state.running && state.allowLan) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            l10n.tr('settings.api.lanAddresses'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 4),
          if (state.lanUrls.isEmpty)
            Text(
              l10n.tr('settings.api.lanUrlsEmpty'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else
            for (final url in state.lanUrls)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: SelectableText(
                  url,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('settings.api.enabled')),
          subtitle: Text(l10n.tr('settings.api.enabledHint')),
          value: state.enabled,
          onChanged: busy ? null : (value) => _apply(enabled: value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('settings.api.allowLan')),
          subtitle: Text(l10n.tr('settings.api.allowLanHint')),
          value: state.allowLan,
          onChanged: busy ? null : (value) => _apply(allowLan: value),
        ),
        if (state.allowLan) ...<Widget>[
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.wifi_tethering,
                  color: theme.colorScheme.onTertiaryContainer,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tr('settings.api.lanWarning'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onTertiaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 220,
              child: TextField(
                key: const Key('api-port-field'),
                controller: _portController,
                enabled: !busy,
                keyboardType: TextInputType.number,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                ],
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.api.port'),
                  errorText: _portError,
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            FilledButton.icon(
              key: const Key('api-apply-button'),
              onPressed: busy ? null : () => _apply(),
              icon: const Icon(Icons.restart_alt),
              label: Text(l10n.tr('settings.api.apply')),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
            TextButton.icon(
              key: const Key('api-refresh-button'),
              onPressed: busy ? null : _refresh,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.tr('settings.api.refresh')),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          l10n.tr('settings.api.restartHint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (_actionError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _actionError!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
        const SizedBox(height: 16),
        const Divider(),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Icon(
              Icons.key_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.tr('settings.api.token'),
                style: theme.textTheme.labelLarge,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: SelectableText(
            state.token,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: 'monospace',
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.tr('settings.api.tokenHint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const Key('api-copy-token-button'),
              onPressed: state.token.isEmpty
                  ? null
                  : () => _copyToken(state.token),
              icon: const Icon(Icons.copy_outlined),
              label: Text(l10n.tr('settings.api.copyToken')),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
            OutlinedButton.icon(
              key: const Key('api-regenerate-token-button'),
              onPressed: busy ? null : _confirmRegenerate,
              icon: const Icon(Icons.autorenew),
              label: Text(l10n.tr('settings.api.regenerate')),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ],
        ),
      ],
    );
  }
}
