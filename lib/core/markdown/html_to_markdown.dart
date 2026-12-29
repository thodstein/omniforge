import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// Конвертация HTML/XHTML в Markdown (GFM-совместимый) на `package:html`.
///
/// Поддерживает заголовки `h1`–`h6`, абзацы, переносы, списки (включая
/// вложенные и чекбоксы), цитаты, блоки кода, инлайн-форматирование, ссылки,
/// изображения, таблицы (с GFM-разделителем заголовка и выравниванием),
/// `dl`, `hr`, `details/summary`, удаляя `script`/`style`/`head`.
/// Результат всегда валидный UTF-8 Markdown с завершающим `\n` (если не пуст).
abstract final class HtmlToMarkdown {
  /// Конвертирует [html] (фрагмент или полный документ) в Markdown.
  static String convert(String html) {
    final trimmed = html.trim();
    if (trimmed.isEmpty) return '';
    final document = html_parser.parse(html);
    final root = document.body ?? document.documentElement;
    if (root == null) return '';
    final renderer = _HtmlMarkdownRenderer();
    final blocks = renderer.renderBlocks(root.nodes);
    final text = blocks
        .map((block) => block.trim())
        .where((block) => block.isNotEmpty)
        .join('\n\n')
        .trim();
    if (text.isEmpty) return '';
    return '$text\n';
  }

  /// Текст HTML без разметки (для превью/поиска) на основе [convert] с
  /// удалением Markdown-маркеров; для сложных документов точнее использовать
  /// `BookHtml.toPlainText`.
  static String toPlainText(String html) {
    final document = html_parser.parse(html);
    final root = document.body ?? document.documentElement;
    if (root == null) return '';
    final buffer = StringBuffer();
    void visit(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.data);
      } else if (node is dom.Element) {
        final tag = node.localName ?? '';
        if (_skipTags.contains(tag)) return;
        if (_blockTags.contains(tag) || tag == 'br') {
          buffer.write('\n');
        }
        for (final child in node.nodes) {
          visit(child);
        }
        if (_blockTags.contains(tag)) buffer.write('\n');
      }
    }

    visit(root);
    return buffer
        .toString()
        .replaceAll('\u00A0', ' ')
        .split(RegExp(r'\r?\n'))
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }
}

const Set<String> _skipTags = <String>{
  'script',
  'style',
  'head',
  'title',
  'meta',
  'link',
  'noscript',
  'template',
  'svg',
  'canvas',
  'iframe',
  'object',
  'embed',
  'video',
  'audio',
  'source',
  'track',
  'map',
  'area',
  'input',
  'select',
  'textarea',
  'option',
  'button',
  'base',
  'colgroup',
  'col',
};

const Set<String> _blockTags = <String>{
  'html',
  'body',
  'div',
  'section',
  'article',
  'main',
  'header',
  'footer',
  'aside',
  'nav',
  'figure',
  'figcaption',
  'form',
  'fieldset',
  'center',
  'details',
  'summary',
  'dl',
  'dt',
  'dd',
  'address',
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
  'menu',
  'table',
  'hr',
  'caption',
  'thead',
  'tbody',
  'tfoot',
  'tr',
};

class _HtmlMarkdownRenderer {
  List<String> renderBlocks(Iterable<dom.Node> nodes) {
    final blocks = <String>[];
    final inline = <dom.Node>[];

    void flushInline() {
      if (inline.isEmpty) return;
      final text = _renderInlineBlock(inline);
      inline.clear();
      if (text.isNotEmpty) blocks.add(text);
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        inline.add(node);
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = node.localName ?? '';
      if (_blockTags.contains(tag)) {
        flushInline();
        blocks.addAll(_renderBlockElement(node));
      } else if (_skipTags.contains(tag)) {
        // Пропускаем служебные элементы.
      } else {
        inline.add(node);
      }
    }
    flushInline();
    return blocks;
  }

