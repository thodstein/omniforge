import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import 'utilities_common.dart';

final RegExp _whitespaceRegExp = RegExp(r'\s+');
final RegExp _wordsRegExp = RegExp(r'\S+');
final RegExp _lineBreakRegExp = RegExp(r'\r\n|\r|\n');

/// Экран «Текстовые инструменты»: офлайн-статистика, преобразование регистра,
/// очистка строк, Base64 и URL-кодирование. Все операции выполняются локально.
class TextToolsScreen extends StatefulWidget {
  const TextToolsScreen({super.key, this.initialInput = ''});

  /// Предзаполненный исходный текст (используется тестами и переходами).
  final String initialInput;

  @override
  State<TextToolsScreen> createState() => _TextToolsScreenState();
}

class _TextToolsScreenState extends State<TextToolsScreen> {
  late final TextEditingController _inputController;
  String _output = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController(text: widget.initialInput);
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _applyResult(String result) {
    setState(() {
      _output = result;
      _error = null;
    });
  }

  void _applyError(String message) {
    setState(() {
      _output = '';
      _error = message;
    });
  }

  String _titleCase(String input) {
    return input.replaceAllMapped(_wordsRegExp, (match) {
      final word = match.group(0)!;
      final firstRune = word.runes.first;
      final first = String.fromCharCode(firstRune);
      final rest = word.substring(first.length).toLowerCase();
      return '${first.toUpperCase()}$rest';
    });
  }

  List<String> _splitLines(String input) => input.split(_lineBreakRegExp);

  void _upperCase() => _applyResult(_inputController.text.toUpperCase());

  void _lowerCase() => _applyResult(_inputController.text.toLowerCase());

  void _titleCaseAction() => _applyResult(_titleCase(_inputController.text));

  void _removeEmptyLines() {
    final lines = _splitLines(_inputController.text)
        .where((line) => line.trim().isNotEmpty);
    _applyResult(lines.join('\n'));
  }

  void _trimLines() {
    final lines = _splitLines(_inputController.text).map((line) => line.trim());
    _applyResult(lines.join('\n'));
  }

  void _removeDuplicateLines() {
    final seen = <String>{};
    final kept = <String>[];
    for (final line in _splitLines(_inputController.text)) {
      if (seen.add(line)) kept.add(line);
    }
    _applyResult(kept.join('\n'));
  }

  void _sortLines() {
    final lines = _splitLines(_inputController.text)..sort();
    _applyResult(lines.join('\n'));
  }

  void _base64Encode() {
    final bytes = utf8.encode(_inputController.text);
    _applyResult(base64.encode(bytes));
  }

