import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Ошибка формата/разбора электронной книги (EPUB/FB2).
class BookFormatException implements Exception {
  const BookFormatException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Встроенный ресурс книги (изображение/обложка) с относительным путём внутри архива.
class BookAsset {
  const BookAsset({required this.path, required this.bytes, this.mediaType});

  final String path;
  final Uint8List bytes;
  final String? mediaType;

  String get fileName => p.posix.basename(path);

  bool get isImage {
    final type = mediaType?.toLowerCase();
    if (type != null && type.startsWith('image/')) return true;
    return RegExp(
      r'\.(png|jpe?g|gif|webp|bmp|svg|avif)$',
      caseSensitive: false,
    ).hasMatch(path);
  }
}

/// Глава книги: заголовок, исходный HTML-фрагмент (если был) и простой текст.
class BookChapter {
  const BookChapter({this.title = '', this.html, this.text = ''});

  factory BookChapter.fromHtml(String html, {String title = ''}) {
    return BookChapter(
      title: title,
      html: html,
      text: BookHtml.toPlainText(html),
    );
  }

  final String title;
  final String? html;
  final String text;

  /// Текст главы для простого вывода (использует [text], иначе конвертирует HTML).
  String get plainBody {
    final value = text.trim();
    if (value.isNotEmpty || html == null) return value;
    return BookHtml.toPlainText(html!);
  }

  /// Текст главы в Markdown (конвертирует [html], если он есть).
  String get markdownBody {
    final htmlValue = html;
    if (htmlValue != null && htmlValue.trim().isNotEmpty) {
      return BookHtml.toMarkdown(htmlValue);
    }
    return text.trim();
  }
}

/// Универсальная модель книги: метаданные, главы и встроенные ресурсы.
class BookDocument {
  const BookDocument({
    this.title = '',
    this.authors = const <String>[],
    this.language,
    this.chapters = const <BookChapter>[],
    this.assets = const <BookAsset>[],
    this.coverAssetPath,
    this.sourceFormat,
  });

  static const String untitled = 'Без названия';

  final String title;
  final List<String> authors;
  final String? language;
  final List<BookChapter> chapters;
  final List<BookAsset> assets;
  final String? coverAssetPath;
  final String? sourceFormat;

  String get authorLine => authors
      .map((author) => author.trim())
      .where((a) => a.isNotEmpty)
      .join(', ');

  String get author => authorLine;

  String get displayTitle => title.trim().isEmpty ? untitled : title.trim();

  bool get hasContent => chapters.any(
    (chapter) =>
        chapter.plainBody.isNotEmpty || chapter.title.trim().isNotEmpty,
  );

  BookAsset? get coverAsset {
    final target = coverAssetPath;
    if (target != null && target.isNotEmpty) {
      for (final asset in assets) {
        if (asset.path == target) return asset;
      }
    }
    for (final asset in assets) {
      if (asset.isImage && asset.fileName.toLowerCase().contains('cover')) {
        return asset;
      }
    }
    return null;
  }

  /// Простой текст книги: заголовок, авторы, затем главы.
  String toPlainText() {
    final blocks = <String>[];
    final titleText = title.trim();
    if (titleText.isNotEmpty) blocks.add(titleText);
    final authorsText = authorLine;
    if (authorsText.isNotEmpty) blocks.add(authorsText);
    for (final chapter in chapters) {
      final chapterTitle = chapter.title.trim();
      if (chapterTitle.isNotEmpty) blocks.add(chapterTitle);
      final body = chapter.plainBody;
      if (body.isNotEmpty) blocks.add(body);
    }
    if (blocks.isEmpty) return '';
    return '${blocks.join('\n\n')}\n';
  }

  /// Markdown-представление книги (главы конвертируются из HTML при наличии).
  String toMarkdown() {
    final blocks = <String>[];
    final titleText = title.trim();
    if (titleText.isNotEmpty) blocks.add('# $titleText');
    final authorsText = authorLine;
    if (authorsText.isNotEmpty) blocks.add('*$authorsText*');
    for (final chapter in chapters) {
      final chapterTitle = chapter.title.trim();
      if (chapterTitle.isNotEmpty) blocks.add('## $chapterTitle');
      final body = chapter.markdownBody.trim();
      if (body.isNotEmpty) blocks.add(body);
    }
    if (blocks.isEmpty) return '';
    return '${blocks.join('\n\n')}\n';
  }

