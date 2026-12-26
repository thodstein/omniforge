import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/providers.dart';
import '../../core/security/secure_cards_service.dart';
import '../../core/widgets/status_views.dart';

const List<String> _kindValues = <String>[
  'person',
  'company',
  'bank',
  'custom',
];

String _kindLabelKey(String kind) => switch (kind) {
  'person' => 'cards.kind.person',
  'company' => 'cards.kind.company',
  'bank' => 'cards.kind.bank',
  _ => 'cards.kind.custom',
};

class _CardDraft {
  const _CardDraft({
    required this.title,
    required this.kind,
    required this.fields,
  });

  final String title;
  final String kind;
  final Map<String, String> fields;
}

/// Экран защищённых карточек реквизитов: список, добавление, изменение и
/// удаление. Поля хранятся в БД только в зашифрованном виде (AES-256-GCM).
class SecureCardsScreen extends ConsumerStatefulWidget {
  const SecureCardsScreen({super.key});

  @override
  ConsumerState<SecureCardsScreen> createState() => _SecureCardsScreenState();
}

class _SecureCardsScreenState extends ConsumerState<SecureCardsScreen> {
  SecureCardsService? _service;
  List<SecureCardData>? _cards;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<SecureCardsService> _resolveService() async {
    final existing = _service;
    if (existing != null) return existing;
    final service = await ref.read(secureCardsServiceProvider.future);
    _service = service;
    return service;
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final service = await _resolveService();
      final list = await service.listCards();
      if (!mounted) return;
      setState(() {
        _cards = list;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openEditor([SecureCardData? existing]) async {
    final l10n = AppLocalizations.of(context);
    final draft = await showDialog<_CardDraft>(
      context: context,
      builder: (_) => _CardEditorDialog(existing: existing),
    );
    if (draft == null || !mounted) return;
    try {
      final service = await _resolveService();
      await service.saveCard(
        id: existing?.id,
        title: draft.title,
        kind: draft.kind,
        fields: draft.fields,
      );
      if (!mounted) return;
      _showSnack(l10n.tr('cards.saved'));
      await _load();
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr('cards.saveError', params: <String, String>{'error': '$error'}),
      );
    }
  }

  Future<void> _delete(SecureCardData card) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.tr('cards.delete')),
        content: Text(
          l10n.tr(
            'cards.deleteConfirm',
            params: <String, String>{'title': card.title},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final service = await _resolveService();
      await service.deleteCard(card.id);
      if (!mounted) return;
      _showSnack(l10n.tr('cards.deleted'));
      await _load();
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr('cards.loadError', params: <String, String>{'error': '$error'}),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final theme = Theme.of(context);
    final cards = _cards;
    Widget body;
    if (_loading && cards == null) {
      body = LoadingState(label: l10n.tr('common.loading'));
    } else if (_error != null && cards == null) {
      body = ErrorState(
        message: l10n.tr(
          'cards.loadError',
          params: <String, String>{'error': _error!},
        ),
        onRetry: _load,
      );
    } else if (cards == null || cards.isEmpty) {
      body = EmptyState(
        icon: Icons.credit_card_outlined,
        title: l10n.tr('cards.empty'),
        message: l10n.tr('cards.emptyHint'),
        action: FilledButton.icon(
          onPressed: () => _openEditor(),
          icon: const Icon(Icons.add),
          label: Text(l10n.tr('cards.add')),
        ),
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: <Widget>[
            Card(
              color: theme.colorScheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.lock_outline,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.tr('cards.encryptedHint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final card in cards)
              Card(
                key: ValueKey<String>('secure-card-${card.id}'),
                margin: const EdgeInsets.only(bottom: 10),
                clipBehavior: Clip.antiAlias,
                child: ExpansionTile(
                  leading: CircleAvatar(
                    child: Icon(
                      card.kind == 'company'
                          ? Icons.business_outlined
                          : card.kind == 'bank'
                          ? Icons.account_balance_outlined
                          : Icons.person_outline,
                    ),
                  ),
                  title: Text(card.title),
                  subtitle: Text(
                    '${l10n.tr(_kindLabelKey(card.kind))} · '
                    '${l10n.tr('cards.fieldCount', params: <String, String>{'count': '${card.fields.length}'})}',
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    for (final entry in card.fields.entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            SizedBox(
                              width: 150,
                              child: Text(
                                entry.key,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Expanded(
                              child: SelectableText(
                                entry.value,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: () => _openEditor(card),
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(l10n.tr('cards.edit')),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: () => _delete(card),
                          icon: const Icon(Icons.delete_outline),
                          label: Text(l10n.tr('cards.delete')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('cards.title'))),
      floatingActionButton: cards != null && cards.isNotEmpty
          ? FloatingActionButton.extended(
              onPressed: () => _openEditor(),
              icon: const Icon(Icons.add),
              label: Text(l10n.tr('cards.add')),
            )
          : null,
      body: body,
    );
  }
}

class _FieldRow {
  _FieldRow({String key = '', String value = ''})
    : keyController = TextEditingController(text: key),
      valueController = TextEditingController(text: value);

  final TextEditingController keyController;
  final TextEditingController valueController;

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

class _CardEditorDialog extends StatefulWidget {
  const _CardEditorDialog({this.existing});

  final SecureCardData? existing;

  @override
  State<_CardEditorDialog> createState() => _CardEditorDialogState();
}

class _CardEditorDialogState extends State<_CardEditorDialog> {
  late TextEditingController _titleController;
  late String _kind;
  final List<_FieldRow> _rows = <_FieldRow>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _titleController = TextEditingController(text: existing?.title ?? '');
    _kind = existing?.kind ?? 'person';
    if (!_kindValues.contains(_kind)) _kind = 'custom';
    if (existing != null && existing.fields.isNotEmpty) {
      for (final entry in existing.fields.entries) {
        _rows.add(_FieldRow(key: entry.key, value: entry.value));
      }
    } else {
      _rows.add(_FieldRow(key: 'full_name'));
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  void _addRow() {
    setState(() => _rows.add(_FieldRow()));
  }

  void _removeRow(int index) {
    setState(() {
      final removed = _rows.removeAt(index);
      removed.dispose();
    });
  }

  void _submit() {
    final l10n = AppLocalizations.of(context);
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = l10n.tr('cards.titleRequired'));
      return;
    }
    final fields = <String, String>{};
    for (final row in _rows) {
      final key = row.keyController.text.trim();
      final value = row.valueController.text.trim();
      if (key.isEmpty && value.isEmpty) continue;
      if (key.isEmpty) {
        setState(() => _error = l10n.tr('cards.fieldKey'));
        return;
      }
      fields[key] = value;
    }
    if (fields.isEmpty) {
      setState(() => _error = l10n.tr('cards.fieldsRequired'));
      return;
    }
    Navigator.of(context)
        .pop(_CardDraft(title: title, kind: _kind, fields: fields));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(
        l10n.tr(widget.existing == null ? 'cards.add' : 'cards.edit'),
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                key: const ValueKey<String>('card-title-field'),
                controller: _titleController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: l10n.tr('cards.titleLabel'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _kind,
                decoration: InputDecoration(
                  labelText: l10n.tr('cards.kind'),
                  border: const OutlineInputBorder(),
                ),
                items: <DropdownMenuItem<String>>[
                  for (final kind in _kindValues)
                    DropdownMenuItem<String>(
                      value: kind,
                      child: Text(l10n.tr(_kindLabelKey(kind))),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _kind = value);
                },
              ),
              const SizedBox(height: 14),
              Text(l10n.tr('cards.fields'), style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              for (var i = 0; i < _rows.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        flex: 4,
                        child: TextField(
                          key: ValueKey<String>('card-field-key-$i'),
                          controller: _rows[i].keyController,
                          decoration: InputDecoration(
                            labelText: l10n.tr('cards.fieldKey'),
                            hintText: l10n.tr('cards.fieldKeyHint'),
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 5,
                        child: TextField(
                          key: ValueKey<String>('card-field-value-$i'),
                          controller: _rows[i].valueController,
                          decoration: InputDecoration(
                            labelText: l10n.tr('cards.fieldValue'),
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.tr('cards.removeField'),
                        onPressed: _rows.length <= 1
                            ? null
                            : () => _removeRow(i),
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _addRow,
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('cards.addField')),
                ),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('common.cancel')),
        ),
        FilledButton(
          key: const ValueKey<String>('card-save-button'),
          onPressed: _submit,
          child: Text(l10n.tr('common.save')),
        ),
      ],
    );
  }
}