  List<String> _renderBlockElement(dom.Element element) {
    final tag = element.localName ?? '';
    switch (tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.parse(tag.substring(1));
        final text = _renderInlineBlock(element.nodes)
            .replaceAll(RegExp(r'\s*\n\s*'), ' ')
            .trim();
        if (text.isEmpty) return const <String>[];
        return <String>['${'#' * level} $text'];
      case 'p':
      case 'address':
        final text = _renderInlineBlock(element.nodes);
        if (text.isEmpty) return const <String>[];
        return <String>[text];
      case 'pre':
        final code = _renderPre(element);
        if (code.isEmpty) return const <String>[];
        return <String>[code];
      case 'blockquote':
        final inner = renderBlocks(element.nodes).join('\n\n').trim();
        if (inner.isEmpty) return const <String>[];
        final quoted = inner
            .split('\n')
            .map((line) => line.trimRight().isEmpty ? '>' : '> $line')
            .join('\n');
        return <String>[quoted];
      case 'ul':
      case 'ol':
      case 'menu':
        final lines = _renderList(element);
        if (lines.isEmpty) return const <String>[];
        return <String>[lines.join('\n')];
      case 'table':
        final table = _renderTable(element);
        if (table.isEmpty) return const <String>[];
        return <String>[table];
      case 'hr':
        return const <String>['---'];
      case 'dl':
        return _renderDefinitionList(element);
      case 'figcaption':
        final caption = _renderInlineBlock(element.nodes).trim();
        if (caption.isEmpty) return const <String>[];
        return <String>['*$caption*'];
      case 'summary':
        final summary = _renderInlineBlock(element.nodes).trim();
        if (summary.isEmpty) return const <String>[];
        return <String>['**$summary**'];
      case 'details':
        final blocks = <String>[];
        for (final child in element.children) {
          if ((child.localName ?? '') == 'summary') {
            blocks.addAll(_renderBlockElement(child));
          } else {
            blocks.addAll(renderBlocks(<dom.Node>[child]));
          }
        }
        if (blocks.isEmpty) {
          blocks.addAll(renderBlocks(element.nodes));
        }
        return blocks;
      default:
        return renderBlocks(element.nodes);
    }
  }

  List<String> _renderDefinitionList(dom.Element element) {
    final blocks = <String>[];
    for (final child in element.nodes) {
      if (child is! dom.Element) continue;
      final tag = child.localName ?? '';
      if (tag == 'dt') {
        final term = _renderInlineBlock(child.nodes).trim();
        if (term.isNotEmpty) blocks.add('**$term**');
      } else if (tag == 'dd') {
        blocks.addAll(renderBlocks(child.nodes));
      } else if (tag == 'div') {
        blocks.addAll(_renderDefinitionList(child));
      }
    }
    return blocks;
  }

  String _renderPre(dom.Element element) {
    var text = element.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.startsWith('\n')) text = text.substring(1);
    if (text.endsWith('\n')) text = text.substring(0, text.length - 1);
    if (text.trim().isEmpty && text.isEmpty) return '';
    final language = _detectLanguage(element);
    var longestRun = 0;
    var currentRun = 0;
    for (final code in text.codeUnits) {
      if (code == 0x60) {
        currentRun++;
        if (currentRun > longestRun) longestRun = currentRun;
      } else {
        currentRun = 0;
      }
    }
    final fenceLength = longestRun < 3 ? 3 : longestRun + 1;
    final fence = '`' * fenceLength;
    return '$fence$language\n$text\n$fence';
  }

  String _detectLanguage(dom.Element pre) {
    String? fromClass(String? raw) {
      if (raw == null || raw.trim().isEmpty) return null;
      for (final token in raw.split(RegExp(r'\s+'))) {
        final match = RegExp(
          r'^(?:language|lang|highlight|brush)[-:](.+)$',
          caseSensitive: false,
        ).firstMatch(token);
        if (match != null) return match.group(1)!.toLowerCase();
      }
      return null;
    }

    final preClass = _attr(pre, 'class');
    final preLanguage = fromClass(preClass);
    if (preLanguage != null) return preLanguage;
    final dataLang = _attr(pre, 'data-lang').trim();
    if (dataLang.isNotEmpty) return dataLang.toLowerCase();
    for (final child in pre.children) {
      if ((child.localName ?? '') == 'code') {
        final language = fromClass(_attr(child, 'class'));
        if (language != null) return language;
        final codeData = _attr(child, 'data-lang').trim();
        if (codeData.isNotEmpty) return codeData.toLowerCase();
      }
    }
    return '';
  }

