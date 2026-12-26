import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/app_exception.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';

/// Диалог установки/смены PIN-кода. Возвращает `true`, если PIN сохранён.
class PinDialog extends ConsumerStatefulWidget {
  const PinDialog({super.key});

  @override
  ConsumerState<PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends ConsumerState<PinDialog> {
  final TextEditingController _current = TextEditingController();
  final TextEditingController _first = TextEditingController();
  final TextEditingController _second = TextEditingController();
  bool _hasExistingPin = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  Future<void> _loadExisting() async {
    final exists = await ref.read(authServiceProvider).isPinConfigured();
    if (!mounted) return;
    setState(() => _hasExistingPin = exists);
  }

  @override
  void dispose() {
    _current.dispose();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final auth = ref.read(authServiceProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_hasExistingPin) {
        final ok = await auth.verifyPin(_current.text.trim());
        if (!ok) {
          setState(() {
            _busy = false;
            _error = context.tr('security.pinInvalid');
          });
          return;
        }
      }
      final first = _first.text.trim();
      final second = _second.text.trim();
      if (first != second) {
        setState(() {
          _busy = false;
          _error = context.tr('security.pinMismatch');
        });
        return;
      }
      await auth.setPin(first);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on AuthException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    return AlertDialog(
      title: Text(l10n.tr('security.pinDialogTitle')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (_hasExistingPin) ...<Widget>[
              TextField(
                controller: _current,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 12,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                ],
                decoration: InputDecoration(
                  labelText: l10n.tr('security.pinDialogCurrent'),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _first,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 12,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
              ],
              decoration: InputDecoration(
                labelText: l10n.tr('security.pinDialogNew'),
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _second,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 12,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
              ],
              decoration: InputDecoration(
                labelText: l10n.tr('security.pinDialogRepeat'),
                counterText: '',
              ),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.error_outline,
                    size: 18,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(l10n.tr('common.save')),
        ),
      ],
    );
  }
}
