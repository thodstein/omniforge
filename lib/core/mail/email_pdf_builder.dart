import 'dart:typed_data';

import 'package:pdf/pdf.dart';

import '../pdf/pdf_overlay_builder.dart' show PdfFonts;
import 'email_html.dart';
import 'email_message.dart';

/// Собирает читаемый PDF письма (A4, Roboto, кириллица/латиница) с
/// оформленной шапкой (тема, От, Кому, Копия, Скрытая копия, Ответить, Дата),
/// телом (HTML с базовым форматированием или text/plain) и списком вложений.
Future<Uint8List> buildEmailPdf(
  EmailMessage message, {
  String? title,
  bool includeAttachmentsList = true,
}) {
  return EmailPdfBuilder.build(
    message,
    title: title,
    includeAttachmentsList: includeAttachmentsList,
  );
}

abstract final class EmailPdfBuilder {
  static const String _regularAsset = 'assets/fonts/Roboto-Regular.ttf';
  static const String _boldAsset = 'assets/fonts/Roboto-Bold.ttf';

  static Future<Uint8List> build(
    EmailMessage message, {
    String? title,
    bool includeAttachmentsList = true,
  }) async {
    final regularData = await PdfFonts.loader(_regularAsset);
    final boldData = await PdfFonts.loader(_boldAsset);
    if (regularData.lengthInBytes <= 0 || boldData.lengthInBytes <= 0) {
      throw StateError('Не удалось загрузить шрифты Roboto для PDF письма.');
    }
    final document = PdfDocument(compress: true);
    final regular = PdfTtfFont(document, regularData);
    final bold = PdfTtfFont(document, boldData);
    final renderer = _EmailPdfRenderer(
      document: document,
      regular: regular,
      bold: bold,
      message: message,
      title: title,
      includeAttachmentsList: includeAttachmentsList,
    );
    renderer.render();
    return document.save();
  }
}

class _StyledChar {
  const _StyledChar(this.char, this.bold, this.italic, this.link);

  final String char;
  final bool bold;
  final bool italic;
  final bool link;
}

abstract class _Token {
  const _Token();
}

class _SpaceToken extends _Token {
  _SpaceToken(this.count);

  int count;
}

class _BreakToken extends _Token {
  const _BreakToken();
}

class _WordToken extends _Token {
  _WordToken(this.chars);

  final List<_StyledChar> chars;
}

class _WrappedLine {
  const _WrappedLine(this.chars, this.width);

  final List<_StyledChar> chars;
  final double width;
}

class _EmailPdfRenderer {
  _EmailPdfRenderer({
    required this.document,
    required this.regular,
    required this.bold,
    required this.message,
    required this.title,
    required this.includeAttachmentsList,
  });

  final PdfDocument document;
  final PdfTtfFont regular;
  final PdfTtfFont bold;
  final EmailMessage message;
  final String? title;
  final bool includeAttachmentsList;

  static final PdfPageFormat _format = PdfPageFormat.a4;
  static const double _marginLeft = 48;
  static const double _marginRight = 48;
  static const double _marginTop = 48;
  static const double _marginBottom = 56;

  static final PdfColor _textColor = PdfColor.fromInt(0xFF1F2328);
  static final PdfColor _mutedColor = PdfColor.fromInt(0xFF5F6B7A);
  static final PdfColor _accentColor = PdfColor.fromInt(0xFF1A56DB);
  static final PdfColor _borderColor = PdfColor.fromInt(0xFFD0D7DE);

  final List<PdfPage> _pages = <PdfPage>[];
  late PdfGraphics _graphics;
  double _cursorY = _marginTop;
  int _embeddedRendered = 0;
  bool _embeddedTruncated = false;

  static const int _maxRenderedEmbeddedMessages = 20;

  double get _pageWidth => _format.width;
  double get _pageHeight => _format.height;
  double get _contentWidth => _pageWidth - _marginLeft - _marginRight;

