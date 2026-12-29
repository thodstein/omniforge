// Лёгкий безопасный разбор HTML-тела письма в блоки и строки для PDF.
//
// Поддерживается базовое форматирование: заголовки h1–h6, параграфы/div,
// переносы `br`, списки `ul`/`ol`/`li`, ссылки `a` (текст + URL), грубое
// выделение `b`/`strong` и `i`/`em`, `pre`, горизонтальные линии `hr`,
// простые HTML-таблицы (`tr`/`td`/`th` → строки с разделителем `|`),
// декодирование HTML-сущностей. Скрипты, стили, `<head>` и комментарии
// удаляются; изображения и CSS не рендерятся.

import 'email_message.dart';

/// Фрагмент текста с грубым стилем.
class EmailHtmlRun {
  const EmailHtmlRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.isLink = false,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool isLink;

  @override
  String toString() => 'EmailHtmlRun(${text.length} симв.)';
}

/// Тип блока HTML-документа.
enum EmailHtmlBlockKind { paragraph, heading, listItem, separator }

/// Абзац/заголовок/пункт списка/разделитель с оформленными фрагментами.
class EmailHtmlBlock {
  const EmailHtmlBlock({
    required this.kind,
    this.headingLevel = 0,
    this.indent = 0,
    this.prefix = '',
    this.runs = const <EmailHtmlRun>[],
  });

  final EmailHtmlBlockKind kind;

  /// Уровень заголовка 1..6 (0 — не заголовок).
  final int headingLevel;

  /// Дополнительный отступ слева в пунктах (вложенность списков/цитат).
  final double indent;

  /// Префикс пункта списка: `• ` или `1. `.
  final String prefix;

  final List<EmailHtmlRun> runs;

  /// Текстовое содержимое блока (без префикса).
  String get text => runs.map((r) => r.text).join();
}

/// Разбор HTML-тела письма. Никогда не бросает исключений на битой разметке.
abstract final class EmailHtmlParser {
  static const Map<String, String> _entities = <String, String>{
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
    'laquo': '«',
    'raquo': '»',
    'lsquo': '‘',
    'rsquo': '’',
    'ldquo': '“',
    'rdquo': '”',
    'bdquo': '„',
    'sbquo': '‚',
    'lsaquo': '‹',
    'rsaquo': '›',
    'mdash': '—',
    'ndash': '–',
    'hellip': '…',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'bull': '•',
    'middot': '·',
    'euro': '€',
    'pound': '£',
    'yen': '¥',
    'sect': '§',
    'deg': '°',
    'plusmn': '±',
    'times': '×',
    'divide': '÷',
    'frac12': '½',
    'frac14': '¼',
    'frac34': '¾',
    'shy': '',
    'zwnj': '',
    'zwj': '',
    'thinsp': ' ',
    'ensp': ' ',
    'emsp': ' ',
    'num': '#',
    'para': '¶',
    'micro': 'µ',
    'sup2': '²',
    'sup3': '³',
    'larr': '←',
    'rarr': '→',
    'uarr': '↑',
    'darr': '↓',
    'harr': '↔',
    'alpha': 'α',
    'beta': 'β',
    'gamma': 'γ',
    'delta': 'δ',
    'pi': 'π',
    'sigma': 'σ',
    'omega': 'ω',
  };