  void _base64Decode() {
    final l10n = AppLocalizations.of(context);
    try {
      final normalized = base64.normalize(_inputController.text);
      final bytes = base64.decode(normalized);
      _applyResult(utf8.decode(bytes));
    } on Object catch (error) {
      _applyError(
        l10n.tr(
          'utilities.textTools.errorBase64',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  void _urlEncode() {
    _applyResult(Uri.encodeComponent(_inputController.text));
  }

  void _urlDecode() {
    final l10n = AppLocalizations.of(context);
    try {
      _applyResult(Uri.decodeComponent(_inputController.text));
    } on Object catch (error) {
      _applyError(
        l10n.tr(
          'utilities.textTools.errorUrl',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  void _swap() {
    final output = _output;
    if (output.isEmpty) return;
    final input = _inputController.text;
    _inputController.value = TextEditingValue(
      text: output,
      selection: TextSelection.collapsed(offset: output.length),
    );
    setState(() {
      _output = input;
      _error = null;
    });
  }

  void _clearAll() {
    _inputController.clear();
    setState(() {
      _output = '';
      _error = null;
    });
  }

  Future<void> _pasteInput() async {
    final l10n = AppLocalizations.of(context);
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final text = data?.text;
      if (text == null || text.isEmpty) {
        _showSnack(l10n.tr('utilities.clipboardEmpty'));
        return;
      }
      _inputController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() {
        _output = '';
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(
        l10n.tr(
          'utilities.pasteFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  Future<void> _copyOutput() async {
    final output = _output;
    if (output.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: output));
      _showSnack(l10n.tr('utilities.copied'));
    } on Object catch (error) {
      _showSnack(
        l10n.tr(
          'utilities.copyFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  int _countChars(String text) => text.runes.length;

  int _countCharsNoSpaces(String text) =>
      text.replaceAll(_whitespaceRegExp, '').runes.length;

  int _countWords(String text) => _wordsRegExp.allMatches(text).length;

  int _countLines(String text) {
    if (text.isEmpty) return 0;
    return _splitLines(text).length;
  }

  int _countUtf8Bytes(String text) => utf8.encode(text).length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final input = _inputController.text;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.tr('utilities.textTools.title'))),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 940;
            final horizontal = constraints.maxWidth < 600 ? 12.0 : 20.0;
            final header = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.tr('utilities.textTools.title'),
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tr('utilities.textTools.subtitle'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            );
            final statsCard = _buildStatsCard(l10n, input);
            final inputCard = _buildInputCard(l10n);
            final actionsCard = _buildActionsCard(l10n);
            final outputCard = _buildOutputCard(l10n);
            final leftColumn = Column(
              children: <Widget>[
                inputCard,
                const SizedBox(height: 12),
                actionsCard,
              ],
            );
            final content = wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: leftColumn),
                      const SizedBox(width: 16),
                      Expanded(child: outputCard),
                    ],
                  )
                : Column(
                    children: <Widget>[
                      leftColumn,
                      const SizedBox(height: 12),
                      outputCard,
                    ],
                  );
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      header,
                      const SizedBox(height: 12),
                      statsCard,
                      const SizedBox(height: 12),
                      content,
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatsCard(AppLocalizations l10n, String input) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr('utilities.textTools.statsTitle'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _StatTile(
                  label: l10n.tr('utilities.textTools.statsChars'),
                  value: '${_countChars(input)}',
                  valueKey: const ValueKey<String>('texttools-stat-chars'),
                ),
                _StatTile(
                  label: l10n.tr('utilities.textTools.statsCharsNoSpaces'),
                  value: '${_countCharsNoSpaces(input)}',
                  valueKey: const ValueKey<String>(
                    'texttools-stat-chars-no-spaces',
                  ),
                ),
                _StatTile(
                  label: l10n.tr('utilities.textTools.statsWords'),
                  value: '${_countWords(input)}',
                  valueKey: const ValueKey<String>('texttools-stat-words'),
                ),
                _StatTile(
                  label: l10n.tr('utilities.textTools.statsLines'),
                  value: '${_countLines(input)}',
                  valueKey: const ValueKey<String>('texttools-stat-lines'),
                ),
                _StatTile(
                  label: l10n.tr('utilities.textTools.statsBytes'),
                  value: '${_countUtf8Bytes(input)}',
                  valueKey: const ValueKey<String>('texttools-stat-bytes'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputCard(AppLocalizations l10n) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  key: const ValueKey<String>('texttools-paste'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _pasteInput,
                  icon: const Icon(Icons.content_paste_outlined),
                  label: Text(l10n.tr('utilities.paste')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('texttools-clear'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _clearAll,
                  icon: const Icon(Icons.clear_all_outlined),
                  label: Text(l10n.tr('common.clear')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey<String>('texttools-swap'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _output.isEmpty ? null : _swap,
                  icon: const Icon(Icons.swap_horiz_outlined),
                  label: Text(l10n.tr('utilities.textTools.swap')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('texttools-input'),
              controller: _inputController,
              maxLines: null,
              minLines: 8,
              keyboardType: TextInputType.multiline,
              decoration: InputDecoration(
                labelText: l10n.tr('utilities.textTools.inputLabel'),
                hintText: l10n.tr('utilities.textTools.inputHint'),
                border: const OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
              onChanged: (_) {
                setState(() {
                  _output = '';
                  _error = null;
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionsCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.tr('utilities.textTools.sectionCase'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _actionButton(
                  key: const ValueKey<String>('texttools-case-upper'),
                  icon: Icons.text_increase,
                  labelKey: 'utilities.textTools.caseUpper',
                  onPressed: _upperCase,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-case-lower'),
                  icon: Icons.text_decrease,
                  labelKey: 'utilities.textTools.caseLower',
                  onPressed: _lowerCase,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-case-title'),
                  icon: Icons.title,
                  labelKey: 'utilities.textTools.caseTitle',
                  onPressed: _titleCaseAction,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              l10n.tr('utilities.textTools.sectionCleanup'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _actionButton(
                  key: const ValueKey<String>('texttools-clean-empty-lines'),
                  icon: Icons.format_line_spacing,
                  labelKey: 'utilities.textTools.cleanupRemoveEmpty',
                  onPressed: _removeEmptyLines,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-clean-trim-lines'),
                  icon: Icons.vertical_align_center,
                  labelKey: 'utilities.textTools.cleanupTrimLines',
                  onPressed: _trimLines,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-clean-dedupe'),
                  icon: Icons.filter_none_outlined,
                  labelKey: 'utilities.textTools.cleanupDedupe',
                  onPressed: _removeDuplicateLines,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-clean-sort'),
                  icon: Icons.sort,
                  labelKey: 'utilities.textTools.cleanupSort',
                  onPressed: _sortLines,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              l10n.tr('utilities.textTools.sectionEncoding'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _actionButton(
                  key: const ValueKey<String>('texttools-base64-encode'),
                  icon: Icons.lock_outline,
                  labelKey: 'utilities.textTools.base64Encode',
                  onPressed: _base64Encode,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-base64-decode'),
                  icon: Icons.lock_open_outlined,
                  labelKey: 'utilities.textTools.base64Decode',
                  onPressed: _base64Decode,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-url-encode'),
                  icon: Icons.link,
                  labelKey: 'utilities.textTools.urlEncode',
                  onPressed: _urlEncode,
                ),
                _actionButton(
                  key: const ValueKey<String>('texttools-url-decode'),
                  icon: Icons.link_off,
                  labelKey: 'utilities.textTools.urlDecode',
                  onPressed: _urlDecode,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String labelKey,
    required VoidCallback onPressed,
  }) {
    return OutlinedButton.icon(
      key: key,
      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(context.tr(labelKey)),
    );
  }

  Widget _buildOutputCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  l10n.tr('utilities.textTools.outputTitle'),
                  style: theme.textTheme.titleMedium,
                ),
                FilledButton.tonalIcon(
                  key: const ValueKey<String>('texttools-copy'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: _output.isEmpty ? null : _copyOutput,
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(l10n.tr('utilities.copy')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_error != null)
              UtilitiesErrorBox(
                key: const ValueKey<String>('texttools-error'),
                message: _error!,
              )
            else if (_output.isEmpty)
              UtilitiesPlaceholder(
                key: const ValueKey<String>('texttools-output-empty'),
                icon: Icons.text_snippet_outlined,
                message: l10n.tr('utilities.textTools.outputEmpty'),
              )
            else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  _output,
                  key: const ValueKey<String>('texttools-output'),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.valueKey,
  });

  final String label;
  final String value;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 104),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(value, key: valueKey, style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}