  /// Полный HTML-документ с экранированием текста и заголовков.
  String toHtml() {
    final buffer = StringBuffer();
    buffer.write('<!DOCTYPE html>\n<html');
    final lang = language?.trim();
    if (lang != null && lang.isNotEmpty) {
      buffer.write(' lang="${BookHtml.escapeHtml(lang)}"');
    }
    buffer.write(
      '>\n<head>\n<meta charset="utf-8">\n'
      '<title>${BookHtml.escapeHtml(displayTitle)}</title>\n'
      '</head>\n<body>\n',
    );
    final titleText = title.trim();
    if (titleText.isNotEmpty) {
      buffer.write('<h1>${BookHtml.escapeHtml(titleText)}</h1>\n');
    }
    final authorsText = authorLine;
    if (authorsText.isNotEmpty) {
      buffer.write(
        '<p class="authors">${BookHtml.escapeHtml(authorsText)}</p>\n',
      );
    }
    for (final chapter in chapters) {
      buffer.write('<section class="chapter">\n');
      final chapterTitle = chapter.title.trim();
      if (chapterTitle.isNotEmpty) {
        buffer.write('<h2>${BookHtml.escapeHtml(chapterTitle)}</h2>\n');
      }
      final body = chapter.plainBody;
      for (final paragraph in body.split(RegExp(r'\n\s*\n'))) {
        final text = paragraph.trim();
        if (text.isEmpty) continue;
        final lines = text
            .split('\n')
            .map((line) => BookHtml.escapeHtml(line.trim()))
            .join('<br>\n');
        buffer.write('<p>$lines</p>\n');
      }
      buffer.write('</section>\n');
    }
    buffer.write('</body>\n</html>\n');
    return buffer.toString();
  }
}

/// Конвертер HTML/XHTML-фрагментов в Markdown и простой текст.
///
/// Поддерживает заголовки `h1`–`h6`, абзацы `p`, переносы `br`, списки
/// `ul`/`ol`/`li`, `strong`/`em`, `blockquote`, `hr`, ссылки, `img` (alt),
/// `pre`/`code`; декодирует HTML-сущности и вырезает `script`/`style`/`head`.
abstract final class BookHtml {
  static String toMarkdown(String html) =>
      _HtmlRenderer(mode: _RenderMode.markdown).render(html);

  static String toPlainText(String html) =>
      _HtmlRenderer(mode: _RenderMode.plain).render(html);

  static String decodeEntities(String input) => _decodeEntities(input);