  String get documentTitle {
    final custom = title?.trim() ?? '';
    if (custom.isNotEmpty) return custom;
    final subject = message.subject.trim();
    if (subject.isNotEmpty) return subject;
    return 'Письмо без темы';
  }

  void render() {
    _startPage();
    _renderTitle();
    _renderHeaderRows(message);
    _renderBody(message);
    if (includeAttachmentsList) {
      _renderAttachments(message.displayAttachments, heading: 'Вложения');
    }
    _renderEmbeddedMessages(message, depth: 0);
    if (_embeddedTruncated) {
      _renderBlock(
        const EmailHtmlBlock(
          kind: EmailHtmlBlockKind.paragraph,
          runs: <EmailHtmlRun>[
            EmailHtmlRun(
              'Часть вложенных писем не показана '
              '(превышен лимит вложенности).',
            ),
          ],
        ),
        fontSize: 9,
        lineHeight: 12.5,
        boldAll: false,
        collapseSpaces: true,
        color: _mutedColor,
        spaceBefore: 6,
        spaceAfter: 0,
      );
    }
    _drawFooters();
  }

  void _startPage() {
    final page = PdfPage(document, pageFormat: _format);
    _graphics = page.getGraphics();
    _pages.add(page);
    _cursorY = _marginTop;
  }

  void _ensureSpace(double height) {
    if (_cursorY + height > _pageHeight - _marginBottom &&
        _cursorY > _marginTop) {
      _startPage();
    }
  }

  void _renderTitle() {
    final block = EmailHtmlBlock(
      kind: EmailHtmlBlockKind.heading,
      headingLevel: 1,
      runs: <EmailHtmlRun>[EmailHtmlRun(documentTitle)],
    );
    _renderBlock(
      block,
      fontSize: 16,
      lineHeight: 21,
      boldAll: true,
      collapseSpaces: true,
      spaceBefore: 0,
      spaceAfter: 8,
    );
  }

  void _renderHeaderRows(EmailMessage target) {
    final rows = <({String label, String value})>[];
    final from = target.from?.display ?? '';
    rows.add((label: 'От', value: from.trim().isEmpty ? '—' : from));
    final to = target.to.map((a) => a.display).join(', ');
    rows.add((label: 'Кому', value: to.trim().isEmpty ? '—' : to));
    final cc = target.cc.map((a) => a.display).join(', ');
    if (cc.trim().isNotEmpty) rows.add((label: 'Копия', value: cc));
    final bcc = target.bcc.map((a) => a.display).join(', ');
    if (bcc.trim().isNotEmpty) {
      rows.add((label: 'Скрытая копия', value: bcc));
    }
    final replyTo = target.replyTo.map((a) => a.display).join(', ');
    if (replyTo.trim().isNotEmpty) {
      rows.add((label: 'Ответить', value: replyTo));
    }
    final dateText = _formatDate(target.date, target.dateRaw);
    rows.add((label: 'Дата', value: dateText ?? '—'));

    for (final row in rows) {
      _renderInfoRow(row.label, row.value);
    }
    _ensureSpace(14);
    _cursorY += 4;
    _drawHorizontalLine(_cursorY);
    _cursorY += 12;
  }

  void _renderInfoRow(String label, String value) {
    const labelWidth = 96.0;
    const fontSize = 9.5;
    const lineHeight = 13.5;
    final valueWidth = _contentWidth - labelWidth;
    final tokens = _tokenize(
      <EmailHtmlRun>[EmailHtmlRun(value)],
      fontSize: fontSize,
      boldAll: false,
      collapseSpaces: true,
    );
    final lines = _wrapTokens(
      tokens,
      valueWidth,
      fontSize,
      collapseSpaces: true,
    );
    final labelSafe = _sanitizeString(label, true);
    var first = true;
    for (final line in lines) {
      _ensureSpace(lineHeight);
      final baseline = _pageHeight - (_cursorY + fontSize * regular.ascent);
      if (first) {
        _graphics.setFillColor(_mutedColor);
        if (labelSafe.isNotEmpty) {
          _graphics.drawString(bold, 8.5, labelSafe, _marginLeft, baseline);
        }
      }
      _drawChars(
        line.chars,
        _marginLeft + labelWidth,
        baseline,
        fontSize,
        color: _textColor,
      );
      _cursorY += lineHeight;
      first = false;
    }
    _cursorY += 1.5;
  }

