import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/logging/app_logger.dart';
import '../../core/providers.dart';
import '../../core/widgets/status_views.dart';
import '../../integration/api/api_providers.dart';
import '../../integration/api/webhooks.dart';

/// Секция настроек «Локальные webhooks»: список loopback-подписок на события
/// завершения заданий (`INTEGRATION_API.md` §2.5).
class WebhooksSection extends ConsumerStatefulWidget {
  const WebhooksSection({super.key});

  @override
  ConsumerState<WebhooksSection> createState() => _WebhooksSectionState();
}

class _WebhooksSectionState extends ConsumerState<WebhooksSection> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _secretController = TextEditingController();
  List<WebhookSubscription> _subscriptions = const <WebhookSubscription>[];
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final database = await ref.read(databaseProvider.future);
      final raw = await database.getSetting(WebhookSettingKeys.subscriptions);
      if (!mounted) return;
      setState(() {
        _subscriptions = parseWebhookSubscriptions(raw);
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _persist(List<WebhookSubscription> updated) async {
    final database = await ref.read(databaseProvider.future);
    await database.setSetting(
      WebhookSettingKeys.subscriptions,
      encodeWebhookSubscriptions(updated),
    );
    if (updated.isNotEmpty) {
      // Диспетчер стартует при первом сохранении webhooks (если ещё не запущен).
      unawaited(
        ref
            .read(webhookDispatcherProvider.future)
            .then<void>(
              (_) {},
              onError: (Object error) {
                AppLogger.warn(
                  'webhooks',
                  'Не удалось запустить диспетчер webhooks: '
                      '${error.runtimeType}',
                );
              },
            ),
      );
    }
    if (!mounted) return;
    setState(
      () => _subscriptions = List<WebhookSubscription>.unmodifiable(updated),
    );
  }

  Future<void> _add() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final url = _urlController.text.trim();
    final secret = _secretController.text.trim();
    final WebhookSubscription subscription;
    try {
      subscription = WebhookSubscription.create(url: url, secret: secret);
    } on WebhookConfigException catch (error) {
      setState(() => _actionError = error.message);
      _showSnack(error.message);
      return;
    }
    if (_subscriptions.length >= kMaxWebhooks) {
      final message = l10n.tr(
        'settings.webhooks.limit',
        params: <String, String>{'max': '$kMaxWebhooks'},
      );
      setState(() => _actionError = message);
      _showSnack(message);
      return;
    }
    if (_subscriptions.any((item) => item.url == subscription.url)) {
      final message = l10n.tr('settings.webhooks.duplicate');
      setState(() => _actionError = message);
      _showSnack(message);
      return;
    }
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await _persist(<WebhookSubscription>[..._subscriptions, subscription]);
      if (!mounted) return;
      _urlController.clear();
      _secretController.clear();
      setState(() => _busy = false);
      _showSnack(l10n.tr('settings.webhooks.added'));
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'settings.webhooks.saveError',
        params: <String, String>{'error': '$error'},
      );
      setState(() {
        _busy = false;
        _actionError = message;
      });
      _showSnack(message);
    }
  }

  Future<void> _toggle(WebhookSubscription target, bool enabled) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await _persist(<WebhookSubscription>[
        for (final item in _subscriptions)
          if (item.id == target.id) item.copyWith(enabled: enabled) else item,
      ]);
      if (!mounted) return;
      setState(() => _busy = false);
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'settings.webhooks.saveError',
        params: <String, String>{'error': '$error'},
      );
      setState(() {
        _busy = false;
        _actionError = message;
      });
      _showSnack(message);
    }
  }

  Future<void> _remove(WebhookSubscription target) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      await _persist(
        _subscriptions
            .where((item) => item.id != target.id)
            .toList(growable: false),
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(l10n.tr('settings.webhooks.removed'));
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'settings.webhooks.saveError',
        params: <String, String>{'error': '$error'},
      );
      setState(() {
        _busy = false;
        _actionError = message;
      });
      _showSnack(message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.webhook_outlined,
              title: l10n.tr('settings.webhooks.title'),
              subtitle: l10n.tr('settings.webhooks.subtitle'),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.tr('settings.webhooks.description'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            if (_loading)
              Row(
                children: <Widget>[
                  const Icon(Icons.hourglass_empty, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(l10n.tr('common.loading'))),
                ],
              )
            else if (_loadError != null)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.tr(
                      'settings.webhooks.loadError',
                      params: <String, String>{'error': _loadError!},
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
            else ...<Widget>[
              if (_subscriptions.isEmpty)
                Text(
                  l10n.tr('settings.webhooks.empty'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              else
                for (final subscription in _subscriptions)
                  Container(
                    key: ValueKey<String>('webhook-${subscription.id}'),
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
                        Text(
                          subscription.url,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.tr(
                            subscription.hasSecret
                                ? 'settings.webhooks.secretSet'
                                : 'settings.webhooks.secretEmpty',
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                l10n.tr('settings.webhooks.enabled'),
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            Switch(
                              key: ValueKey<String>(
                                'webhook-enabled-${subscription.id}',
                              ),
                              value: subscription.enabled,
                              onChanged: _busy
                                  ? null
                                  : (value) => _toggle(subscription, value),
                            ),
                            IconButton(
                              key: ValueKey<String>(
                                'webhook-remove-${subscription.id}',
                              ),
                              tooltip: l10n.tr('settings.webhooks.remove'),
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
                              onPressed: _busy
                                  ? null
                                  : () => _remove(subscription),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              const SizedBox(height: 8),
              const Divider(),
              const SizedBox(height: 8),
              Text(
                l10n.tr('settings.webhooks.addTitle'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey<String>('webhook-url-field'),
                controller: _urlController,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.webhooks.urlLabel'),
                  hintText: 'http://127.0.0.1:8080/hook',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey<String>('webhook-secret-field'),
                controller: _secretController,
                enabled: !_busy,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('settings.webhooks.secretLabel'),
                  border: const OutlineInputBorder(),
                  isDense: true,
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
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey<String>('webhook-add-button'),
                onPressed: _busy ? null : _add,
                icon: const Icon(Icons.add),
                label: Text(l10n.tr('settings.webhooks.add')),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