  static String escapeHtml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

enum _RenderMode { markdown, plain }

const Set<String> _voidTags = <String>{
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

const Set<String> _skippedTags = <String>{
  'head',
  'script',
  'style',
  'noscript',
  'template',
  'svg',
  'math',
};

const Set<String> _blockTags = <String>{
  'html',
  'body',
  'div',
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'li',
  'blockquote',
  'pre',
  'hr',
  'table',
  'thead',
  'tbody',
  'tfoot',
  'tr',
  'td',
  'th',
  'section',
  'article',
  'header',
  'footer',
  'aside',
  'main',
  'figure',
  'figcaption',
  'dl',
  'dt',
  'dd',
  'address',
  'details',
  'summary',
  'center',
};

const Map<String, String> _namedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': '\u00A0',
  'shy': '\u00AD',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
  'lsaquo': '\u2039',
  'rsaquo': '\u203A',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'sbquo': '\u201A',
  'bdquo': '\u201E',
  'bull': '\u2022',
  'middot': '\u00B7',
  'copy': '\u00A9',
  'reg': '\u00AE',
  'trade': '\u2122',
  'deg': '\u00B0',
  'plusmn': '\u00B1',
  'times': '\u00D7',
  'divide': '\u00F7',
  'minus': '\u2212',
  'frac12': '\u00BD',
  'frac14': '\u00BC',
  'frac34': '\u00BE',
  'sup1': '\u00B9',
  'sup2': '\u00B2',
  'sup3': '\u00B3',
  'micro': '\u00B5',
  'para': '\u00B6',
  'sect': '\u00A7',
  'euro': '\u20AC',
  'pound': '\u00A3',
  'yen': '\u00A5',
  'cent': '\u00A2',
  'curren': '\u00A4',
  'iexcl': '\u00A1',
  'iquest': '\u00BF',
  'ordf': '\u00AA',
  'ordm': '\u00BA',
  'not': '\u00AC',
  'macr': '\u00AF',
  'acute': '\u00B4',
  'cedil': '\u00B8',
  'uml': '\u00A8',
  'brvbar': '\u00A6',
  'ensp': '\u2002',
  'emsp': '\u2003',
  'thinsp': '\u2009',
  'zwnj': '\u200C',
  'zwj': '\u200D',
  'lrm': '\u200E',
  'rlm': '\u200F',
  'larr': '\u2190',
  'uarr': '\u2191',
  'rarr': '\u2192',
  'darr': '\u2193',
  'harr': '\u2194',
  'oelig': '\u0153',
  'scaron': '\u0161',
  'yuml': '\u00FF',
  'fnof': '\u0192',
  'circ': '\u02C6',
  'tilde': '\u02DC',
  'aacute': '\u00E1',
  'agrave': '\u00E0',
  'acirc': '\u00E2',
  'atilde': '\u00E3',
  'auml': '\u00E4',
  'aring': '\u00E5',
  'aelig': '\u00E6',
  'ccedil': '\u00E7',
  'eacute': '\u00E9',
  'egrave': '\u00E8',
  'ecirc': '\u00EA',
  'euml': '\u00EB',
  'iacute': '\u00ED',
  'igrave': '\u00EC',
  'icirc': '\u00EE',
  'iuml': '\u00EF',
  'ntilde': '\u00F1',
  'oacute': '\u00F3',
  'ograve': '\u00F2',
  'ocirc': '\u00F4',
  'otilde': '\u00F5',
  'ouml': '\u00F6',
  'oslash': '\u00F8',
  'uacute': '\u00FA',
  'ugrave': '\u00F9',
  'ucirc': '\u00FB',
  'uuml': '\u00FC',
  'yacute': '\u00FD',
  'szlig': '\u00DF',
};

String _decodeEntities(String input) {
  if (!input.contains('&')) return input;
  return input.replaceAllMapped(
    RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[A-Za-z][A-Za-z0-9]+);'),
    (match) {
      final body = match.group(1)!;
      if (body.startsWith('#x') || body.startsWith('#X')) {
        final code = int.tryParse(body.substring(2), radix: 16);
        if (code == null) return match.group(0)!;
        return _codePointToString(code);
      }
      if (body.startsWith('#')) {
        final code = int.tryParse(body.substring(1));
        if (code == null) return match.group(0)!;
        return _codePointToString(code);
      }
      return _namedEntities[body] ?? match.group(0)!;
    },
  );
}

String _codePointToString(int code) {
  if (code <= 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
    return '\uFFFD';
  }
  return String.fromCharCode(code);
}

class _HtmlNode {
  _HtmlNode.element(this.tag, this.attributes) : text = null;

  _HtmlNode.text(this.text) : tag = null, attributes = const <String, String>{};

  final String? tag;
  final String? text;
  final Map<String, String> attributes;
  final List<_HtmlNode> children = <_HtmlNode>[];

  bool get isText => text != null;
  bool get isElement => tag != null;
}

class _HtmlRenderer {
  _HtmlRenderer({required this.mode});

  final _RenderMode mode;

  String render(String html) {
    final nodes = _parseHtml(html);
    return _normalize(_renderBlocks(nodes));
  }

  String _normalize(String text) {
    var result = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n{3,}', '\n\n');
    if (mode == _RenderMode.plain) {
      result = result
          .split('\n')
          .map((line) => line.replaceFirst(RegExp(r'[ \t]+$'), ''))
          .join('\n');
    }
    return result.trim();
  }