  /// Декодирует именованные (`&nbsp;`, `&laquo;`) и числовые (`&#171;`,
  /// `&#xAB;`) HTML-сущности. Неизвестные сущности сохраняются как есть.
  static String decodeEntities(String input) {
    if (!input.contains('&')) return input;
    return input.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z][A-Za-z0-9]+);'),
      (match) {
        final body = match.group(1)!;
        if (body.startsWith('#')) {
          final isHex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
          final digits = isHex ? body.substring(2) : body.substring(1);
          final code = int.tryParse(digits, radix: isHex ? 16 : 10);
          if (code == null ||
              code <= 0 ||
              code > 0x10FFFF ||
              (code >= 0xD800 && code <= 0xDFFF)) {
            return '';
          }
          return String.fromCharCode(code);
        }
        return _entities[body.toLowerCase()] ?? match.group(0)!;
      },
    );
  }

  /// Разбирает HTML в список блоков.
  static List<EmailHtmlBlock> parse(String html) {
    final source = _stripNonContent(html);
    final parser = _HtmlBlockBuilder();
    var cursor = 0;
    while (cursor < source.length) {
      final lt = source.indexOf('<', cursor);
      if (lt < 0) {
        parser.addText(source.substring(cursor));
        break;
      }
      if (lt > cursor) {
        parser.addText(source.substring(cursor, lt));
      }
      final gt = _findTagEnd(source, lt + 1);
      if (gt < 0) {
        parser.addText(source.substring(lt));
        break;
      }
      parser.handleTag(source.substring(lt + 1, gt));
      cursor = gt + 1;
    }
    return parser.finish();
  }

  /// Извлекает читаемый текст из HTML (без разметки).
  static String toPlainText(String html) {
    final blocks = parse(html);
    final buffer = StringBuffer();
    for (final block in blocks) {
      if (block.kind == EmailHtmlBlockKind.separator) {
        if (buffer.isNotEmpty) buffer.write('\n');
        continue;
      }
      final line = '${block.prefix}${block.text}'.trimRight();
      if (line.trim().isEmpty) continue;
      buffer.writeln(line);
    }
    return buffer.toString().trim();
  }

  static String _stripNonContent(String html) {
    var source = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    source = source.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ');
    source = source.replaceAll(
      RegExp(r'<!\[CDATA\[.*?\]\]>', dotAll: true),
      ' ',
    );
    source = source.replaceAll(RegExp(r'<![^>]*>'), ' ');
    const blockTags = 'script|style|head|noscript|title';
    final paired = RegExp(
      '<($blockTags)\\b[^>]*>.*?</\\1\\s*>',
      caseSensitive: false,
      dotAll: true,
    );
    // Повторяем, чтобы удалить вложенные/последовательные блоки.
    for (var i = 0; i < 8; i++) {
      final next = source.replaceAll(paired, ' ');
      if (next == source) break;
      source = next;
    }
    // Незакрытые script/style/noscript — до конца документа.
    source = source.replaceAll(
      RegExp(
        '<(script|style|noscript)\\b[^>]*>.*\$',
        caseSensitive: false,
        dotAll: true,
      ),
      ' ',
    );
    return source;
  }

  static int _findTagEnd(String source, int start) {
    int? quote;
    for (var i = start; i < source.length; i++) {
      final unit = source.codeUnitAt(i);
      if (quote != null) {
        if (unit == quote) quote = null;
      } else if (unit == 0x22 || unit == 0x27) {
        quote = unit;
      } else if (unit == 0x3E) {
        return i;
      }
    }
    return -1;
  }
}

class _ListState {
  _ListState({required this.ordered});

  final bool ordered;
  int counter = 1;
}

class _LinkFrame {
  _LinkFrame(this.href);

  final String href;
  final StringBuffer text = StringBuffer();
}

class _HtmlBlockBuilder {
  final List<EmailHtmlBlock> _blocks = <EmailHtmlBlock>[];
  final List<EmailHtmlRun> _current = <EmailHtmlRun>[];
  final List<_LinkFrame> _links = <_LinkFrame>[];
  final List<_ListState> _lists = <_ListState>[];

  int _headingLevel = 0;
  double _indent = 0;
  double _quoteIndent = 0;
  String _prefix = '';
  bool _pre = false;
  bool _pendingSpace = false;
  int _boldDepth = 0;
  int _italicDepth = 0;

