import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/omni_components.dart';
import 'utilities_common.dart';

const Set<String> _markdownBlockTags = <String>{
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'pre',
  'blockquote',
  'ul',
  'ol',
  'table',
  'hr',
  'div',
  'section',
  'details',
  'summary',
};

final RegExp _wordsRegExp = RegExp(r'\S+');
final RegExp _lineBreakRegExp = RegExp(r'\r\n|\r|\n');

/// Экран «Markdown-редактор»: моноширинный редактор с живым предпросмотром
/// (собственный лёгкий рендерер на `package:markdown`), открытие и сохранение
/// `.md` файлов, копирование и статистика текста. Работает офлайн.
class MarkdownEditorScreen extends StatefulWidget {
  const MarkdownEditorScreen({
    super.key,
    this.initialText = '',
    this.initialPath,
    this.saveFile,
    this.openFile,
    this.maxFileBytes = 20 * 1024 * 1024,
  }) : assert(maxFileBytes > 0, 'maxFileBytes должен быть больше нуля');

  /// Начальный текст редактора.
  final String initialText;

  /// Путь к файлу для автозагрузки при открытии экрана (для тестов и
  /// переходов).
  final String? initialPath;

  /// Точка подмены сохранения в тестах: `saveFile(fileName, bytes)`
  /// возвращает путь/URI сохранённого файла или `null` при отмене. По
  /// умолчанию используется системный диалог [FilePicker.saveFile].
  final Future<String?> Function(String fileName, List<int> bytes)? saveFile;

  /// Точка подмены выбора файла в тестах: возвращает путь или `null` при
  /// отмене. По умолчанию используется [FilePicker.pickFiles].
  final Future<String?> Function()? openFile;

  /// Предельный размер открываемого файла в байтах.
  final int maxFileBytes;

  @override
  State<MarkdownEditorScreen> createState() => _MarkdownEditorScreenState();
}