  List<String> _renderList(dom.Element list) {
    final ordered = (list.localName ?? '') == 'ol';
    final start = ordered ? (int.tryParse(_attr(list, 'start')) ?? 1) : 1;
    final lines = <String>[];
    var index = 0;
    for (final child in list.children) {
      final tag = child.localName ?? '';
      if (tag != 'li') continue;
      final marker = ordered ? '${start + index}. ' : '- ';
      index++;
      final content = _renderListItem(child);
      if (content.isEmpty) {
        lines.add(marker.trimRight());
        continue;
      }
      lines.add('$marker${content.first}');
      final padding = ' ' * marker.length;
      for (final line in content.skip(1)) {
        lines.add(line.isEmpty ? '' : '$padding$line');
      }
    }
    return lines;
  }

  List<String> _renderListItem(dom.Element item) {
    final lines = <String>[];
    final inline = <dom.Node>[];

    void appendBlockLines(List<String> block, {required bool blankBefore}) {
      if (block.isEmpty) return;
      if (blankBefore && lines.isNotEmpty && lines.last.isNotEmpty) {
        lines.add('');
      }
      lines.addAll(block);
    }

    void flushInline() {
      if (inline.isEmpty) return;
      final text = _renderInlineBlock(inline);
      inline.clear();
      if (text.isEmpty) return;
      appendBlockLines(text.split('\n'), blankBefore: lines.isNotEmpty);
    }

    for (final node in item.nodes) {
      if (node is dom.Text) {
        inline.add(node);
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = node.localName ?? '';
      if (tag == 'ul' || tag == 'ol' || tag == 'menu') {
        flushInline();
        final nested = _renderList(node);
        if (nested.isNotEmpty) {
          if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
          lines.addAll(nested);
        }
      } else if (_blockTags.contains(tag)) {
        flushInline();
        final blocks = _renderBlockElement(node);
        for (final block in blocks) {
          appendBlockLines(block.split('\n'), blankBefore: lines.isNotEmpty);
        }
      } else if (_skipTags.contains(tag)) {
        if (tag == 'input' && _checkboxState(node) != null) {
          // Чекбокс обрабатывается ниже через _checkboxPrefix.
        }
      } else {
        inline.add(node);
      }
    }
    flushInline();
    final checkbox = _checkboxPrefix(item);
    if (checkbox != null && lines.isNotEmpty) {
      lines[0] = '$checkbox${lines.first}';
    }
    return lines;
  }

  bool? _checkboxState(dom.Element input) {
    if ((input.localName ?? '') != 'input') return null;
    if (_attr(input, 'type').toLowerCase() != 'checkbox') return null;
    return _hasAttr(input, 'checked');
  }

  String? _checkboxPrefix(dom.Element item) {
    for (final node in item.nodes) {
      if (node is dom.Text && node.data.trim().isEmpty) continue;
      if (node is! dom.Element) break;
      final tag = node.localName ?? '';
      if (tag == 'input') {
        final state = _checkboxState(node);
        if (state != null) return state ? '[x] ' : '[ ] ';
        break;
      }
      if (tag == 'p' || tag == 'div' || tag == 'label' || tag == 'span') {
        for (final inner in node.nodes) {
          if (inner is dom.Text && inner.data.trim().isEmpty) continue;
          if (inner is dom.Element) {
            if ((inner.localName ?? '') == 'input') {
              final state = _checkboxState(inner);
              if (state != null) return state ? '[x] ' : '[ ] ';
            } else if ((inner.localName ?? '') == 'label') {
              for (final labelChild in inner.nodes) {
                if (labelChild is dom.Element &&
                    (labelChild.localName ?? '') == 'input') {
                  final state = _checkboxState(labelChild);
                  if (state != null) return state ? '[x] ' : '[ ] ';
                }
              }
            }
          }
          break;
        }
        break;
      }
      break;
    }
    return null;
  }

  String _renderTable(dom.Element table) {
    final rows = <List<_TableCell>>[];
    String caption = '';

    void collectRows(dom.Element parent) {
      for (final child in parent.children) {
        final tag = child.localName ?? '';
        if (tag == 'tr') {
          final cells = <_TableCell>[];
          for (final cell in child.children) {
            final cellTag = cell.localName ?? '';
            if (cellTag != 'th' && cellTag != 'td') continue;
            final text = renderBlocks(cell.nodes)
                .map((block) => block.trim())
                .where((block) => block.isNotEmpty)
                .join('<br>')
                .replaceAll('\n', '<br>')
                .replaceAll('|', r'\|')
                .trim();
            final align = _cellAlignment(cell);
            final colspan = (int.tryParse(_attr(cell, 'colspan')) ?? 1).clamp(
              1,
              64,
            );
            cells.add(_TableCell(text: text, align: align));
            for (var i = 1; i < colspan; i++) {
              cells.add(_TableCell(text: '', align: align));
            }
          }
          if (cells.isNotEmpty) rows.add(cells);
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          collectRows(child);
        }
      }
    }

    for (final child in table.children) {
      if ((child.localName ?? '') == 'caption') {
        caption = _renderInlineBlock(child.nodes).trim();
      }
    }
    collectRows(table);
    if (rows.isEmpty) return caption;
    var columns = 0;
    for (final row in rows) {
      if (row.length > columns) columns = row.length;
    }
    if (columns == 0) return caption;

    String cellText(List<_TableCell> row, int index) =>
        index < row.length ? row[index].text : '';

    final header = rows.first;
    final aligns = List<String?>.generate(
      columns,
      (index) => index < header.length ? header[index].align : null,
    );
    final buffer = StringBuffer();
    if (caption.isNotEmpty) {
      buffer
        ..writeln('**$caption**')
        ..writeln();
    }
    buffer.writeln(
      '| ${List<String>.generate(columns, (i) => cellText(header, i)).join(' | ')} |',
    );
    buffer.writeln(
      '| ${List<String>.generate(columns, (i) {
        switch (aligns[i]) {
          case 'center':
            return ':---:';
          case 'right':
            return '---:';
          case 'left':
            return ':---';
          default:
            return '---';
        }
      }).join(' | ')} |',
    );
    for (final row in rows.skip(1)) {
      buffer.writeln(
        '| ${List<String>.generate(columns, (i) => cellText(row, i)).join(' | ')} |',
      );
    }
    return buffer.toString().trim();
  }

  String? _cellAlignment(dom.Element cell) {
    final align = _attr(cell, 'align').trim().toLowerCase();
    if (align == 'center' || align == 'right' || align == 'left') {
      return align;
    }
    final style = _attr(cell, 'style').toLowerCase();
    final match = RegExp(r'text-align\s*:\s*(left|center|right)')
        .firstMatch(style);
    return match?.group(1);
  }

  String _renderInlineBlock(Iterable<dom.Node> nodes) {
    final raw = _renderInline(nodes);
    return raw
        .replaceAll('\u00A0', ' ')
        .replaceFirst(RegExp(r'^[ \t\r\n]+'), '')
        .replaceFirst(RegExp(r'[ \t\r\n]+$'), '');
  }

  String _renderInline(Iterable<dom.Node> nodes) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      buffer.write(_renderInlineNode(node));
    }
    return buffer.toString();
  }

  String _renderInlineNode(dom.Node node) {
    if (node is dom.Text) {
      final normalized = node.data.replaceAll(RegExp(r'\s+'), ' ');
      return _escapeText(normalized);
    }
    if (node is! dom.Element) return '';
    final tag = node.localName ?? '';
    if (_skipTags.contains(tag)) return '';
    switch (tag) {
      case 'br':
        return '  \n';
      case 'wbr':
        return '';
      case 'img':
        return _renderImage(node);
      case 'a':
        return _renderLink(node);
      case 'code':
      case 'kbd':
      case 'samp':
      case 'tt':
        final text = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (text.isEmpty) return '';
        return _codeSpan(text);
      case 'strong':
      case 'b':
        return _wrapInline(_renderInline(node.nodes), '**', '**');
      case 'em':
      case 'i':
      case 'cite':
      case 'dfn':
        return _wrapInline(_renderInline(node.nodes), '*', '*');
      case 'del':
      case 's':
      case 'strike':
        return _wrapInline(_renderInline(node.nodes), '~~', '~~');
      case 'q':
        final content = _renderInline(node.nodes).trim();
        if (content.isEmpty) return '';
        return '«$content»';
      case 'abbr':
        final content = _renderInline(node.nodes).trim();
        final title = _attr(node, 'title').trim();
        if (title.isEmpty) return content;
        return '$content ($title)';
      case 'sup':
      case 'sub':
      case 'u':
      case 'mark':
      case 'small':
      case 'big':
      case 'font':
      case 'span':
      case 'label':
      case 'time':
      case 'ins':
        return _renderInline(node.nodes);
      default:
        if (_blockTags.contains(tag)) {
          // Вложенный блок внутри инлайн-контекста: отделяем пробелом.
          final inner = _renderInline(node.nodes).trim();
          return inner.isEmpty ? '' : ' $inner ';
        }
        return _renderInline(node.nodes);
    }
  }

  String _renderImage(dom.Element element) {
    final src = _attr(element, 'src').trim();
    final alt = _attr(element, 'alt').trim();
    if (src.isEmpty) return _escapeText(alt);
    final title = _attr(element, 'title').trim();
    final destination = _linkDestination(src);
    final titlePart = title.isEmpty ? '' : ' "${title.replaceAll('"', r'\"')}"';
    return '![${_escapeLinkLabel(alt)}]($destination$titlePart)';
  }

  String _renderLink(dom.Element element) {
    final href = _attr(element, 'href').trim();
    final inner = _renderInline(element.nodes).trim();
    if (href.isEmpty || _isUnsafeHref(href)) {
      return inner;
    }
    final text = inner.isEmpty ? _escapeText(href) : inner;
    final title = _attr(element, 'title').trim();
    final titlePart = title.isEmpty ? '' : ' "${title.replaceAll('"', r'\"')}"';
    return '[$text](${_linkDestination(href)}$titlePart)';
  }

  bool _isUnsafeHref(String href) {
    final lower = href.trim().toLowerCase();
    return lower.startsWith('javascript:') || lower.startsWith('vbscript:');
  }

  String _linkDestination(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\r\n]+'), '').trim();
    if (cleaned.contains(' ') ||
        cleaned.contains('(') ||
        cleaned.contains(')') ||
        cleaned.contains('<') ||
        cleaned.contains('>')) {
      return '<${cleaned.replaceAll('<', '%3C').replaceAll('>', '%3E')}>';
    }
    return cleaned;
  }

  String _codeSpan(String text) {
    var longest = 0;
    var current = 0;
    for (final code in text.codeUnits) {
      if (code == 0x60) {
        current++;
        if (current > longest) longest = current;
      } else {
        current = 0;
      }
    }
    final delimiter = '`' * (longest + 1);
    final needsPadding = text.startsWith('`') || text.endsWith('`');
    final body = needsPadding ? ' $text ' : text;
    return '$delimiter$body$delimiter';
  }

  String _wrapInline(String raw, String open, String close) {
    final match = RegExp(r'^(\s*)([\s\S]*?)(\s*)$').firstMatch(raw);
    if (match == null) return raw;
    final leading = match.group(1)!;
    final core = match.group(2)!;
    final trailing = match.group(3)!;
    if (core.isEmpty) return raw;
    return '$leading$open$core$close$trailing';
  }

  String _escapeText(String text) {
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      switch (char) {
        case '\\':
        case '*':
        case '_':
        case '`':
        case '[':
        case ']':
        case '~':
          buffer
            ..write('\\')
            ..write(char);
        case '<':
          buffer.write('&lt;');
        case '>':
          buffer.write('&gt;');
        default:
          buffer.write(char);
      }
    }
    return buffer.toString();
  }

  String _escapeLinkLabel(String text) => text
      .replaceAll('\\', r'\\')
      .replaceAll('[', r'\[')
      .replaceAll(']', r'\]');

  String _attr(dom.Element element, String name) {
    for (final entry in element.attributes.entries) {
      final key = entry.key;
      final keyName = key is String
          ? key.toLowerCase()
          : key.toString().toLowerCase();
      if (keyName == name || keyName.endsWith(':$name')) {
        return entry.value;
      }
    }
    return '';
  }

  bool _hasAttr(dom.Element element, String name) {
    for (final key in element.attributes.keys) {
      final keyName = key is String
          ? key.toLowerCase()
          : key.toString().toLowerCase();
      if (keyName == name || keyName.endsWith(':$name')) return true;
    }
    return false;
  }
}

class _TableCell {
  const _TableCell({required this.text, required this.align});

  final String text;
  final String? align;
}