  void handleTag(String rawTag) {
    var tag = rawTag.trim();
    if (tag.isEmpty) return;
    if (tag.startsWith('!') || tag.startsWith('?')) return;
    final closing = tag.startsWith('/');
    if (closing) tag = tag.substring(1).trim();
    var selfClosing = false;
    if (tag.endsWith('/')) {
      selfClosing = true;
      tag = tag.substring(0, tag.length - 1).trim();
    }
    var nameEnd = 0;
    while (nameEnd < tag.length) {
      final unit = tag.codeUnitAt(nameEnd);
      final isNameChar =
          (unit >= 0x41 && unit <= 0x5A) ||
          (unit >= 0x61 && unit <= 0x7A) ||
          (unit >= 0x30 && unit <= 0x39) ||
          unit == 0x2D ||
          unit == 0x3A;
      if (!isNameChar) break;
      nameEnd++;
    }
    if (nameEnd == 0) return;
    final name = tag.substring(0, nameEnd).toLowerCase();
    final attrPart = tag.substring(nameEnd);
    final attrs = closing
        ? const <String, String>{}
        : _parseAttributes(attrPart);

    if (_handleTableTag(name, closing, attrs)) return;
    if (_handleStructureTag(name, closing, selfClosing, attrs)) return;
    if (closing) {
      _onCloseInline(name);
    } else {
      _onOpenInline(name, attrs);
      if (selfClosing && name == 'br') {
        // br уже обработан в _onOpenInline
      }
    }
  }

  bool _handleTableTag(String name, bool closing, Map<String, String> attrs) {
    switch (name) {
      case 'table':
        if (closing) {
          flushBlock();
        } else {
          flushBlock();
        }
        return true;
      case 'tr':
        flushBlock();
        return true;
      case 'td':
      case 'th':
        if (!closing) {
          if (_current.isNotEmpty) {
            _pushRun(' | ', bold: false, italic: false, link: false);
          }
          if (name == 'th') _boldDepth++;
        } else if (name == 'th') {
          if (_boldDepth > 0) _boldDepth--;
        }
        return true;
      case 'tbody':
      case 'thead':
      case 'tfoot':
      case 'colgroup':
      case 'col':
        return true;
      default:
        return false;
    }
  }

  bool _handleStructureTag(
    String name,
    bool closing,
    bool selfClosing,
    Map<String, String> attrs,
  ) {
    switch (name) {
      case 'br':
        if (!closing) {
          _pendingSpace = false;
          _pushRun('\n', bold: false, italic: false, link: false);
        }
        return true;
      case 'hr':
        if (!closing) {
          flushBlock();
          _blocks.add(const EmailHtmlBlock(kind: EmailHtmlBlockKind.separator));
        }
        return true;
      case 'p':
      case 'div':
      case 'section':
      case 'article':
      case 'header':
      case 'footer':
      case 'main':
      case 'aside':
      case 'figure':
      case 'figcaption':
      case 'address':
      case 'dl':
      case 'dt':
      case 'dd':
        flushBlock();
        return true;
      case 'blockquote':
        if (closing) {
          flushBlock();
          _quoteIndent = _quoteIndent >= 14 ? _quoteIndent - 14 : 0;
        } else {
          flushBlock();
          _quoteIndent += 14;
        }
        return true;
      case 'pre':
        flushBlock();
        _pre = !closing;
        return true;
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        if (closing) {
          flushBlock();
          _headingLevel = 0;
        } else {
          flushBlock();
          _headingLevel = int.parse(name.substring(1));
        }
        return true;
      case 'ul':
      case 'ol':
        flushBlock();
        if (closing) {
          if (_lists.isNotEmpty) _lists.removeLast();
          _indent = _quoteIndent;
        } else {
          _lists.add(_ListState(ordered: name == 'ol'));
          _indent = _quoteIndent + (_lists.length - 1) * 14.0;
        }
        return true;
      case 'li':
        if (closing) {
          flushBlock();
          _prefix = '';
          _indent =
              _quoteIndent + (_lists.isEmpty ? 0 : (_lists.length - 1) * 14.0);
        } else {
          flushBlock();
          String prefix = '• ';
          if (_lists.isNotEmpty) {
            final top = _lists.last;
            if (top.ordered) {
              prefix = '${top.counter}. ';
              top.counter++;
            }
          }
          _prefix = prefix;
          _indent =
              _quoteIndent + (_lists.isEmpty ? 0 : (_lists.length - 1) * 14.0);
        }
        return true;
      case 'html':
      case 'body':
        flushBlock();
        return true;
      default:
        return false;
    }
  }