  String _renderBlocks(List<_HtmlNode> nodes) {
    final blocks = <String>[];
    final inline = StringBuffer();

    void flushInline() {
      final text = inline.toString().trim();
      inline.clear();
      if (text.isNotEmpty) blocks.add(text);
    }

    for (final node in nodes) {
      if (node.isText) {
        final text = _renderText(node.text!);
        if (text.isNotEmpty) inline.write(text);
        continue;
      }
      final tag = node.tag!;
      if (tag == 'br') {
        inline.write(mode == _RenderMode.markdown ? '  \n' : '\n');
        continue;
      }
      if (_blockTags.contains(tag)) {
        flushInline();
        final block = _renderBlock(node).trim();
        if (block.isNotEmpty) blocks.add(block);
      } else {
        final inlineText = _renderInline(node);
        if (inlineText.isNotEmpty) inline.write(inlineText);
      }
    }
    flushInline();
    return blocks.join('\n\n');
  }

  String _renderText(String raw) {
    var text = raw.replaceAll('\u00A0', ' ');
    final leadingSpace = RegExp(r'^\s').hasMatch(text);
    final trailingSpace = RegExp(r'\s$').hasMatch(text);
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return '';
    if (leadingSpace) text = ' $text';
    if (trailingSpace) text = '$text ';
    return text;
  }