class _MarkdownEditorScreenState extends State<MarkdownEditorScreen> {
  late final TextEditingController _controller;
  String? _currentName;
  String? _savedPath;
  String? _error;
  bool _busy = false;
  int _openGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    final initial = widget.initialPath?.trim();
    if (initial != null && initial.isNotEmpty) {
      _currentName = _baseName(initial);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPath(initial, fromUser: false);
      });
    }
  }

  @override
  void dispose() {
    _openGeneration++;
    _controller.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openFile() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final generation = ++_openGeneration;
    setState(() {
      _busy = true;
      _error = null;
      _savedPath = null;
    });
    try {
      String? path;
      if (widget.openFile != null) {
        path = await widget.openFile!();
      } else {
        final selected = await FilePicker.pickFiles(
          dialogTitle: l10n.tr('utilities.markdownEditor.open'),
          type: FileType.custom,
          allowedExtensions: const <String>['md', 'markdown', 'txt'],
        );
        if (selected.isNotEmpty) path = selected.first.path;
      }
      if (!mounted || generation != _openGeneration) return;
      final target = path?.trim();
      if (target == null || target.isEmpty) return;
      await _loadPath(target, fromUser: true, generation: generation);
    } on Object catch (error) {
      if (!mounted || generation != _openGeneration) return;
      setState(() {
        _error = l10n.tr(
          'utilities.markdownEditor.openFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
      });
    } finally {
      if (mounted && generation == _openGeneration) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _loadPath(
    String path, {
    required bool fromUser,
    int? generation,
  }) async {
    final l10n = AppLocalizations.of(context);
    final token = generation ?? _openGeneration;
    if (fromUser) {
      setState(() {
        _busy = true;
        _error = null;
        _savedPath = null;
      });
    }
    try {
      final file = File(path);
      if (!await file.exists()) {
        if (!mounted || token != _openGeneration) return;
        setState(() {
          _error = l10n.tr(
            'utilities.markdownEditor.fileNotFound',
            params: <String, String>{'path': path},
          );
        });
        return;
      }
      final size = await file.length();
      if (!mounted || token != _openGeneration) return;
      if (size > widget.maxFileBytes) {
        setState(() {
          _error = l10n.tr(
            'utilities.markdownEditor.fileTooLarge',
            params: <String, String>{
              'max': formatByteSize(context, widget.maxFileBytes),
            },
          );
        });
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted || token != _openGeneration) return;
      var text = utf8.decode(bytes);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() {
        _currentName = _baseName(path);
        _savedPath = null;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted || token != _openGeneration) return;
      setState(() {
        _error = l10n.tr(
          'utilities.markdownEditor.openFailed',
          params: <String, String>{'error': describeObjectError(l10n, error)},
        );
      });
    } finally {
      if (fromUser && mounted && token == _openGeneration) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _saveFile() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final fileName = _currentName?.trim().isNotEmpty == true
        ? _currentName!.trim()
        : 'document.md';
    final bytes = utf8.encode(_controller.text);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final String? path;
      if (widget.saveFile != null) {
        path = await widget.saveFile!(fileName, bytes);
      } else {
        path = await saveBytesWithFilePicker(
          fileName: fileName,
          bytes: bytes,
          mimeType: 'text/markdown',
          dialogTitle: l10n.tr('utilities.markdownEditor.save'),
        );
      }
      if (!mounted) return;
      if (path == null) return;
      setState(() {
        _savedPath = path;
        _currentName = _baseName(path!);
      });
      _showSnack(
        l10n.tr(
          'utilities.markdownEditor.saved',
          params: <String, String>{'path': path},
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      final message = l10n.tr(
        'utilities.markdownEditor.saveFailed',
        params: <String, String>{'error': describeObjectError(l10n, error)},
      );
      setState(() => _error = message);
      _showSnack(message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyText() async {
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: _controller.text));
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

  int _countLines(String text) {
    if (text.isEmpty) return 0;
    return text.split(_lineBreakRegExp).length;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final text = _controller.text;
    return buildUtilitiesPage(
      context: context,
      title: l10n.tr('utilities.markdownEditor.title'),
      subtitle: l10n.tr('utilities.markdownEditor.subtitle'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildToolbar(l10n),
          const SizedBox(height: OmniSpace.md),
          _buildStats(l10n, theme, text),
          const SizedBox(height: OmniSpace.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 940;
              final editor = _buildEditor(l10n, theme);
              final preview = _buildPreview(l10n, theme, text);
              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: editor),
                    const SizedBox(width: OmniSpace.lg),
                    Expanded(child: preview),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  editor,
                  const SizedBox(height: OmniSpace.md),
                  preview,
                ],
              );
            },
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: OmniSpace.md),
            UtilitiesErrorBox(
              key: const ValueKey<String>('markdown-editor-error'),
              message: _error!,
            ),
          ],
          if (_savedPath != null) ...<Widget>[
            const SizedBox(height: OmniSpace.sm),
            SelectableText(
              l10n.tr(
                'utilities.markdownEditor.savedPath',
                params: <String, String>{'path': _savedPath!},
              ),
              key: const ValueKey<String>('markdown-editor-saved-path'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildToolbar(AppLocalizations l10n) {
    return Wrap(
      spacing: OmniSpace.sm,
      runSpacing: OmniSpace.sm,
      children: <Widget>[
        UtilitiesActionButton(
          key: const ValueKey<String>('markdown-editor-open'),
          icon: Icons.folder_open_outlined,
          label: l10n.tr('utilities.markdownEditor.open'),
          onPressed: _busy ? null : _openFile,
        ),
        UtilitiesActionButton(
          key: const ValueKey<String>('markdown-editor-save'),
          tone: UtilitiesActionTone.filledTonal,
          icon: Icons.save_alt_outlined,
          label: l10n.tr('utilities.markdownEditor.save'),
          onPressed: _busy ? null : _saveFile,
        ),
        UtilitiesActionButton(
          key: const ValueKey<String>('markdown-editor-copy'),
          icon: Icons.copy_outlined,
          label: l10n.tr('utilities.copy'),
          onPressed: _busy ? null : _copyText,
        ),
      ],
    );
  }

  Widget _buildStats(AppLocalizations l10n, ThemeData theme, String text) {
    Widget tile(String label, String value, String key) {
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
              Text(
                value,
                key: ValueKey<String>(key),
                style: theme.textTheme.titleMedium,
              ),
            ],
          ),
        ),
      );
    }

    return Wrap(
      spacing: OmniSpace.sm,
      runSpacing: OmniSpace.sm,
      children: <Widget>[
        tile(
          l10n.tr('utilities.markdownEditor.statsChars'),
          '${text.runes.length}',
          'markdown-editor-stat-chars',
        ),
        tile(
          l10n.tr('utilities.markdownEditor.statsWords'),
          '${_wordsRegExp.allMatches(text).length}',
          'markdown-editor-stat-words',
        ),
        tile(
          l10n.tr('utilities.markdownEditor.statsLines'),
          '${_countLines(text)}',
          'markdown-editor-stat-lines',
        ),
      ],
    );
  }

  Widget _buildEditor(AppLocalizations l10n, ThemeData theme) {
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.edit_note_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _currentName?.trim().isNotEmpty == true
                      ? l10n.tr(
                          'utilities.markdownEditor.fileLabel',
                          params: <String, String>{'name': _currentName!},
                        )
                      : l10n.tr('utilities.markdownEditor.editorTitle'),
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          TextField(
            key: const ValueKey<String>('markdown-editor-input'),
            controller: _controller,
            maxLines: null,
            minLines: 14,
            keyboardType: TextInputType.multiline,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontFamily: AppTheme.monoFont,
            ),
            decoration: InputDecoration(
              hintText: l10n.tr('utilities.markdownEditor.inputHint'),
              alignLabelWithHint: true,
            ),
            onChanged: (_) => setState(() {
              _savedPath = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(
    AppLocalizations l10n,
    ThemeData theme,
    String markdown,
  ) {
    return SurfacePanel(
      padding: const EdgeInsets.all(OmniSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.visibility_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.tr('utilities.markdownEditor.previewTitle'),
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.sm),
          Container(
            key: const ValueKey<String>('markdown-editor-preview'),
            width: double.infinity,
            padding: const EdgeInsets.all(OmniSpace.md),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(OmniSpace.radiusMd),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: MarkdownPreview(markdown: markdown),
          ),
        ],
      ),
    );
  }
}

String _baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  if (index < 0) return normalized;
  final name = normalized.substring(index + 1);
  return name.isEmpty ? normalized : name;
}

/// Лёгкий предпросмотр Markdown на виджетах Flutter.
///
/// Разбор выполняет `package:markdown` (GFM: заголовки, абзацы, списки,
/// цитаты, блоки и строки кода, ссылки, таблицы, разделители). Никакие
/// внешние ресурсы не загружаются: изображения показываются как alt-текст.
class MarkdownPreview extends StatelessWidget {
  const MarkdownPreview({super.key, required this.markdown});

  final String markdown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    if (markdown.trim().isEmpty) {
      return Text(
        l10n.tr('utilities.markdownEditor.previewEmpty'),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    final document = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
    final nodes = document.parse(markdown);
    final content = _buildBlocks(context, theme, nodes);
    if (content == null) {
      return Text(
        l10n.tr('utilities.markdownEditor.previewEmpty'),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return SelectionArea(child: content);
  }
}

TextStyle _headingStyle(ThemeData theme, int level) {
  final base = switch (level) {
    1 => theme.textTheme.headlineSmall,
    2 => theme.textTheme.titleLarge,
    3 => theme.textTheme.titleMedium,
    _ => theme.textTheme.titleSmall,
  };
  return (base ?? const TextStyle(fontSize: 16)).copyWith(
    fontWeight: FontWeight.w700,
    color: theme.colorScheme.onSurface,
  );
}

TextStyle _bodyStyle(ThemeData theme) {
  return (theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14)).copyWith(
    color: theme.colorScheme.onSurface,
    height: 1.4,
  );
}

String _trimTrailingNewline(String value) {
  if (value.endsWith('\n')) return value.substring(0, value.length - 1);
  return value;
}

List<InlineSpan> _inlineSpans(
  BuildContext context,
  ThemeData theme,
  List<md.Node> nodes,
  TextStyle baseStyle, {
  String? href,
}) {
  final spans = <InlineSpan>[];

  void visit(md.Node node, TextStyle style, String? link) {
    if (node is md.Text) {
      if (node.text.isNotEmpty) {
        spans.add(TextSpan(text: node.text, style: style));
      }
      return;
    }
    if (node is! md.Element) return;
    final tag = node.tag;
    var childStyle = style;
    var childLink = link;
    switch (tag) {
      case 'strong':
        childStyle = style.copyWith(fontWeight: FontWeight.w700);
      case 'em':
        childStyle = style.copyWith(fontStyle: FontStyle.italic);
      case 'del':
        childStyle = style.copyWith(decoration: TextDecoration.lineThrough);
      case 'code':
        childStyle = style.copyWith(
          fontFamily: AppTheme.monoFont,
          fontSize: (style.fontSize ?? 14) * 0.92,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
        );
      case 'a':
        final target = node.attributes['href']?.trim();
        if (target != null && target.isNotEmpty) childLink = target;
        childStyle = style.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
          decorationColor: theme.colorScheme.primary,
        );
      case 'br':
        spans.add(TextSpan(text: '\n', style: style));
        return;
      case 'img':
        final alt = (node.attributes['alt'] ?? '').trim();
        if (alt.isNotEmpty) {
          spans.add(
            TextSpan(
              text: '[$alt]',
              style: style.copyWith(fontStyle: FontStyle.italic),
            ),
          );
        }
        return;
      case 'input':
        final checked = node.attributes.containsKey('checked');
        spans.add(TextSpan(text: checked ? '☑ ' : '☐ ', style: style));
        return;
      default:
        break;
    }
    final children = node.children;
    if (children != null) {
      for (final child in children) {
        visit(child, childStyle, childLink);
      }
    }
  }

  for (final node in nodes) {
    visit(node, baseStyle, href);
  }
  return spans;
}

Widget _inlineText(
  BuildContext context,
  ThemeData theme,
  List<md.Node> nodes,
  TextStyle style,
) {
  final spans = _inlineSpans(context, theme, nodes, style);
  if (spans.isEmpty) return const SizedBox.shrink();
  return Text.rich(TextSpan(children: spans), style: style);
}

Widget? _buildBlocks(
  BuildContext context,
  ThemeData theme,
  List<md.Node> nodes, {
  double spacing = 8,
}) {
  final widgets = <Widget>[];
  for (final node in nodes) {
    if (node is md.Element) {
      final widget = _buildBlock(context, theme, node);
      if (widget != null) widgets.add(widget);
    } else if (node is md.Text) {
      final text = node.text.trim();
      if (text.isNotEmpty) {
        widgets.add(Text(text, style: _bodyStyle(theme)));
      }
    }
  }
  if (widgets.isEmpty) return null;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (var i = 0; i < widgets.length; i++) ...<Widget>[
        if (i > 0) SizedBox(height: spacing),
        widgets[i],
      ],
    ],
  );
}

Widget? _buildBlock(BuildContext context, ThemeData theme, md.Element element) {
  final tag = element.tag;
  if (tag.startsWith('h') && tag.length == 2) {
    final level = int.tryParse(tag.substring(1));
    if (level != null && level >= 1 && level <= 6) {
      final style = _headingStyle(theme, level);
      return _inlineText(
        context,
        theme,
        element.children ?? const <md.Node>[],
        style,
      );
    }
  }
  switch (tag) {
    case 'p':
      return _inlineText(
        context,
        theme,
        element.children ?? const <md.Node>[],
        _bodyStyle(theme),
      );
    case 'pre':
      final code = _trimTrailingNewline(element.textContent);
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(OmniSpace.radiusSm),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(
            code,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: AppTheme.monoFont,
              color: theme.colorScheme.onSurface,
              height: 1.4,
            ),
          ),
        ),
      );
    case 'blockquote':
      final inner = _buildBlocks(
        context,
        theme,
        element.children ?? const <md.Node>[],
        spacing: 6,
      );
      if (inner == null) return null;
      return Container(
        padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: theme.colorScheme.primary, width: 3),
          ),
        ),
        child: inner,
      );
    case 'ul':
    case 'ol':
      return _buildList(context, theme, element);
    case 'table':
      return _buildTable(context, theme, element);
    case 'hr':
      return Divider(color: theme.colorScheme.outlineVariant, height: 16);
    default:
      if (_markdownBlockTags.contains(tag)) {
        return _buildBlocks(
          context,
          theme,
          element.children ?? const <md.Node>[],
        );
      }
      return _inlineText(context, theme, <md.Node>[element], _bodyStyle(theme));
  }
}

