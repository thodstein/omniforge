import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/qr/qr_codec.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_config.dart';
import '../../integration/api/api_models.dart';
import '../../integration/api/api_providers.dart';
import '../../integration/api/api_tokens.dart';

/// Секция настроек «Локальный API»: состояние сервера, порт, LAN-режим,
/// токен доступа и управление жизненным циклом [ApiServerController].
class ApiSection extends ConsumerStatefulWidget {
  const ApiSection({super.key, this.pickDirectory});

  /// Точка подмены системного диалога выбора каталога в тестах.
  final Future<Uri?> Function()? pickDirectory;

  @override
  ConsumerState<ApiSection> createState() => _ApiSectionState();
}

class _ApiSectionState extends ConsumerState<ApiSection> {
  final TextEditingController _portController = TextEditingController();
  bool _portInitialized = false;
  bool _rootsInitialized = false;
  bool _applying = false;
  String? _portError;
  String? _actionError;
  List<String> _roots = <String>[];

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

  Future<void> _apply({bool? enabled, bool? allowLan, bool? tlsEnabled}) async {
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
            tlsEnabled: tlsEnabled,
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

  Future<void> _addAllowedRoot() async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    try {
      final uri = widget.pickDirectory != null
          ? await widget.pickDirectory!()
          : await FilePicker.pickDirectory(
              dialogTitle: l10n.tr('settings.api.allowedPickTitle'),
            );
      if (!mounted || uri == null) return;
      if (uri.scheme != 'file') {
        final message = l10n.tr('settings.api.allowedSchemeError');
        setState(() => _actionError = message);
        _showSnack(message);
        return;
      }
      final path = uri.toFilePath().trim();
      if (path.isEmpty) return;
      if (_roots.contains(path)) {
        _showSnack(l10n.tr('settings.api.allowedDuplicate'));
        return;
      }
      setState(() {
        _roots = <String>[..._roots, path];
        _actionError = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'settings.api.allowedPickError',
        params: <String, String>{'error': '$error'},
      );
      setState(() => _actionError = message);
      _showSnack(message);
    }
  }

  void _removeAllowedRoot(String path) {
    if (_applying) return;
    setState(() {
      _roots = _roots.where((item) => item != path).toList(growable: false);
      _actionError = null;
    });
  }

  Future<void> _saveAllowedRoots() async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _applying = true;
      _actionError = null;
    });
    try {
      await ref
          .read(apiServerControllerProvider.notifier)
          .setAllowedRoots(_roots);
      if (!mounted) return;
      final updated = ref.read(apiServerControllerProvider).asData?.value;
      setState(() {
        _applying = false;
        _roots = List<String>.of(updated?.allowedRoots ?? _roots);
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
        _showSnack(l10n.tr('settings.api.allowedSaved'));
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

  Future<void> _copyCertificate() async {
    if (_applying) return;
    final state = ref.read(apiServerControllerProvider).asData?.value;
    final pem = state?.tlsCertificatePem;
    if (pem == null || pem.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: pem));
      if (!mounted) return;
      _showSnack(l10n.tr('settings.api.tls.certCopied'));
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

  Future<void> _confirmRegenerateCertificate() async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('settings.api.tls.regenerateTitle')),
        content: Text(l10n.tr('settings.api.tls.regenerateMessage')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('api-tls-regenerate-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('settings.api.tls.regenerateConfirm')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _applying = true;
      _actionError = null;
    });
    try {
      await ref
          .read(apiServerControllerProvider.notifier)
          .regenerateTlsCertificate();
      if (!mounted) return;
      setState(() => _applying = false);
      final updated = ref.read(apiServerControllerProvider).asData?.value;
      if (updated?.error != null && updated!.error!.isNotEmpty) {
        _showSnack(
          l10n.tr(
            'settings.api.actionError',
            params: <String, String>{'error': updated.error!},
          ),
        );
      } else {
        _showSnack(l10n.tr('settings.api.tls.certRegenerated'));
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

  Future<void> _showTokenQrDialog(String token, {required String title}) async {
    if (token.isEmpty || !mounted) return;
    final l10n = AppLocalizations.of(context);
    final state = ref.read(apiServerControllerProvider).asData?.value;
    final String baseUrl;
    if (state != null && state.allowLan && state.lanUrls.isNotEmpty) {
      baseUrl = state.lanUrls.first;
    } else {
      baseUrl =
          state?.loopbackUrl ??
          'http://127.0.0.1:${state?.port ?? ApiSettingKeys.defaultPort}';
    }
    final payload = jsonEncode(<String, String>{
      'url': baseUrl,
      'token': token,
    });
    final bytes = QrCodec.encodePng(payload, scale: 6);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Image.memory(
                bytes,
                key: const ValueKey<String>('api-token-qr-image'),
                width: 220,
                height: 220,
                filterQuality: FilterQuality.none,
                semanticLabel: l10n.tr('settings.api.qr.semantic'),
              ),
              const SizedBox(height: 12),
              SelectableText(
                token,
                style: Theme.of(dialogContext).textTheme.bodySmall
                    ?.copyWith(fontFamily: 'monospace'),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr('settings.api.qr.hint'),
                style: Theme.of(dialogContext).textTheme.bodySmall?.copyWith(
                  color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: token))
                    .catchError((Object _) {}),
            child: Text(l10n.tr('settings.api.copyToken')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.tr('common.close')),
          ),
        ],
      ),
    );
  }

  Future<void> _createScopedToken() async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    final controller = TextEditingController();
    final selected = <String>{ApiScopes.readPresets};
    String? error;
    final result = await showDialog<({String label, List<String> scopes})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final theme = Theme.of(dialogContext);
          return AlertDialog(
            title: Text(l10n.tr('settings.api.scoped.createTitle')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextField(
                    key: const ValueKey<String>('api-scoped-label'),
                    controller: controller,
                    maxLength: 64,
                    decoration: InputDecoration(
                      labelText: l10n.tr('settings.api.scoped.label'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.tr('settings.api.scoped.scopes'),
                    style: theme.textTheme.labelLarge,
                  ),
                  for (final scope in ApiScopes.all)
                    CheckboxListTile(
                      key: ValueKey<String>('api-scoped-scope-$scope'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: selected.contains(scope),
                      title: Text(ApiScopes.describe(scope)),
                      subtitle: Text(
                        scope,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                      onChanged: (checked) {
                        setDialogState(() {
                          error = null;
                          if (checked == true) {
                            if (scope == ApiScopes.jobsAll) {
                              selected
                                ..clear()
                                ..add(ApiScopes.jobsAll);
                            } else {
                              selected.remove(ApiScopes.jobsAll);
                              selected.add(scope);
                            }
                          } else {
                            selected.remove(scope);
                          }
                        });
                      },
                    ),
                  if (error != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(l10n.tr('common.cancel')),
              ),
              FilledButton(
                key: const ValueKey<String>('api-scoped-create-confirm'),
                onPressed: () {
                  final label = controller.text.trim();
                  if (label.isEmpty) {
                    setDialogState(
                      () =>
                          error = l10n.tr('settings.api.scoped.labelRequired'),
                    );
                    return;
                  }
                  if (selected.isEmpty) {
                    setDialogState(
                      () =>
                          error = l10n.tr('settings.api.scoped.scopeRequired'),
                    );
                    return;
                  }
                  Navigator.of(dialogContext)
                      .pop((label: label, scopes: normalizeScopes(selected)));
                },
                child: Text(l10n.tr('settings.api.scoped.create')),
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    setState(() {
      _applying = true;
      _actionError = null;
    });
    try {
      final created = await ref
          .read(apiServerControllerProvider.notifier)
          .createScopedToken(label: result.label, scopes: result.scopes);
      if (!mounted) return;
      setState(() => _applying = false);
      _showSnack(l10n.tr('settings.api.scoped.created'));
      await _showTokenQrDialog(
        created.token,
        title: l10n.tr('settings.api.scoped.createdTitle'),
      );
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

  Future<void> _revokeScopedToken(ApiScopedToken token) async {
    if (_applying) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('settings.api.scoped.revokeTitle')),
        content: Text(
          l10n.tr(
            'settings.api.scoped.revokeMessage',
            params: <String, String>{'label': token.label},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('api-scoped-revoke-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('settings.api.scoped.revoke')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _applying = true;
      _actionError = null;
    });
    try {
      await ref
          .read(apiServerControllerProvider.notifier)
          .revokeScopedToken(token.id);
      if (!mounted) return;
      setState(() => _applying = false);
      _showSnack(l10n.tr('settings.api.scoped.revoked'));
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
    if (state != null && !_rootsInitialized) {
      _rootsInitialized = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _roots = List<String>.of(state.allowedRoots);
        });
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
        SwitchListTile(
          key: const ValueKey<String>('api-tls-switch'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.tr('settings.api.tls.enabled')),
          subtitle: Text(l10n.tr('settings.api.tls.enabledHint')),
          value: state.tlsEnabled,
          onChanged: busy ? null : (value) => _apply(tlsEnabled: value),
        ),
        if (state.tlsEnabled) ...<Widget>[
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.lock_outline,
                      color: theme.colorScheme.onSecondaryContainer,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.tr('settings.api.tls.certHint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                if (state.tlsFingerprint != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    l10n.tr('settings.api.tls.fingerprint'),
                    style: theme.textTheme.labelSmall,
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    state.tlsFingerprint!
                        .toUpperCase()
                        .replaceAllMapped(
                          RegExp(r'..'),
                          (match) => '${match.group(0)}:',
                        )
                        .replaceFirst(RegExp(r':$'), ''),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
                if (state.tlsSubjectAltNames.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    l10n.tr('settings.api.tls.sans'),
                    style: theme.textTheme.labelSmall,
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    state.tlsSubjectAltNames.join(', '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
                if (state.tlsNotAfter != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    l10n.tr(
                      'settings.api.tls.validUntil',
                      params: <String, String>{
                        'date': state.tlsNotAfter!
                            .toUtc()
                            .toIso8601String()
                            .substring(0, 10),
                      },
                    ),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                key: const ValueKey<String>('api-copy-cert-button'),
                onPressed: busy ? null : _copyCertificate,
                icon: const Icon(Icons.copy_outlined),
                label: Text(l10n.tr('settings.api.tls.copyCert')),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey<String>('api-regenerate-cert-button'),
                onPressed: busy ? null : _confirmRegenerateCertificate,
                icon: const Icon(Icons.autorenew),
                label: Text(l10n.tr('settings.api.tls.regenerate')),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
              ),
            ],
          ),
        ],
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
        const Divider(),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Icon(
              Icons.folder_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.tr('settings.api.allowedTitle'),
                style: theme.textTheme.titleSmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          l10n.tr('settings.api.allowedHint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (_roots.isEmpty)
          Container(
            key: const ValueKey<String>('api-allowed-empty-warning'),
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
                    l10n.tr('settings.api.allowedEmptyWarning'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          for (var i = 0; i < _roots.length; i++)
            Row(
              key: ValueKey<String>('api-allowed-item-$i'),
              children: <Widget>[
                Icon(
                  Icons.folder_open_outlined,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _roots[i],
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                IconButton(
                  key: ValueKey<String>('api-allowed-remove-$i'),
                  tooltip: l10n.tr('settings.api.allowedRemove'),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: busy ? null : () => _removeAllowedRoot(_roots[i]),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ],
            ),
        if (_roots.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              l10n.tr('settings.api.allowedEmpty'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const ValueKey<String>('api-allowed-add-button'),
              onPressed: busy ? null : _addAllowedRoot,
              icon: const Icon(Icons.create_new_folder_outlined),
              label: Text(l10n.tr('settings.api.allowedAdd')),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
            FilledButton.icon(
              key: const ValueKey<String>('api-allowed-save-button'),
              onPressed: busy ? null : _saveAllowedRoots,
              icon: const Icon(Icons.save_outlined),
              label: Text(l10n.tr('settings.api.allowedSave')),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ],
        ),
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
            OutlinedButton.icon(
              key: const ValueKey<String>('api-qr-token-button'),
              onPressed: state.token.isEmpty
                  ? null
                  : () => _showTokenQrDialog(
                      state.token,
                      title: l10n.tr('settings.api.qr.title'),
                    ),
              icon: const Icon(Icons.qr_code_2),
              label: Text(l10n.tr('settings.api.qr.show')),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ],
        ),
        const SizedBox(height: 16),
        const Divider(),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Icon(
              Icons.vpn_key_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.tr('settings.api.scoped.title'),
                style: theme.textTheme.labelLarge,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          l10n.tr('settings.api.scoped.hint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (state.scopedTokens.isEmpty)
          Text(
            l10n.tr('settings.api.scoped.empty'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          for (final token in state.scopedTokens)
            Container(
              key: ValueKey<String>('api-scoped-token-${token.id}'),
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(token.label, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    token.scopes.map(ApiScopes.describe).join(', '),
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    token.scopes.join(', '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: <Widget>[
                      TextButton.icon(
                        key: ValueKey<String>('api-scoped-qr-${token.id}'),
                        onPressed: () =>
                            _showTokenQrDialog(token.token, title: token.label),
                        icon: const Icon(Icons.qr_code_2, size: 18),
                        label: Text(l10n.tr('settings.api.qr.show')),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                      ),
                      TextButton.icon(
                        key: ValueKey<String>('api-scoped-revoke-${token.id}'),
                        onPressed: busy
                            ? null
                            : () => _revokeScopedToken(token),
                        icon: const Icon(Icons.delete_outline, size: 18),
                        label: Text(l10n.tr('settings.api.scoped.revoke')),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        const SizedBox(height: 4),
        OutlinedButton.icon(
          key: const ValueKey<String>('api-scoped-create-button'),
          onPressed: busy ? null : _createScopedToken,
          icon: const Icon(Icons.key_outlined),
          label: Text(l10n.tr('settings.api.scoped.create')),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
      ],
    );
  }
}