  void _onOpenInline(String name, Map<String, String> attrs) {
    switch (name) {
      case 'b':
      case 'strong':
        _boldDepth++;
        return;
      case 'i':
      case 'em':
      case 'cite':
      case 'var':
      case 'dfn':
        _italicDepth++;
        return;
      case 'a':
        _links.add(
          _LinkFrame(
            EmailHtmlParser.decodeEntities(attrs['href'] ?? '').trim(),
          ),
        );
        return;
      case 'img':
        // Изображения не рендерятся (только текстовое представление письма).
        return;
      case 'wbr':
        return;
      case 'script':
      case 'style':
        return;
      default:
        return;
    }
  }

  void _onCloseInline(String name) {
    switch (name) {
      case 'b':
      case 'strong':
        if (_boldDepth > 0) _boldDepth--;
        return;
      case 'i':
      case 'em':
      case 'cite':
      case 'var':
      case 'dfn':
        if (_italicDepth > 0) _italicDepth--;
        return;
      case 'a':
        if (_links.isEmpty) return;
        final frame = _links.removeLast();
        final href = frame.href;
        if (href.isEmpty) return;
        final linkText = frame.text.toString().trim();
        if (linkText.isEmpty) {
          _addDirectText(href);
        } else if (linkText != href &&
            !linkText.contains(href) &&
            !href.startsWith('#')) {
          _pendingSpace = false;
          _addDirectText(' ($href)');
        }
        return;
      default:
        return;
    }
  }

  void addText(String raw) {
    if (raw.isEmpty) return;
    if (_pre) {
      _addPreText(raw);
      return;
    }
    final decoded = EmailHtmlParser.decodeEntities(raw);
    _addCollapsedText(decoded);
  }

  void _addPreText(String raw) {
    final decoded = EmailHtmlParser.decodeEntities(raw);
    final normalized = decoded
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\t', '    ');
    if (normalized.isEmpty) return;
    _pushRun(
      normalized,
      bold: _boldDepth > 0 || _headingLevel > 0,
      italic: _italicDepth > 0,
      link: _links.isNotEmpty,
    );
    if (_links.isNotEmpty) _links.last.text.write(normalized);
  }

  void _addCollapsedText(String text) {
    final collapsed = text.replaceAll(RegExp(r'[\s\u00A0]+'), ' ');
    if (collapsed.isEmpty) return;
    var start = 0;
    var end = collapsed.length;
    if (collapsed.startsWith(' ')) {
      _pendingSpace = true;
      start = 1;
    }
    var trailingSpace = false;
    if (end > start && collapsed.endsWith(' ')) {
      trailingSpace = true;
      end -= 1;
    }
    if (end > start) {
      final chunk = collapsed.substring(start, end);
      if (_pendingSpace) {
        // Пробел перед словом: добавляем, только если уже есть текст.
        if (_current.isNotEmpty && !_endsWithSpaceOrNewline()) {
          _pushRun(
            ' ',
            bold: _boldDepth > 0 || _headingLevel > 0,
            italic: _italicDepth > 0,
            link: _links.isNotEmpty,
          );
        }
        _pendingSpace = false;
      }
      _pushRun(
        chunk,
        bold: _boldDepth > 0 || _headingLevel > 0,
        italic: _italicDepth > 0,
        link: _links.isNotEmpty,
      );
      if (_links.isNotEmpty) _links.last.text.write(chunk);
    }
    if (trailingSpace) _pendingSpace = true;
  }

  void _addDirectText(String text) {
    _pushRun(
      text,
      bold: _boldDepth > 0 || _headingLevel > 0,
      italic: _italicDepth > 0,
      link: false,
    );
    if (_links.isNotEmpty) _links.last.text.write(text);
  }

  bool _endsWithSpaceOrNewline() {
    if (_current.isEmpty) return true;
    final last = _current.last.text;
    if (last.isEmpty) return true;
    final unit = last.codeUnitAt(last.length - 1);
    return unit == 0x20 || unit == 0x0A;
  }