String _bulletForDepth(int depth) {
  switch (depth) {
    case 0:
      return '•';
    case 1:
      return '◦';
    default:
      return '▪';
  }
}

Widget _buildList(
  BuildContext context,
  ThemeData theme,
  md.Element element, {
  int depth = 0,
}) {
  final ordered = element.tag == 'ol';
  final start = int.tryParse(element.attributes['start'] ?? '1') ?? 1;
  var index = start;
  final items = (element.children ?? const <md.Node>[])
      .whereType<md.Element>()
      .where((child) => child.tag == 'li')
      .toList(growable: false);
  if (items.isEmpty) return const SizedBox.shrink();
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final item in items)
        Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: _buildListItem(
            context,
            theme,
            item,
            marker: ordered ? '${index++}.' : _bulletForDepth(depth),
            depth: depth,
          ),
        ),
    ],
  );
}

Widget _buildListItem(
  BuildContext context,
  ThemeData theme,
  md.Element item, {
  required String marker,
  required int depth,
}) {
  final style = _bodyStyle(theme);
  final blocks = <Widget>[];
  var markerUsed = false;
  final pendingInline = <md.Node>[];

  void flushInline() {
    if (pendingInline.isEmpty) return;
    final spans = _inlineSpans(
      context,
      theme,
      List<md.Node>.of(pendingInline),
      style,
    );
    pendingInline.clear();
    if (spans.isEmpty) return;
    blocks.add(
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 26,
            child: Text(
              markerUsed ? '' : marker,
              style: style.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text.rich(TextSpan(children: spans), style: style),
          ),
        ],
      ),
    );
    markerUsed = true;
  }

  void addBlock(Widget widget) {
    if (markerUsed) {
      blocks.add(
        Padding(padding: const EdgeInsets.only(left: 26), child: widget),
      );
    } else {
      blocks.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 26,
              child: Text(
                marker,
                style: style.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(child: widget),
          ],
        ),
      );
      markerUsed = true;
    }
  }

  for (final child in item.children ?? const <md.Node>[]) {
    if (child is md.Element && _markdownBlockTags.contains(child.tag)) {
      flushInline();
      if (child.tag == 'p') {
        addBlock(
          _inlineText(
            context,
            theme,
            child.children ?? const <md.Node>[],
            style,
          ),
        );
      } else if (child.tag == 'ul' || child.tag == 'ol') {
        blocks.add(
          Padding(
            padding: const EdgeInsets.only(left: 26),
            child: _buildList(context, theme, child, depth: depth + 1),
          ),
        );
      } else {
        final widget = _buildBlock(context, theme, child);
        if (widget != null) {
          blocks.add(
            Padding(padding: const EdgeInsets.only(left: 26), child: widget),
          );
        }
      }
    } else {
      pendingInline.add(child);
    }
  }
  flushInline();
  if (blocks.isEmpty) return const SizedBox.shrink();
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: blocks,
  );
}