  void _renderBody(EmailMessage target) {
    final html = target.htmlBody?.trim();
    List<EmailHtmlBlock>? htmlBlocks;
    if (html != null && html.isNotEmpty) {
      final parsed = EmailHtmlParser.parse(html);
      final hasVisible = parsed.any(
        (b) =>
            b.kind == EmailHtmlBlockKind.separator || b.text.trim().isNotEmpty,
      );
      if (hasVisible) htmlBlocks = parsed;
    }
    if (htmlBlocks != null) {
      for (final block in htmlBlocks) {
        switch (block.kind) {
          case EmailHtmlBlockKind.separator:
            _ensureSpace(14);
            _cursorY += 5;
            _drawHorizontalLine(_cursorY);
            _cursorY += 7;
          case EmailHtmlBlockKind.heading:
            final level = block.headingLevel.clamp(1, 6).toInt();
            final size = switch (level) {
              1 => 15.0,
              2 => 13.5,
              3 => 12.5,
              4 => 11.5,
              5 => 11.0,
              _ => 10.5,
            };
            _renderBlock(
              block,
              fontSize: size,
              lineHeight: size * 1.38,
              boldAll: true,
              collapseSpaces: true,
              spaceBefore: level <= 2 ? 8 : 6,
              spaceAfter: 4,
            );
          case EmailHtmlBlockKind.listItem:
            _renderBlock(
              block,
              fontSize: 10,
              lineHeight: 14.2,
              boldAll: false,
              collapseSpaces: true,
              spaceBefore: 0,
              spaceAfter: 1.5,
            );
          case EmailHtmlBlockKind.paragraph:
            _renderBlock(
              block,
              fontSize: 10,
              lineHeight: 14.2,
              boldAll: false,
              collapseSpaces: true,
              spaceBefore: 0,
              spaceAfter: 4,
            );
        }
      }
      return;
    }
    final rawText = target.textBody;
    final plain = rawText == null
        ? ''
        : rawText
              .replaceAll('\r\n', '\n')
              .replaceAll('\r', '\n')
              .replaceAll(RegExp(r'\n+$'), '');
    if (plain.trim().isEmpty) {
      _renderBlock(
        const EmailHtmlBlock(
          kind: EmailHtmlBlockKind.paragraph,
          runs: <EmailHtmlRun>[EmailHtmlRun('(пустое сообщение)')],
        ),
        fontSize: 10,
        lineHeight: 14.2,
        boldAll: false,
        collapseSpaces: true,
        color: _mutedColor,
        spaceBefore: 0,
        spaceAfter: 0,
      );
      return;
    }
    _renderBlock(
      EmailHtmlBlock(
        kind: EmailHtmlBlockKind.paragraph,
        runs: <EmailHtmlRun>[EmailHtmlRun(plain)],
      ),
      fontSize: 10,
      lineHeight: 14.2,
      boldAll: false,
      collapseSpaces: false,
      spaceBefore: 0,
      spaceAfter: 0,
    );
  }