  void _pushRun(
    String text, {
    required bool bold,
    required bool italic,
    required bool link,
  }) {
    if (text.isEmpty) return;
    if (_current.isNotEmpty) {
      final prev = _current.last;
      if (prev.bold == bold && prev.italic == italic && prev.isLink == link) {
        _current[_current.length - 1] = EmailHtmlRun(
          '${prev.text}$text',
          bold: bold,
          italic: italic,
          isLink: link,
        );
        return;
      }
    }
    _current.add(EmailHtmlRun(text, bold: bold, italic: italic, isLink: link));
  }

  void flushBlock() {
    _pendingSpace = false;
    if (_current.isEmpty && _prefix.isEmpty) return;
    _trimCurrent();
    if (_current.isEmpty && _prefix.isEmpty) {
      _prefix = '';
      return;
    }
    final runs = List<EmailHtmlRun>.unmodifiable(_current);
    final kind = _headingLevel > 0
        ? EmailHtmlBlockKind.heading
        : (_prefix.isNotEmpty
              ? EmailHtmlBlockKind.listItem
              : EmailHtmlBlockKind.paragraph);
    _blocks.add(
      EmailHtmlBlock(
        kind: kind,
        headingLevel: _headingLevel,
        indent: _indent,
        prefix: _prefix,
        runs: runs,
      ),
    );
    _current.clear();
    _prefix = '';
  }

  void _trimCurrent() {
    while (_current.isNotEmpty) {
      final last = _current.last;
      final trimmed = last.text.replaceFirst(RegExp(r'[ \t\n]+$'), '');
      if (trimmed.isEmpty) {
        _current.removeLast();
        continue;
      }
      if (trimmed != last.text) {
        _current[_current.length - 1] = EmailHtmlRun(
          trimmed,
          bold: last.bold,
          italic: last.italic,
          isLink: last.isLink,
        );
      }
      break;
    }
    while (_current.isNotEmpty) {
      final first = _current.first;
      final trimmed = first.text.replaceFirst(RegExp(r'^[ \t\n]+'), '');
      if (trimmed.isEmpty) {
        _current.removeAt(0);
        continue;
      }
      if (trimmed != first.text) {
        _current[0] = EmailHtmlRun(
          trimmed,
          bold: first.bold,
          italic: first.italic,
          isLink: first.isLink,
        );
      }
      break;
    }
  }

  List<EmailHtmlBlock> finish() {
    flushBlock();
    return List<EmailHtmlBlock>.unmodifiable(_blocks);
  }

  Map<String, String> _parseAttributes(String raw) {
    final attrs = <String, String>{};
    final regex = RegExp(
      r'''([A-Za-z_:][-A-Za-z0-9_:.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?''',
    );
    for (final match in regex.allMatches(raw)) {
      final name = match.group(1)!.toLowerCase();
      final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
      attrs[name] = value;
    }
    return attrs;
  }
}

/// Собирает автономный HTML-документ письма: шапка, тело (безопасно
/// отрендеренное из HTML или текста), список вложений и вложенные письма
/// рекурсивно (до [maxEmbeddedMessageDepth] уровней и
/// [maxRenderedEmbeddedMessages] писем).
abstract final class EmailHtmlBuilder {
  static const int maxRenderedEmbeddedMessages = 20;

