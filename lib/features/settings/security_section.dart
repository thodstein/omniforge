import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/security/auth_service.dart';
import '../../core/widgets/status_views.dart';
import '../security/app_lock_controller.dart';
import '../security/pin_dialog.dart';
import 'settings_controller.dart';

/// Секция «Безопасность»: PIN-код, запрос PIN при запуске, биометрия.
class SecuritySection extends ConsumerStatefulWidget {
  const SecuritySection({super.key});

  @override
  ConsumerState<SecuritySection> createState() => _SecuritySectionState();
}

class _SecuritySectionState extends ConsumerState<SecuritySection> {
  bool _pinConfigured = false;
  bool _loaded = false;
  BiometricAvailability _biometric = const BiometricAvailability.unsupported();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reload();
    });
  }

  Future<void> _reload() async {
    final auth = ref.read(authServiceProvider);
    final hasPin = await auth.isPinConfigured();
    final biometric = await auth.biometricAvailability();
    if (!mounted) return;
    setState(() {
      _pinConfigured = hasPin;
      _biometric = biometric;
      _loaded = true;
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editPin() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => const PinDialog(),
    );
    if (saved == true) {
      if (!mounted) return;
      await ref.read(appLockProvider.notifier).refresh();
      await _reload();
      if (!mounted) return;
      _showMessage(context.tr('security.pinSaved'));
    }
  }

  Future<void> _removePin() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('security.removePin')),
        content: Text(context.tr('security.pinNotSet')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(authServiceProvider).clearPin();
    await ref.read(settingsProvider.notifier).setRequirePinOnStart(false);
    if (!mounted) return;
    await ref.read(appLockProvider.notifier).refresh();
    await _reload();
    if (!mounted) return;
    _showMessage(context.tr('security.pinRemoved'));
  }

  Future<void> _testBiometrics() async {
    final ok = await ref
        .read(authServiceProvider)
        .authenticateWithBiometrics('Проверка биометрии OmniForge');
    if (!mounted) return;
    _showMessage(context.tr(ok ? 'security.bioSuccess' : 'security.bioFailed'));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    final settings = ref.watch(settingsProvider).asData?.value;
    final requirePin = settings?.requirePinOnStart ?? false;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SectionHeader(
              icon: Icons.shield_outlined,
              title: l10n.tr('security.title'),
            ),
            const SizedBox(height: 12),
            if (!_loaded)
              const LinearProgressIndicator()
            else ...<Widget>[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _pinConfigured
                      ? Icons.lock_outline
                      : Icons.lock_open_outlined,
                ),
                title: Text(
                  l10n.tr(
                    _pinConfigured ? 'security.pinSet' : 'security.pinNotSet',
                  ),
                ),
                subtitle: const Text('PBKDF2-HMAC-SHA256 · 210 000 итераций'),
                trailing: Wrap(
                  spacing: 8,
                  children: <Widget>[
                    if (_pinConfigured)
                      OutlinedButton(
                        onPressed: _removePin,
                        child: Text(l10n.tr('security.removePin')),
                      ),
                    FilledButton(
                      onPressed: _editPin,
                      child: Text(
                        l10n.tr(
                          _pinConfigured
                              ? 'security.changePin'
                              : 'security.setPin',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('security.requireOnStart')),
                subtitle: _pinConfigured
                    ? null
                    : Text(
                        l10n.tr('security.pinNotSet'),
                        style: theme.textTheme.bodySmall,
                      ),
                value: requirePin && _pinConfigured,
                onChanged: _pinConfigured
                    ? (value) async {
                        await ref
                            .read(settingsProvider.notifier)
                            .setRequirePinOnStart(value);
                        await ref.read(appLockProvider.notifier).refresh();
                      }
                    : null,
              ),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.fingerprint),
                title: Text(l10n.tr('security.biometrics')),
                subtitle: Text(
                  l10n.tr(
                    _biometric.ready
                        ? 'security.bioAvailable'
                        : 'security.bioUnavailable',
                  ),
                ),
                trailing: OutlinedButton(
                  onPressed: _biometric.ready ? _testBiometrics : null,
                  child: Text(l10n.tr('security.bioTest')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