  void _renderAttachments(
    List<EmailAttachment> attachments, {
    required String heading,
  }) {
    if (attachments.isEmpty) return;
    _ensureSpace(30);
    _cursorY += 10;
    _drawHorizontalLine(_cursorY);
    _cursorY += 10;
    _renderBlock(
      EmailHtmlBlock(
        kind: EmailHtmlBlockKind.heading,
        headingLevel: 3,
        runs: <EmailHtmlRun>[EmailHtmlRun('$heading (${attachments.length})')],
      ),
      fontSize: 11,
      lineHeight: 15,
      boldAll: true,
      collapseSpaces: true,
      spaceBefore: 0,
      spaceAfter: 4,
    );
    for (final attachment in attachments) {
      final suffix = StringBuffer();
      suffix.write(' — ${_formatSize(attachment.size)}');
      if (attachment.isInline) suffix.write(', встроено');
      _renderBlock(
        EmailHtmlBlock(
          kind: EmailHtmlBlockKind.listItem,
          prefix: '• ',
          runs: <EmailHtmlRun>[
            EmailHtmlRun(attachment.filename),
            EmailHtmlRun(suffix.toString()),
          ],
        ),
        fontSize: 9.5,
        lineHeight: 13.5,
        boldAll: false,
        collapseSpaces: true,
        spaceBefore: 0,
        spaceAfter: 1.5,
      );
    }
  }

  void _renderEmbeddedMessages(EmailMessage parent, {required int depth}) {
    if (parent.embeddedMessages.isEmpty) return;
    for (final embedded in parent.embeddedMessages) {
      final childDepth = depth + 1;
      if (childDepth > maxEmbeddedMessageDepth ||
          _embeddedRendered >= _maxRenderedEmbeddedMessages) {
        _embeddedTruncated = true;
        continue;
      }
      _embeddedRendered++;
      _ensureSpace(60);
      _cursorY += 12;
      _drawHorizontalLine(_cursorY);
      _cursorY += 10;
      final subject = embedded.subject.trim();
      final heading =
          'Вложенное письмо: ${subject.isEmpty ? 'без темы' : subject}';
      _renderBlock(
        EmailHtmlBlock(
          kind: EmailHtmlBlockKind.heading,
          headingLevel: 2,
          runs: <EmailHtmlRun>[EmailHtmlRun(heading)],
        ),
        fontSize: 12,
        lineHeight: 16,
        boldAll: true,
        collapseSpaces: true,
        spaceBefore: 0,
        spaceAfter: 6,
      );
      _renderHeaderRows(embedded);
      _renderBody(embedded);
      if (includeAttachmentsList) {
        _renderAttachments(embedded.displayAttachments, heading: 'Вложения');
      }
      _renderEmbeddedMessages(embedded, depth: childDepth);
    }
  }

  void _renderBlock(
    EmailHtmlBlock block, {
    required double fontSize,
    required double lineHeight,
    required bool boldAll,
    required bool collapseSpaces,
    required double spaceBefore,
    required double spaceAfter,
    PdfColor? color,
  }) {
    final indent = block.indent > 0 ? block.indent : 0.0;
    final baseX = _marginLeft + indent;
    final maxWidth = (_contentWidth - indent)
        .clamp(40.0, _contentWidth)
        .toDouble();
    final prefix = _sanitizeString(block.prefix, false);
    final prefixWidth = prefix.isEmpty
        ? 0.0
        : _measureStr(prefix, false, fontSize) + 4;
    final textOffset = prefixWidth;
    final textWidth = (maxWidth - textOffset).clamp(30.0, maxWidth).toDouble();
    final tokens = _tokenize(
      block.runs,
      fontSize: fontSize,
      boldAll: boldAll,
      collapseSpaces: collapseSpaces,
    );
    final lines = _wrapTokens(
      tokens,
      textWidth,
      fontSize,
      collapseSpaces: collapseSpaces,
    );
    if (lines.isEmpty) {
      _cursorY += spaceBefore + spaceAfter;
      return;
    }
    _cursorY += spaceBefore;
    var firstLine = true;
    for (final line in lines) {
      _ensureSpace(lineHeight);
      final baseline = _pageHeight - (_cursorY + fontSize * regular.ascent);
      if (firstLine && prefix.isNotEmpty) {
        _graphics.setFillColor(color ?? _textColor);
        _graphics.drawString(regular, fontSize, prefix, baseX, baseline);
      }
      _drawChars(
        line.chars,
        baseX + textOffset,
        baseline,
        fontSize,
        color: color,
      );
      _cursorY += lineHeight;
      firstLine = false;
    }
    _cursorY += spaceAfter;
  }