  String _renderInlines(List<_HtmlNode> nodes) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      if (node.isText) {
        buffer.write(_renderText(node.text!));
      } else {
        buffer.write(_renderInline(node));
      }
    }
    return buffer.toString();
  }

  String _attribute(_HtmlNode node, String name) {
    final direct = node.attributes[name];
    if (direct != null) return direct;
    for (final entry in node.attributes.entries) {
      if (entry.key.endsWith(':$name')) return entry.value;
    }
    return '';
  }

  String _wrapInline(String inner, String left, String right) {
    if (inner.trim().isEmpty) return inner;
    final leading = RegExp(r'^\s*').firstMatch(inner)!.group(0)!;
    final trailing = RegExp(r'\s*$').firstMatch(inner)!.group(0)!;
    final core = inner.trim();
    return '$leading$left$core$right$trailing';
  }

  String _renderInline(_HtmlNode node) {
    if (node.isText) return _renderText(node.text!);
    final tag = node.tag!;
    switch (tag) {
      case 'br':
        return mode == _RenderMode.markdown ? '  \n' : '\n';
      case 'wbr':
        return '';
      case 'img':
        final alt = _attribute(node, 'alt').trim();
        final fallbackAlt = alt.isNotEmpty
            ? alt
            : _attribute(node, 'title').trim();
        final src = _attribute(node, 'src').trim();
        if (mode == _RenderMode.markdown) {
          if (src.isNotEmpty) return '![$fallbackAlt]($src)';
          return fallbackAlt;
        }
        if (fallbackAlt.isNotEmpty) return fallbackAlt;
        return src;
      case 'a':
        final inner = _renderInlines(node.children);
        final text = inner.trim();
        final href = _attribute(node, 'href').trim();
        if (href.isEmpty) return inner;
        if (mode == _RenderMode.markdown) {
          return '[${text.isEmpty ? href : text}]($href)';
        }
        if (text.isEmpty) return href;
        if (text == href) return text;
        return '$text ($href)';
      case 'strong':
      case 'b':
        final inner = _renderInlines(node.children);
        if (mode == _RenderMode.plain) return inner;
        return _wrapInline(inner, '**', '**');
      case 'em':
      case 'i':
        final inner = _renderInlines(node.children);
        if (mode == _RenderMode.plain) return inner;
        return _wrapInline(inner, '*', '*');
      case 's':
      case 'del':
      case 'strike':
        final inner = _renderInlines(node.children);
        if (mode == _RenderMode.plain) return inner;
        return _wrapInline(inner, '~~', '~~');
      case 'code':
        final inner = _renderInlines(node.children);
        final core = inner.trim();
        if (core.isEmpty) return inner;
        if (mode == _RenderMode.plain) return core;
        var fence = '`';
        while (core.contains(fence)) {
          fence = '$fence`';
        }
        return _wrapInline(inner, fence, fence);
      case 'sub':
      case 'sup':
      case 'u':
      case 'small':
      case 'mark':
      case 'abbr':
      case 'span':
      case 'font':
      case 'label':
      case 'q':
      case 'cite':
      case 'time':
      case 'bdi':
      case 'bdo':
      case 'ruby':
      case 'rt':
      case 'rp':
        return _renderInlines(node.children);
      default:
        return _renderInlines(node.children);
    }
  }

  String _renderBlock(_HtmlNode node) {
    final tag = node.tag!;
    final headingLevel = _headingLevel(tag);
    if (headingLevel != null) {
      final text = _renderInlines(node.children)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isEmpty) return '';
      if (mode == _RenderMode.markdown) {
        return '${'#' * headingLevel} $text';
      }
      return text;
    }
    switch (tag) {
      case 'p':
        return _renderInlines(node.children).trim();
      case 'ul':
        return _renderList(node, ordered: false, depth: 0);
      case 'ol':
        return _renderList(node, ordered: true, depth: 0);
      case 'blockquote':
        final inner = _renderBlocks(node.children).trim();
        if (inner.isEmpty) return '';
        if (mode == _RenderMode.plain) return inner;
        return inner
            .split('\n')
            .map((line) => line.isEmpty ? '>' : '> $line')
            .join('\n');
      case 'pre':
        return _renderPre(node);
      case 'hr':
        return mode == _RenderMode.markdown ? '---' : '----------';
      case 'table':
        return _renderTable(node);
      case 'li':
        return _renderListItem(node, ordered: false, number: 1, depth: 0);
      default:
        return _renderBlocks(node.children);
    }
  }

  int? _headingLevel(String tag) {
    if (tag.length != 2 || !tag.startsWith('h')) return null;
    final level = int.tryParse(tag.substring(1));
    if (level == null || level < 1 || level > 6) return null;
    return level;
  }

  String _renderList(
    _HtmlNode list, {
    required bool ordered,
    required int depth,
  }) {
    final items = <String>[];
    var number = 1;
    if (ordered) {
      number = int.tryParse(_attribute(list, 'start').trim()) ?? 1;
    }
    for (final child in list.children) {
      if (child.isElement && child.tag == 'li') {
        final item = _renderListItem(
          child,
          ordered: ordered,
          number: number,
          depth: depth,
        );
        if (item.trim().isNotEmpty) {
          items.add(item);
          if (ordered) number++;
        }
      } else if (child.isElement && (child.tag == 'ul' || child.tag == 'ol')) {
        final nested = _renderList(
          child,
          ordered: child.tag == 'ol',
          depth: depth + 1,
        );
        if (nested.trim().isNotEmpty) items.add(nested);
      } else if (child.isText) {
        final text = _renderText(child.text!).trim();
        if (text.isNotEmpty) {
          final marker = ordered
              ? '$number. '
              : (mode == _RenderMode.markdown ? '- ' : '• ');
          final indent = '  ' * depth;
          items.add('$indent$marker$text');
          if (ordered) number++;
        }
      }
    }
    return items.join('\n');
  }

  String _renderListItem(
    _HtmlNode li, {
    required bool ordered,
    required int number,
    required int depth,
  }) {
    final contentBlocks = <String>[];
    final inline = StringBuffer();
    final nestedLists = <String>[];

    void flushInline() {
      final text = inline.toString().trim();
      inline.clear();
      if (text.isNotEmpty) contentBlocks.add(text);
    }

    for (final child in li.children) {
      if (child.isText) {
        final text = _renderText(child.text!);
        if (text.isNotEmpty) inline.write(text);
        continue;
      }
      final tag = child.tag!;
      if (tag == 'ul' || tag == 'ol') {
        flushInline();
        final nested = _renderList(
          child,
          ordered: tag == 'ol',
          depth: depth + 1,
        );
        if (nested.trim().isNotEmpty) nestedLists.add(nested);
      } else if (tag == 'p' ||
          tag == 'div' ||
          tag == 'section' ||
          tag == 'blockquote' ||
          tag == 'pre' ||
          tag == 'table' ||
          _headingLevel(tag) != null) {
        flushInline();
        final block = _renderBlock(child).trim();
        if (block.isNotEmpty) contentBlocks.add(block);
      } else {
        inline.write(_renderInline(child));
      }
    }
    flushInline();

    final content = contentBlocks.join('\n\n');
    if (content.isEmpty && nestedLists.isEmpty) return '';
    final marker = ordered
        ? '$number. '
        : (mode == _RenderMode.markdown ? '- ' : '• ');
    final indent = '  ' * depth;
    final continuationIndent = '$indent${' ' * marker.length}';
    final result = StringBuffer();
    if (content.isEmpty) {
      result.write('$indent$marker'.trimRight());
    } else {
      final lines = content.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (i == 0) {
          result.write('$indent$marker$line');
        } else if (line.isEmpty) {
          result.write('\n');
        } else {
          result.write('\n$continuationIndent$line');
        }
      }
    }
    for (final nested in nestedLists) {
      result.write('\n$nested');
    }
    return result.toString();
  }

  String _rawText(_HtmlNode node) {
    final buffer = StringBuffer();
    void visit(_HtmlNode current) {
      if (current.isText) {
        buffer.write(current.text);
        return;
      }
      if (current.tag == 'br') {
        buffer.write('\n');
        return;
      }
      for (final child in current.children) {
        visit(child);
      }
    }

    visit(node);
    return buffer.toString();
  }

  String _renderPre(_HtmlNode node) {
    final raw = _rawText(node).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final content = raw.trimRight();
    if (content.trim().isEmpty) return '';
    if (mode == _RenderMode.plain) return content;
    var fence = '```';
    while (content.contains(fence)) {
      fence = '$fence`';
    }
    return '$fence\n$content\n$fence';
  }

  String _renderTable(_HtmlNode node) {
    final rows = <List<String>>[];
    void visit(_HtmlNode current) {
      for (final child in current.children) {
        if (!child.isElement) continue;
        final tag = child.tag!;
        if (tag == 'tr') {
          final cells = <String>[];
          for (final cell in child.children) {
            if (cell.isElement && (cell.tag == 'td' || cell.tag == 'th')) {
              cells.add(
                _renderInlines(cell.children)
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .replaceAll('|', r'\|')
                    .trim(),
              );
            }
          }
          if (cells.any((cell) => cell.isNotEmpty)) {
            rows.add(cells);
          }
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          visit(child);
        }
      }
    }

    visit(node);
    if (rows.isEmpty) return '';
    var columns = 0;
    for (final row in rows) {
      if (row.length > columns) columns = row.length;
    }
    List<String> pad(List<String> row) => <String>[
      for (var i = 0; i < columns; i++) i < row.length ? row[i] : '',
    ];
    if (mode == _RenderMode.plain) {
      return rows.map((row) => pad(row).join(' | ')).join('\n');
    }
    final buffer = StringBuffer()
      ..writeln('| ${pad(rows.first).join(' | ')} |')
      ..writeln('| ${List<String>.filled(columns, '---').join(' | ')} |');
    for (final row in rows.skip(1)) {
      buffer.writeln('| ${pad(row).join(' | ')} |');
    }
    return buffer.toString().trimRight();
  }
}