Widget _buildTable(BuildContext context, ThemeData theme, md.Element table) {
  final rows = <md.Element>[];
  void collectRows(md.Element container) {
    for (final child in container.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'tr') {
        rows.add(child);
      } else if (child.tag == 'thead' ||
          child.tag == 'tbody' ||
          child.tag == 'tfoot') {
        collectRows(child);
      }
    }
  }

  collectRows(table);
  if (rows.isEmpty) return const SizedBox.shrink();
  var columnCount = 0;
  for (final row in rows) {
    final cells = (row.children ?? const <md.Node>[])
        .whereType<md.Element>()
        .where((cell) => cell.tag == 'th' || cell.tag == 'td')
        .length;
    if (cells > columnCount) columnCount = cells;
  }
  if (columnCount == 0) return const SizedBox.shrink();
  final bodyStyle = _bodyStyle(theme);
  return SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Table(
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      columnWidths: <int, TableColumnWidth>{
        for (var i = 0; i < columnCount; i++) i: const IntrinsicColumnWidth(),
      },
      border: TableBorder.all(
        color: theme.colorScheme.outlineVariant,
        width: 0.8,
      ),
      children: <TableRow>[
        for (final row in rows)
          TableRow(
            decoration: _isHeaderRow(row)
                ? BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                  )
                : null,
            children: <Widget>[
              for (final cell in _tableCells(row, columnCount))
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: cell == null
                      ? const SizedBox.shrink()
                      : _inlineText(
                          context,
                          theme,
                          cell.children ?? const <md.Node>[],
                          cell.tag == 'th'
                              ? bodyStyle.copyWith(fontWeight: FontWeight.w700)
                              : bodyStyle,
                        ),
                ),
            ],
          ),
      ],
    ),
  );
}

bool _isHeaderRow(md.Element row) {
  final cells = (row.children ?? const <md.Node>[])
      .whereType<md.Element>()
      .where((cell) => cell.tag == 'th' || cell.tag == 'td');
  return cells.isNotEmpty && cells.every((cell) => cell.tag == 'th');
}

List<md.Element?> _tableCells(md.Element row, int columnCount) {
  final cells = <md.Element?>[];
  for (final child in row.children ?? const <md.Node>[]) {
    if (child is md.Element && (child.tag == 'th' || child.tag == 'td')) {
      cells.add(child);
    }
  }
  while (cells.length < columnCount) {
    cells.add(null);
  }
  return cells;
}