  List<_Token> _tokenize(
    List<EmailHtmlRun> runs, {
    required double fontSize,
    required bool boldAll,
    required bool collapseSpaces,
  }) {
    final tokens = <_Token>[];
    var word = <_StyledChar>[];

    void flushWord() {
      if (word.isEmpty) return;
      tokens.add(_WordToken(word));
      word = <_StyledChar>[];
    }

    void addSpace(int count) {
      if (count <= 0) return;
      final last = tokens.isEmpty ? null : tokens.last;
      if (last is _SpaceToken) {
        last.count = collapseSpaces ? 1 : last.count + count;
        return;
      }
      if (collapseSpaces && (tokens.isEmpty || last is _BreakToken)) {
        return;
      }
      tokens.add(_SpaceToken(collapseSpaces ? 1 : count));
    }

    for (final run in runs) {
      final runBold = run.bold || boldAll;
      for (final rune in run.text.runes) {
        if (rune == 0x0D) continue;
        if (rune == 0x0A) {
          flushWord();
          tokens.add(const _BreakToken());
          continue;
        }
        if (rune == 0x20 || rune == 0x09 || rune == 0x00A0) {
          flushWord();
          addSpace(rune == 0x09 ? 4 : 1);
          continue;
        }
        final safe = _sanitizeRune(rune, runBold);
        if (safe.isEmpty) continue;
        if (safe == ' ') {
          flushWord();
          addSpace(1);
          continue;
        }
        word.add(_StyledChar(safe, runBold, run.italic, run.isLink));
      }
    }
    flushWord();
    return tokens;
  }

  List<_WrappedLine> _wrapTokens(
    List<_Token> tokens,
    double maxWidth,
    double fontSize, {
    required bool collapseSpaces,
  }) {
    final lines = <_WrappedLine>[];
    var current = <_StyledChar>[];
    var currentWidth = 0.0;
    var pendingSpace = 0;
    final spaceWidth = _measureStr(' ', false, fontSize) > 0
        ? _measureStr(' ', false, fontSize)
        : fontSize * 0.25;

    void emit() {
      lines.add(_WrappedLine(current, currentWidth));
      current = <_StyledChar>[];
      currentWidth = 0;
      pendingSpace = 0;
    }

    double widthOf(_StyledChar ch) => _measureStr(ch.char, ch.bold, fontSize);

    for (final token in tokens) {
      if (token is _BreakToken) {
        emit();
        continue;
      }
      if (token is _SpaceToken) {
        pendingSpace = token.count;
        continue;
      }
      if (token is _WordToken) {
        final chars = token.chars;
        var wordWidth = 0.0;
        for (final ch in chars) {
          wordWidth += widthOf(ch);
        }
        if (current.isEmpty && !collapseSpaces && pendingSpace > 0) {
          for (var i = 0; i < pendingSpace; i++) {
            current.add(const _StyledChar(' ', false, false, false));
          }
          currentWidth += pendingSpace * spaceWidth;
          pendingSpace = 0;
        }
        final spacesToAdd = current.isEmpty ? 0 : pendingSpace;
        final spaceExtra = spacesToAdd * spaceWidth;
        if (currentWidth + spaceExtra + wordWidth <= maxWidth + 0.01) {
          if (spacesToAdd > 0) {
            for (var i = 0; i < spacesToAdd; i++) {
              current.add(const _StyledChar(' ', false, false, false));
            }
            currentWidth += spaceExtra;
          }
          current.addAll(chars);
          currentWidth += wordWidth;
          pendingSpace = 0;
          continue;
        }
        if (current.isNotEmpty && wordWidth <= maxWidth + 0.01) {
          emit();
          current.addAll(chars);
          currentWidth = wordWidth;
          continue;
        }
        if (current.isNotEmpty) emit();
        for (final ch in chars) {
          final w = widthOf(ch);
          if (current.isNotEmpty && currentWidth + w > maxWidth + 0.01) {
            emit();
          }
          current.add(ch);
          currentWidth += w;
        }
        pendingSpace = 0;
      }
    }
    if (current.isNotEmpty) emit();
    if (lines.isEmpty && tokens.isNotEmpty) {
      lines.add(const _WrappedLine(<_StyledChar>[], 0));
    }
    return lines;
  }

