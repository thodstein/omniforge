import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import 'app_lock_controller.dart';

/// Экран блокировки: вход по PIN или биометрии.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  static const int _maxAttempts = 3;
  static const Duration _cooldown = Duration(seconds: 5);

  final TextEditingController _pinController = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  bool _biometricReady = false;
  bool _biometricChecked = false;
  int _attempts = 0;
  int _cooldownSeconds = 0;
  Timer? _cooldownTimer;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_initBiometrics());
    });
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _pinController.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  Future<void> _initBiometrics() async {
    final auth = ref.read(authServiceProvider);
    final availability = await auth.biometricAvailability();
    if (!mounted) return;
    setState(() {
      _biometricReady = availability.ready;
      _biometricChecked = true;
    });
    if (availability.ready) {
      await _unlockWithBiometrics();
    }
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() {
      _cooldownSeconds = _cooldown.inSeconds;
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _cooldownSeconds = _cooldownSeconds - 1;
        if (_cooldownSeconds <= 0) {
          _attempts = 0;
          timer.cancel();
        }
      });
    });
  }

  bool get _locked => _busy || _cooldownSeconds > 0;

  Future<void> _submitPin() async {
    if (_locked) return;
    final pin = _pinController.text.trim();
    if (pin.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await ref.read(appLockProvider.notifier).unlockWithPin(pin);
    if (!mounted) return;
    if (ok) {
      _pinController.clear();
      setState(() => _busy = false);
      return;
    }
    _attempts++;
    _pinController.clear();
    setState(() {
      _busy = false;
      if (_attempts >= _maxAttempts) {
        _error = context.tr('security.tooManyAttempts');
      } else {
        _error = context.tr('security.wrongPin');
      }
    });
    if (_attempts >= _maxAttempts) {
      _startCooldown();
    }
    _pinFocus.requestFocus();
  }

  Future<void> _unlockWithBiometrics() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await ref.read(appLockProvider.notifier).unlockWithBiometrics();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) {
        _error = context.tr('security.wrongPin');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.lock_outline,
                          size: 36,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.tr('security.lockTitle'),
                        style: theme.textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        l10n.tr('security.lockSubtitle'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _pinController,
                        focusNode: _pinFocus,
                        autofocus: true,
                        enabled: !_locked,
                        obscureText: _obscure,
                        keyboardType: TextInputType.number,
                        maxLength: 12,
                        inputFormatters: <TextInputFormatter>[
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _submitPin(),
                        decoration: InputDecoration(
                          labelText: 'PIN',
                          counterText: '',
                          errorText: _error,
                          suffixIcon: IconButton(
                            tooltip: _obscure ? 'Показать PIN' : 'Скрыть PIN',
                            onPressed: () =>
                                setState(() => _obscure = !_obscure),
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _locked ? null : _submitPin,
                          icon: const Icon(Icons.lock_open),
                          label: Text(
                            _cooldownSeconds > 0
                                ? '${l10n.tr('security.tooManyAttempts')} ($_cooldownSeconds с)'
                                : l10n.tr('security.unlock'),
                          ),
                        ),
                      ),
                      if (_biometricChecked && _biometricReady) ...<Widget>[
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _locked ? null : _unlockWithBiometrics,
                            icon: const Icon(Icons.fingerprint),
                            label: Text(l10n.tr('security.useBiometrics')),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
