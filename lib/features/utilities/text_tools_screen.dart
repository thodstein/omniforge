import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/text/text_studio.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import 'utilities_common.dart';

final RegExp _whitespaceRegExp = RegExp(r'\s+');
final RegExp _wordsRegExp = RegExp(r'\S+');
final RegExp _lineBreakRegExp = RegExp(r'\r\n|\r|\n');

/// Экран «Текстовые инструменты»: офлайн-статистика, преобразование регистра,
/// очистка строк, Base64/URL-кодирование, регулярные выражения, форматирование
/// JSON/YAML/XML и построчное сравнение текстов. Всё выполняется локально.
class TextToolsScreen extends StatefulWidget {
  const TextToolsScreen({super.key, this.initialInput = ''});

  /// Предзаполненный исходный текст (используется тестами и переходами).
  final String initialInput;

  @override
  State<TextToolsScreen> createState() => _TextToolsScreenState();
}

class _TextToolsScreenState extends State<TextToolsScreen> {
  late final TextEditingController _inputController;
  final TextEditingController _regexPatternController = TextEditingController();
  final TextEditingController _regexReplacementController =
      TextEditingController();
  final TextEditingController _diffController = TextEditingController();
  String _output = '';
  String? _error;
  String? _diffStats;
  bool _regexIgnoreCase = false;
  bool _regexMultiline = false;
  bool _regexDotAll = false;

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController(text: widget.initialInput);
  }

  @override
  void dispose() {
    _inputController.dispose();
    _regexPatternController.dispose();
    _regexReplacementController.dispose();
    _diffController.dispose();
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
      _diffStats = null;
    });
  }

  void _applyError(String message) {
    setState(() {
      _output = '';
      _error = message;
      _diffStats = null;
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
      _diffStats = null;
    });
  }

  void _clearAll() {
    _inputController.clear();
    setState(() {
      _output = '';
      _error = null;
      _diffStats = null;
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

  void _regexFind() {
    final l10n = AppLocalizations.of(context);
    try {
      final matches = TextStudio.regexFindAll(
        _inputController.text,
        _regexPatternController.text,
        caseSensitive: !_regexIgnoreCase,
        multiline: _regexMultiline,
        dotAll: _regexDotAll,
      );
      if (matches.isEmpty) {
        _applyResult(l10n.tr('utilities.textTools.regexNoMatches'));
        return;
      }
      final buffer = StringBuffer();
      for (var i = 0; i < matches.length; i++) {
        final match = matches[i];
        if (i > 0) buffer.writeln();
        buffer.write('${i + 1}. [${match.offset}..${match.end}] ${match.text}');
        final parts = <String>[];
        for (var group = 0; group < match.groups.length; group++) {
          final value = match.groups[group];
          if (value != null) parts.add('${group + 1}=$value');
        }
        for (final entry in match.namedGroups.entries) {
          final value = entry.value;
          if (value != null) parts.add('${entry.key}=$value');
        }
        if (parts.isNotEmpty) buffer.write(' | ${parts.join(', ')}');
      }
      _applyResult(buffer.toString());
    } on Object catch (error) {
      _applyRegexError(l10n, error);
    }
  }

  void _regexReplace() {
    final l10n = AppLocalizations.of(context);
    try {
      _applyResult(
        TextStudio.regexReplace(
          _inputController.text,
          _regexPatternController.text,
          _regexReplacementController.text,
          caseSensitive: !_regexIgnoreCase,
          multiline: _regexMultiline,
          dotAll: _regexDotAll,
        ),
      );
    } on Object catch (error) {
      _applyRegexError(l10n, error);
    }
  }

  void _applyRegexError(AppLocalizations l10n, Object error) {
    _applyError(
      l10n.tr(
        'utilities.textTools.regexError',
        params: <String, String>{'error': describeObjectError(l10n, error)},
      ),
    );
  }

  void _runParseTransform(
    String Function(String) transform, {
    String? successMessage,
  }) {
    final l10n = AppLocalizations.of(context);
    try {
      final result = transform(_inputController.text);
      _applyResult(successMessage ?? result);
    } on Object catch (error) {
      _applyError(
        l10n.tr(
          'utilities.textTools.parseError',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        ),
      );
    }
  }

  void _validateParse(
    void Function(String) validate,
    String successMessageKey,
  ) {
    final l10n = AppLocalizations.of(context);
    _runParseTransform((input) {
      validate(input);
      return '';
    }, successMessage: l10n.tr(successMessageKey));
  }

  void _runDiff() {
    final l10n = AppLocalizations.of(context);
    final result = TextStudio.diffLines(
      _inputController.text,
      _diffController.text,
    );
    final stats = l10n.tr(
      'utilities.textTools.diffStats',
      params: <String, String>{
        'added': '${result.added}',
        'removed': '${result.removed}',
        'changed': '${result.changed}',
        'unchanged': '${result.unchanged}',
      },
    );
    setState(() {
      _output = TextStudio.formatDiff(result);
      _error = null;
      _diffStats = stats;
    });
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
    final l10n = AppLocalizations.of(context);
    return buildUtilitiesPage(
      context: context,
      title: l10n.tr('utilities.textTools.title'),
      subtitle: l10n.tr('utilities.textTools.subtitle'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 940;
          final statsCard = _buildStatsCard(l10n);
          final inputCard = _buildInputCard(l10n);
          final actionsCard = _buildActionsCard(l10n);
          final outputCard = _buildOutputCard(l10n);
          final leftColumn = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              inputCard,
              const SizedBox(height: OmniSpace.md),
              actionsCard,
            ],
          );
          final content = wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: leftColumn),
                    const SizedBox(width: OmniSpace.lg),
                    Expanded(child: outputCard),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    leftColumn,
                    const SizedBox(height: OmniSpace.md),
                    outputCard,
                  ],
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              statsCard,
              const SizedBox(height: OmniSpace.md),
              content,
            ],
          );
        },
      ),
    );
  }

  Widget _buildStatsCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final input = _inputController.text;
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr('utilities.textTools.statsTitle'),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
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
    );
  }

  Widget _buildInputCard(AppLocalizations l10n) {
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              UtilitiesActionButton(
                key: const ValueKey<String>('texttools-paste'),
                icon: Icons.content_paste_outlined,
                label: l10n.tr('utilities.paste'),
                onPressed: _pasteInput,
              ),
              UtilitiesActionButton(
                key: const ValueKey<String>('texttools-clear'),
                icon: Icons.clear_all_outlined,
                label: l10n.tr('common.clear'),
                onPressed: _clearAll,
              ),
              UtilitiesActionButton(
                key: const ValueKey<String>('texttools-swap'),
                icon: Icons.swap_horiz_outlined,
                label: l10n.tr('utilities.textTools.swap'),
                onPressed: _output.isEmpty ? null : _swap,
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          TextField(
            key: const ValueKey<String>('texttools-input'),
            controller: _inputController,
            maxLines: null,
            minLines: 8,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              labelText: l10n.tr('utilities.textTools.inputLabel'),
              hintText: l10n.tr('utilities.textTools.inputHint'),
              alignLabelWithHint: true,
            ),
            onChanged: (_) {
              setState(() {
                _output = '';
                _error = null;
                _diffStats = null;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildActionsCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.tr('utilities.textTools.sectionCase'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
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
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.textTools.sectionCleanup'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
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
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.textTools.sectionEncoding'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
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
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.textTools.sectionRegex'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          TextField(
            key: const ValueKey<String>('texttools-regex-pattern'),
            controller: _regexPatternController,
            decoration: InputDecoration(
              labelText: l10n.tr('utilities.textTools.regexPatternLabel'),
              hintText: l10n.tr('utilities.textTools.regexPatternHint'),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          TextField(
            key: const ValueKey<String>('texttools-regex-replacement'),
            controller: _regexReplacementController,
            decoration: InputDecoration(
              labelText: l10n.tr('utilities.textTools.regexReplacementLabel'),
              hintText: l10n.tr('utilities.textTools.regexReplacementHint'),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              FilterChip(
                key: const ValueKey<String>('texttools-regex-ignore-case'),
                label: Text(l10n.tr('utilities.textTools.regexIgnoreCase')),
                selected: _regexIgnoreCase,
                onSelected: (value) => setState(() => _regexIgnoreCase = value),
              ),
              FilterChip(
                key: const ValueKey<String>('texttools-regex-multiline'),
                label: Text(l10n.tr('utilities.textTools.regexMultiline')),
                selected: _regexMultiline,
                onSelected: (value) => setState(() => _regexMultiline = value),
              ),
              FilterChip(
                key: const ValueKey<String>('texttools-regex-dotall'),
                label: Text(l10n.tr('utilities.textTools.regexDotAll')),
                selected: _regexDotAll,
                onSelected: (value) => setState(() => _regexDotAll = value),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              _actionButton(
                key: const ValueKey<String>('texttools-regex-find'),
                icon: Icons.search,
                labelKey: 'utilities.textTools.regexFind',
                onPressed: _regexFind,
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-regex-replace'),
                icon: Icons.find_replace,
                labelKey: 'utilities.textTools.regexReplace',
                onPressed: _regexReplace,
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.textTools.sectionParse'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              _actionButton(
                key: const ValueKey<String>('texttools-parse-json-pretty'),
                icon: Icons.format_align_left,
                labelKey: 'utilities.textTools.parseJsonPretty',
                onPressed: () => _runParseTransform(TextStudio.jsonPretty),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-json-minify'),
                icon: Icons.compress,
                labelKey: 'utilities.textTools.parseJsonMinify',
                onPressed: () => _runParseTransform(TextStudio.jsonMinify),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-json-validate'),
                icon: Icons.rule,
                labelKey: 'utilities.textTools.parseJsonValidate',
                onPressed: () => _validateParse(
                  TextStudio.jsonValidate,
                  'utilities.textTools.parseValidJson',
                ),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-yaml-pretty'),
                icon: Icons.format_list_bulleted,
                labelKey: 'utilities.textTools.parseYamlPretty',
                onPressed: () => _runParseTransform(TextStudio.yamlPretty),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-yaml-validate'),
                icon: Icons.fact_check_outlined,
                labelKey: 'utilities.textTools.parseYamlValidate',
                onPressed: () => _validateParse(
                  TextStudio.yamlValidate,
                  'utilities.textTools.parseValidYaml',
                ),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-xml-pretty'),
                icon: Icons.code,
                labelKey: 'utilities.textTools.parseXmlPretty',
                onPressed: () => _runParseTransform(TextStudio.xmlPretty),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-xml-validate'),
                icon: Icons.verified_outlined,
                labelKey: 'utilities.textTools.parseXmlValidate',
                onPressed: () => _validateParse(
                  TextStudio.xmlValidate,
                  'utilities.textTools.parseValidXml',
                ),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-json-to-yaml'),
                icon: Icons.swap_vert,
                labelKey: 'utilities.textTools.parseJsonToYaml',
                onPressed: () => _runParseTransform(TextStudio.jsonToYaml),
              ),
              _actionButton(
                key: const ValueKey<String>('texttools-parse-yaml-to-json'),
                icon: Icons.swap_horiz,
                labelKey: 'utilities.textTools.parseYamlToJson',
                onPressed: () => _runParseTransform(TextStudio.yamlToJson),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          Text(
            l10n.tr('utilities.textTools.sectionDiff'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: OmniSpace.sm),
          TextField(
            key: const ValueKey<String>('texttools-diff-input'),
            controller: _diffController,
            maxLines: null,
            minLines: 4,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              labelText: l10n.tr('utilities.textTools.diffInputLabel'),
              hintText: l10n.tr('utilities.textTools.diffInputHint'),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.sm,
            children: <Widget>[
              _actionButton(
                key: const ValueKey<String>('texttools-diff-run'),
                icon: Icons.compare_arrows,
                labelKey: 'utilities.textTools.diffRun',
                onPressed: _runDiff,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String labelKey,
    required VoidCallback onPressed,
  }) {
    return UtilitiesActionButton(
      key: key,
      icon: icon,
      label: context.tr(labelKey),
      onPressed: onPressed,
    );
  }

  Widget _buildOutputCard(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: OmniSpace.md,
            runSpacing: OmniSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                l10n.tr('utilities.textTools.outputTitle'),
                style: theme.textTheme.titleMedium,
              ),
              UtilitiesActionButton(
                key: const ValueKey<String>('texttools-copy'),
                tone: UtilitiesActionTone.filledTonal,
                icon: Icons.copy_outlined,
                label: l10n.tr('utilities.copy'),
                onPressed: _output.isEmpty ? null : _copyOutput,
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.md),
          if (_diffStats != null)
            Padding(
              padding: const EdgeInsets.only(bottom: OmniSpace.sm),
              child: Text(
                _diffStats!,
                key: const ValueKey<String>('texttools-diff-stats'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_error != null)
            UtilitiesErrorBox(
              key: const ValueKey<String>('texttools-error'),
              message: _error!,
            )
          else if (_output.isEmpty)
            EmptyHint(
              key: const ValueKey<String>('texttools-output-empty'),
              icon: Icons.text_snippet_outlined,
              title: l10n.tr('utilities.textTools.outputEmpty'),
            )
          else
            SurfacePanel(
              tone: SurfaceTone.subtle,
              padding: const EdgeInsets.all(OmniSpace.md),
              child: SizedBox(
                width: double.infinity,
                child: SelectableText(
                  _output,
                  key: const ValueKey<String>('texttools-output'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontFamily: _diffStats == null ? null : AppTheme.monoFont,
                  ),
                ),
              ),
            ),
        ],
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
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 104),
      child: SurfacePanel(
        tone: SurfaceTone.subtle,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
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
      ),
    );
  }
}