  void _drawChars(
    List<_StyledChar> chars,
    double startX,
    double baseline,
    double fontSize, {
    PdfColor? color,
  }) {
    if (chars.isEmpty) return;
    var i = 0;
    var x = startX;
    while (i < chars.length) {
      final isBold = chars[i].bold;
      final isItalic = chars[i].italic;
      final isLink = chars[i].link;
      final buffer = StringBuffer();
      while (i < chars.length &&
          chars[i].bold == isBold &&
          chars[i].italic == isItalic &&
          chars[i].link == isLink) {
        buffer.write(chars[i].char);
        i++;
      }
      final text = buffer.toString();
      final font = isBold ? bold : regular;
      final fill = color ?? (isLink ? _accentColor : _textColor);
      _graphics.setFillColor(fill);
      _graphics.drawString(font, fontSize, text, x, baseline);
      x += _measureStr(text, isBold, fontSize);
    }
  }

  void _drawHorizontalLine(double yFromTop) {
    final y = _pageHeight - yFromTop;
    _graphics.setStrokeColor(_borderColor);
    _graphics.setLineWidth(0.7);
    _graphics.drawLine(_marginLeft, y, _pageWidth - _marginRight, y);
    _graphics.strokePath();
  }

  void _drawFooters() {
    final total = _pages.length;
    for (var i = 0; i < total; i++) {
      final graphics = _pages[i].getGraphics();
      final label = 'Стр. ${i + 1} из $total';
      final width = _measureStr(label, false, 8);
      graphics.setFillColor(_mutedColor);
      graphics.drawString(regular, 8, label, (_pageWidth - width) / 2, 26);
    }
  }

  double _measureStr(String text, bool isBold, double fontSize) {
    if (text.isEmpty) return 0;
    final font = isBold ? bold : regular;
    return font.stringMetrics(text).advanceWidth * fontSize;
  }

  String _sanitizeString(String text, bool isBold) {
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      if (rune == 0x0A) {
        buffer.write('\n');
        continue;
      }
      buffer.write(_sanitizeRune(rune, isBold));
    }
    return buffer.toString();
  }

  String _sanitizeRune(int rune, bool isBold) {
    if (rune == 0x09 || rune == 0x00A0) return ' ';
    if (rune == 0x0A) return '\n';
    if (rune < 0x20 || rune == 0x7F) return '';
    if (rune == 0x00AD ||
        rune == 0x200B ||
        rune == 0x200C ||
        rune == 0x200D ||
        (rune >= 0xFE00 && rune <= 0xFE0F)) {
      return '';
    }
    final font = isBold ? bold : regular;
    if (font.isRuneSupported(rune)) return String.fromCharCode(rune);
    if ((rune >= 0x1F000 && rune <= 0x1FAFF) ||
        (rune >= 0x2600 && rune <= 0x27BF)) {
      return '';
    }
    return font.isRuneSupported(0x3F) ? '?' : '';
  }

  String? _formatDate(DateTime? date, String? raw) {
    if (date != null) {
      final u = date.toUtc();
      String two(int v) => v.toString().padLeft(2, '0');
      return '${two(u.day)}.${two(u.month)}.${u.year} '
          '${two(u.hour)}:${two(u.minute)} UTC';
    }
    if (raw != null && raw.trim().isNotEmpty) return raw.trim();
    return null;
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) {
      final kb = (bytes / 1024).toStringAsFixed(1).replaceAll('.', ',');
      return '$kb КБ';
    }
    final mb = (bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',');
    return '$mb МБ';
  }
}