  /// Строит HTML-документ письма.
  static String build(EmailMessage message, {String? title}) {
    final buffer = StringBuffer();
    final documentTitle = _htmlResolveTitle(message, title);
    buffer
      ..write('<!DOCTYPE html>\n<html lang="ru">\n<head>\n')
      ..write('<meta charset="utf-8">\n')
      ..write('<title>${_escapeHtmlText(documentTitle)}</title>\n')
      ..write(
        '<style>'
        'body{font-family:-apple-system,Segoe UI,Roboto,Arial,sans-serif;'
        'line-height:1.45;color:#1f2328;margin:24px;}'
        'table.email-headers{border-collapse:collapse;margin:12px 0;}'
        'table.email-headers th{text-align:left;vertical-align:top;'
        'padding:2px 12px 2px 0;color:#5f6b7a;font-weight:600;'
        'white-space:nowrap;}'
        'table.email-headers td{padding:2px 0;vertical-align:top;}'
        'pre.email-text{white-space:pre-wrap;word-break:break-word;'
        'font-family:inherit;}'
        'section.embedded-message{border-left:3px solid #d0d7de;'
        'padding-left:14px;margin:18px 0;}'
        'h2.embedded-heading{font-size:1.15em;}'
        '</style>\n',
      )
      ..write('</head>\n<body>\n');
    final budget = _EmbeddedHtmlBudget(maxRenderedEmbeddedMessages);
    _writeHtmlMessage(
      buffer,
      message,
      isRoot: true,
      depth: 0,
      budget: budget,
      titleOverride: documentTitle,
    );
    if (budget.truncated) {
      buffer.write(
        '<p><em>Часть вложенных писем не показана '
        '(превышен лимит вложенности).</em></p>\n',
      );
    }
    buffer.write('</body>\n</html>\n');
    return buffer.toString();
  }

  static void _writeHtmlMessage(
    StringBuffer buffer,
    EmailMessage message, {
    required bool isRoot,
    required int depth,
    required _EmbeddedHtmlBudget budget,
    String? titleOverride,
  }) {
    if (isRoot) {
      buffer.write(
        '<h1>${_escapeHtmlText(titleOverride ?? _htmlResolveTitle(message, null))}</h1>\n',
      );
    } else {
      final subject = message.subject.trim();
      final heading =
          'Вложенное письмо: ${subject.isEmpty ? 'без темы' : subject}';
      final level = (depth + 1).clamp(2, 4);
      buffer.write(
        '<h$level class="embedded-heading">${_escapeHtmlText(heading)}</h$level>\n',
      );
    }
    _writeHtmlHeaderTable(buffer, message);
    _writeHtmlBody(buffer, message);
    final attachments = message.displayAttachments;
    if (attachments.isNotEmpty) {
      buffer.write('<h3>Вложения (${attachments.length})</h3>\n<ul>\n');
      for (final attachment in attachments) {
        final suffix = StringBuffer(' — ${_formatEmailSize(attachment.size)}');
        if (attachment.isInline) suffix.write(', встроено');
        buffer.write(
          '<li>${_escapeHtmlText(attachment.filename)}'
          '${_escapeHtmlText(suffix.toString())}</li>\n',
        );
      }
      buffer.write('</ul>\n');
    }
    if (message.embeddedMessages.isEmpty) return;
    for (final embedded in message.embeddedMessages) {
      final childDepth = depth + 1;
      if (childDepth > maxEmbeddedMessageDepth || !budget.take()) {
        budget.truncated = true;
        continue;
      }
      buffer.write('<section class="embedded-message">\n');
      _writeHtmlMessage(
        buffer,
        embedded,
        isRoot: false,
        depth: childDepth,
        budget: budget,
      );
      buffer.write('</section>\n');
    }
  }

  static void _writeHtmlHeaderTable(StringBuffer buffer, EmailMessage message) {
    final rows = <(String, String)>[];
    final from = message.from?.display.trim() ?? '';
    rows.add(('От', from.isEmpty ? '—' : from));
    final to = message.to.map((address) => address.display).join(', ').trim();
    rows.add(('Кому', to.isEmpty ? '—' : to));
    final cc = message.cc.map((address) => address.display).join(', ').trim();
    if (cc.isNotEmpty) rows.add(('Копия', cc));
    final bcc = message.bcc.map((address) => address.display).join(', ').trim();
    if (bcc.isNotEmpty) rows.add(('Скрытая копия', bcc));
    final replyTo = message.replyTo
        .map((address) => address.display)
        .join(', ')
        .trim();
    if (replyTo.isNotEmpty) rows.add(('Ответить', replyTo));
    final date = _formatEmailDate(message.date, message.dateRaw);
    rows.add(('Дата', date ?? '—'));
    buffer.write('<table class="email-headers">\n');
    for (final row in rows) {
      buffer.write(
        '<tr><th>${_escapeHtmlText(row.$1)}</th>'
        '<td>${_escapeHtmlText(row.$2)}</td></tr>\n',
      );
    }
    buffer.write('</table>\n');
  }