List<_HtmlNode> _parseHtml(String source) {
  final root = _HtmlNode.element('#root', const <String, String>{});
  final stack = <_HtmlNode>[root];
  var index = 0;
  final length = source.length;

  void addText(String raw, {bool decode = true}) {
    final text = decode ? _decodeEntities(raw) : raw;
    if (text.isEmpty) return;
    stack.last.children.add(_HtmlNode.text(text));
  }

  while (index < length) {
    final lt = source.indexOf('<', index);
    if (lt < 0) {
      addText(source.substring(index));
      break;
    }
    if (lt > index) addText(source.substring(index, lt));
    index = lt;
    if (index + 1 >= length) {
      addText('<', decode: false);
      break;
    }
    final next = source[index + 1];
    final isTagStart =
        (next.codeUnitAt(0) >= 0x41 && next.codeUnitAt(0) <= 0x5A) ||
        (next.codeUnitAt(0) >= 0x61 && next.codeUnitAt(0) <= 0x7A) ||
        next == '/' ||
        next == '!' ||
        next == '?';
    if (!isTagStart) {
      addText('<', decode: false);
      index += 1;
      continue;
    }
    if (source.startsWith('<!--', index)) {
      final end = source.indexOf('-->', index + 4);
      index = end < 0 ? length : end + 3;
      continue;
    }
    if (source.startsWith('<![CDATA[', index)) {
      final end = source.indexOf(']]>', index + 9);
      final content = end < 0
          ? source.substring(index + 9)
          : source.substring(index + 9, end);
      addText(content, decode: false);
      index = end < 0 ? length : end + 3;
      continue;
    }
    if (source.startsWith('<!', index) || source.startsWith('<?', index)) {
      final end = source.indexOf('>', index + 2);
      index = end < 0 ? length : end + 1;
      continue;
    }
    if (source.startsWith('</', index)) {
      final end = source.indexOf('>', index + 2);
      final rawName =
          (end < 0
                  ? source.substring(index + 2)
                  : source.substring(index + 2, end))
              .trim();
      index = end < 0 ? length : end + 1;
      final name = rawName.split(RegExp(r'\s+')).first.toLowerCase();
      for (var k = stack.length - 1; k >= 1; k--) {
        if (stack[k].tag == name) {
          stack.removeRange(k, stack.length);
          break;
        }
      }
      continue;
    }
    final tagEnd = _findTagEnd(source, index + 1);
    if (tagEnd < 0) {
      addText(source.substring(index), decode: false);
      break;
    }
    var raw = source.substring(index + 1, tagEnd).trim();
    index = tagEnd + 1;
    if (raw.isEmpty) continue;
    var selfClosing = false;
    if (raw.endsWith('/')) {
      selfClosing = true;
      raw = raw.substring(0, raw.length - 1).trimRight();
    }
    final nameMatch = RegExp(r'^([A-Za-z][A-Za-z0-9:_\-]*)').firstMatch(raw);
    if (nameMatch == null) continue;
    final tag = nameMatch.group(1)!.toLowerCase();
    final attributes = _parseAttributes(raw.substring(nameMatch.end));
    if (_skippedTags.contains(tag)) {
      if (!selfClosing && !_voidTags.contains(tag)) {
        final endPattern = RegExp(
          '</${RegExp.escape(tag)}\\s*>',
          caseSensitive: false,
        );
        final match = endPattern.firstMatch(source.substring(index));
        index = match == null ? length : index + match.end;
      }
      continue;
    }
    if (tag == 'p' ||
        tag == 'li' ||
        tag == 'dt' ||
        tag == 'dd' ||
        tag == 'tr' ||
        tag == 'td' ||
        tag == 'th') {
      if (stack.length > 1 && stack.last.tag == tag) {
        stack.removeLast();
      }
    }
    final node = _HtmlNode.element(tag, attributes);
    stack.last.children.add(node);
    if (!selfClosing && !_voidTags.contains(tag)) {
      stack.add(node);
    }
  }
  return root.children;
}

int _findTagEnd(String source, int start) {
  String? quote;
  for (var i = start; i < source.length; i++) {
    final char = source[i];
    if (quote != null) {
      if (char == quote) quote = null;
    } else if (char == '"' || char == "'") {
      quote = char;
    } else if (char == '>') {
      return i;
    }
  }
  return -1;
}

Map<String, String> _parseAttributes(String raw) {
  final result = <String, String>{};
  if (raw.trim().isEmpty) return result;
  final pattern = RegExp(
    r'''([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?''',
  );
  for (final match in pattern.allMatches(raw)) {
    final name = match.group(1)!.toLowerCase();
    final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
    result[name] = _decodeEntities(value);
  }
  return result;
}