  static void _writeHtmlBody(StringBuffer buffer, EmailMessage message) {
    final htmlBody = message.htmlBody?.trim();
    if (htmlBody != null && htmlBody.isNotEmpty) {
      final blocks = EmailHtmlParser.parse(htmlBody);
      final hasVisible = blocks.any(
        (block) =>
            block.kind == EmailHtmlBlockKind.separator ||
            block.text.trim().isNotEmpty,
      );
      if (hasVisible) {
        _writeHtmlBlocks(buffer, blocks);
        return;
      }
    }
    final rawText = message.textBody;
    final text = rawText == null
        ? ''
        : rawText
              .replaceAll('\r\n', '\n')
              .replaceAll('\r', '\n')
              .replaceAll(RegExp(r'\n+$'), '');
    if (text.trim().isEmpty) {
      buffer.write('<p class="empty">(пустое сообщение)</p>\n');
      return;
    }
    buffer.write('<pre class="email-text">${_escapeHtmlText(text)}</pre>\n');
  }

  static void _writeHtmlBlocks(
    StringBuffer buffer,
    List<EmailHtmlBlock> blocks,
  ) {
    for (final block in blocks) {
      switch (block.kind) {
        case EmailHtmlBlockKind.separator:
          buffer.write('<hr>\n');
        case EmailHtmlBlockKind.heading:
          final level = block.headingLevel.clamp(1, 6);
          buffer.write(
            '<h$level>${_writeHtmlRuns(block.runs, suppressBold: true)}</h$level>\n',
          );
        case EmailHtmlBlockKind.listItem:
          final indent = block.indent > 0
              ? ' style="margin-left:${block.indent.round()}px"'
              : '';
          buffer.write(
            '<p class="list-item"$indent>${_escapeHtmlText(block.prefix)}'
            '${_writeHtmlRuns(block.runs, suppressBold: false)}</p>\n',
          );
        case EmailHtmlBlockKind.paragraph:
          buffer.write(
            '<p>${_writeHtmlRuns(block.runs, suppressBold: false)}</p>\n',
          );
      }
    }
  }

  static String _writeHtmlRuns(
    List<EmailHtmlRun> runs, {
    required bool suppressBold,
  }) {
    final buffer = StringBuffer();
    for (final run in runs) {
      var value = _escapeHtmlText(run.text).replaceAll('\n', '<br>\n');
      if (run.italic) value = '<em>$value</em>';
      if (run.bold && !suppressBold) value = '<strong>$value</strong>';
      if (run.isLink) value = '<span class="email-link">$value</span>';
      buffer.write(value);
    }
    return buffer.toString();
  }

  static String _htmlResolveTitle(EmailMessage message, String? title) {
    final custom = title?.trim() ?? '';
    if (custom.isNotEmpty) return custom;
    final subject = message.subject.trim();
    return subject.isEmpty ? 'Письмо без темы' : subject;
  }
}

class _EmbeddedHtmlBudget {
  _EmbeddedHtmlBudget(this.remaining);

  int remaining;
  bool truncated = false;

  bool take() {
    if (remaining <= 0) return false;
    remaining--;
    return true;
  }
}

String _escapeHtmlText(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String? _formatEmailDate(DateTime? date, String? raw) {
  if (date != null) {
    final utc = date.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(utc.day)}.${two(utc.month)}.${utc.year} '
        '${two(utc.hour)}:${two(utc.minute)} UTC';
  }
  if (raw != null && raw.trim().isNotEmpty) return raw.trim();
  return null;
}

String _formatEmailSize(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  if (bytes < 1024 * 1024) {
    final kb = (bytes / 1024).toStringAsFixed(1).replaceAll('.', ',');
    return '$kb КБ';
  }
  final mb = (bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',');
  return '$mb МБ';
}
