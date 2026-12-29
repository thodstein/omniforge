import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../pdf/pdf_overlay_builder.dart' show PdfFonts;
import 'markdown_dom.dart';

/// Генератор читаемого PDF из Markdown на `pdf` + Roboto (без внешних
/// движков): заголовки, абзацы с инлайн-форматированием, списки, цитаты,
/// код, таблицы (GFM), разделители и нумерация страниц.
class MarkdownPdfWriter {
  const MarkdownPdfWriter();

  Future<Uint8List> write(String markdown, {String title = ''}) async {
    final regular = await PdfFonts.regular();
    final bold = await PdfFonts.bold();
    final nodes = MarkdownHtml.nodesFromMarkdown(markdown);
    final widgets = <pw.Widget>[];
    final hasLeadingHeading =
        nodes.isNotEmpty &&
        nodes.first is dom.Element &&
        ((nodes.first as dom.Element).localName ?? '').toLowerCase() == 'h1';
    if (title.trim().isNotEmpty && !hasLeadingHeading) {
      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 16),
          child: pw.Text(
            _clean(title.trim()),
            style: pw.TextStyle(font: bold, fontSize: 20),
          ),
        ),
      );
    }
    widgets.addAll(
      _buildBlocks(nodes, regular: regular, bold: bold, fontSize: 11),
    );
    if (widgets.isEmpty) {
      widgets.add(pw.SizedBox(height: 12));
    }
    final document = pw.Document(compress: true);
    final footerStyle = pw.TextStyle(
      font: regular,
      fontSize: 9,
      color: PdfColors.grey700,
    );
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(48, 52, 48, 52),
        maxPages: 2000,
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
        footer: (context) => pw.Container(
          alignment: pw.Alignment.centerRight,
          margin: const pw.EdgeInsets.only(top: 12),
          child: pw.Text(
            '${context.pageNumber} / ${context.pagesCount}',
            style: footerStyle,
          ),
        ),
        build: (_) => widgets,
      ),
    );
    return document.save();
  }

  List<pw.Widget> _buildBlocks(
    Iterable<dom.Node> nodes, {
    required pw.Font regular,
    required pw.Font bold,
    required double fontSize,
    double indent = 0,
  }) {
    final widgets = <pw.Widget>[];
    final inline = <dom.Node>[];

    void flushInline() {
      if (inline.isEmpty) return;
      final spans = _inlineSpans(
        inline,
        regular: regular,
        bold: bold,
        fontSize: fontSize,
      );
      inline.clear();
      final plain = spans.map((span) => span.toPlainText()).join().trim();
      if (plain.isEmpty) return;
      widgets.add(
        pw.Padding(
          padding: pw.EdgeInsets.only(left: indent, bottom: 6),
          child: pw.RichText(
            text: pw.TextSpan(
              style: pw.TextStyle(
                font: regular,
                fontSize: fontSize,
                lineSpacing: 2,
              ),
              children: spans,
            ),
          ),
        ),
      );
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        inline.add(node);
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      if (!_blockTags.contains(tag)) {
        inline.add(node);
        continue;
      }
      flushInline();
      widgets.addAll(
        _buildBlock(
          node,
          regular: regular,
          bold: bold,
          fontSize: fontSize,
          indent: indent,
        ),
      );
    }
    flushInline();
    return widgets;
  }

  List<pw.Widget> _buildBlock(
    dom.Element element, {
    required pw.Font regular,
    required pw.Font bold,
    required double fontSize,
    required double indent,
  }) {
    final tag = (element.localName ?? '').toLowerCase();
    if (tag.startsWith('h') && tag.length == 2) {
      final level = int.tryParse(tag.substring(1));
      if (level != null && level >= 1 && level <= 6) {
        final text = _clean(element.text);
        if (text.isEmpty) return const <pw.Widget>[];
        const sizes = <double>[22, 18, 15, 13, 12, 11];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(
              top: level == 1 ? 4 : 10,
              bottom: 6,
              left: indent,
            ),
            child: pw.Text(
              text,
              style: pw.TextStyle(font: bold, fontSize: sizes[level - 1]),
            ),
          ),
        ];
      }
    }
    switch (tag) {
      case 'p':
      case 'address':
        final spans = _inlineSpans(
          element.nodes,
          regular: regular,
          bold: bold,
          fontSize: fontSize,
        );
        final plain = spans.map((span) => span.toPlainText()).join().trim();
        if (plain.isEmpty) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent, bottom: 6),
            child: pw.RichText(
              text: pw.TextSpan(
                style: pw.TextStyle(
                  font: regular,
                  fontSize: fontSize,
                  lineSpacing: 2,
                ),
                children: spans,
              ),
            ),
          ),
        ];
      case 'ul':
      case 'ol':
        return _buildList(
          element,
          regular: regular,
          bold: bold,
          fontSize: fontSize,
          indent: indent,
          level: 0,
        );
      case 'pre':
        var code = element.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
        if (code.startsWith('\n')) code = code.substring(1);
        if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
        if (code.trim().isEmpty) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent, bottom: 8),
            child: pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(8),
              decoration: const pw.BoxDecoration(color: PdfColors.grey100),
              child: pw.Text(
                _clean(code),
                style: pw.TextStyle(
                  font: regular,
                  fontSize: 9,
                  lineSpacing: 1.5,
                ),
              ),
            ),
          ),
        ];
      case 'blockquote':
        final inner = _buildBlocks(
          element.nodes,
          regular: regular,
          bold: bold,
          fontSize: fontSize,
          indent: 0,
        );
        if (inner.isEmpty) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent + 4, bottom: 6),
            child: pw.Container(
              padding: const pw.EdgeInsets.only(left: 10),
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  left: pw.BorderSide(color: PdfColors.grey400, width: 3),
                ),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: inner,
              ),
            ),
          ),
        ];
      case 'table':
        final widget = _buildTable(element, regular: regular, bold: bold);
        if (widget == null) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent, bottom: 8),
            child: widget,
          ),
        ];
      case 'hr':
        return <pw.Widget>[
          pw.Container(
            height: 1,
            margin: pw.EdgeInsets.only(left: indent, top: 8, bottom: 12),
            color: PdfColors.grey400,
          ),
        ];
      case 'dt':
      case 'summary':
        final text = _clean(element.text);
        if (text.isEmpty) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent, top: 4, bottom: 4),
            child: pw.Text(
              text,
              style: pw.TextStyle(font: bold, fontSize: fontSize),
            ),
          ),
        ];
      case 'figcaption':
        final text = _clean(element.text);
        if (text.isEmpty) return const <pw.Widget>[];
        return <pw.Widget>[
          pw.Padding(
            padding: pw.EdgeInsets.only(left: indent, bottom: 6),
            child: pw.Text(
              text,
              style: pw.TextStyle(
                font: regular,
                fontSize: fontSize - 1,
                fontStyle: pw.FontStyle.italic,
              ),
            ),
          ),
        ];
      default:
        return _buildBlocks(
          element.nodes,
          regular: regular,
          bold: bold,
          fontSize: fontSize,
          indent: indent,
        );
    }
  }

  List<pw.Widget> _buildList(
    dom.Element list, {
    required pw.Font regular,
    required pw.Font bold,
    required double fontSize,
    required double indent,
    required int level,
  }) {
    final widgets = <pw.Widget>[];
    final ordered = (list.localName ?? '').toLowerCase() == 'ol';
    final start = ordered ? (int.tryParse(_attr(list, 'start')) ?? 1) : 1;
    var index = 0;
    for (final item in list.children) {
      if ((item.localName ?? '').toLowerCase() != 'li') continue;
      final marker = ordered ? '${start + index}. ' : '• ';
      index++;
      final inlineNodes = <dom.Node>[];
      final blocks = <dom.Element>[];
      for (final node in item.nodes) {
        if (node is dom.Element &&
            _blockTags.contains((node.localName ?? '').toLowerCase())) {
          blocks.add(node);
        } else {
          inlineNodes.add(node);
        }
      }
      final spans = _inlineSpans(
        inlineNodes,
        regular: regular,
        bold: bold,
        fontSize: fontSize,
      );
      final text = spans.map((span) => span.toPlainText()).join().trim();
      if (text.isNotEmpty) {
        widgets.add(
          pw.Padding(
            padding: pw.EdgeInsets.only(
              left: indent + level * 14 + 4,
              bottom: 2,
            ),
            child: pw.RichText(
              text: pw.TextSpan(
                style: pw.TextStyle(
                  font: regular,
                  fontSize: fontSize,
                  lineSpacing: 2,
                ),
                children: <pw.InlineSpan>[
                  pw.TextSpan(text: marker),
                  ...spans,
                ],
              ),
            ),
          ),
        );
      }
      for (final block in blocks) {
        final nestedTag = (block.localName ?? '').toLowerCase();
        if (nestedTag == 'ul' || nestedTag == 'ol') {
          widgets.addAll(
            _buildList(
              block,
              regular: regular,
              bold: bold,
              fontSize: fontSize,
              indent: indent,
              level: level + 1,
            ),
          );
        } else if (nestedTag == 'p') {
          final nestedSpans = _inlineSpans(
            block.nodes,
            regular: regular,
            bold: bold,
            fontSize: fontSize,
          );
          if (nestedSpans
              .map((span) => span.toPlainText())
              .join()
              .trim()
              .isNotEmpty) {
            widgets.add(
              pw.Padding(
                padding: pw.EdgeInsets.only(
                  left: indent + level * 14 + 4,
                  bottom: 2,
                ),
                child: pw.RichText(
                  text: pw.TextSpan(
                    style: pw.TextStyle(
                      font: regular,
                      fontSize: fontSize,
                      lineSpacing: 2,
                    ),
                    children: <pw.InlineSpan>[
                      pw.TextSpan(text: marker),
                      ...nestedSpans,
                    ],
                  ),
                ),
              ),
            );
          }
        } else {
          widgets.addAll(
            _buildBlock(
              block,
              regular: regular,
              bold: bold,
              fontSize: fontSize,
              indent: indent + level * 14 + 12,
            ),
          );
        }
      }
    }
    return widgets;
  }

  pw.Widget? _buildTable(
    dom.Element table, {
    required pw.Font regular,
    required pw.Font bold,
  }) {
    final rows = <List<String>>[];
    void collect(dom.Element parent) {
      for (final child in parent.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'tr') {
          final cells = <String>[];
          for (final cell in child.children) {
            final cellTag = (cell.localName ?? '').toLowerCase();
            if (cellTag != 'td' && cellTag != 'th') continue;
            cells.add(_clean(cell.text));
          }
          if (cells.isNotEmpty) rows.add(cells);
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          collect(child);
        }
      }
    }

    collect(table);
    if (rows.isEmpty) return null;
    var columns = 0;
    for (final row in rows) {
      if (row.length > columns) columns = row.length;
    }
    final data = <List<String>>[
      for (final row in rows)
        <String>[
          for (var i = 0; i < columns; i++) i < row.length ? row[i] : '',
        ],
    ];
    return pw.TableHelper.fromTextArray(
      data: data,
      headerCount: 1,
      cellPadding: const pw.EdgeInsets.all(4),
      cellStyle: pw.TextStyle(font: regular, fontSize: 8),
      headerStyle: pw.TextStyle(font: bold, fontSize: 8),
      headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
      defaultColumnWidth: const pw.FlexColumnWidth(),
    );
  }

  List<pw.InlineSpan> _inlineSpans(
    Iterable<dom.Node> nodes, {
    required pw.Font regular,
    required pw.Font bold,
    required double fontSize,
    bool isBold = false,
    bool isItalic = false,
    bool isStrike = false,
    bool isLink = false,
  }) {
    final spans = <pw.InlineSpan>[];
    for (final node in nodes) {
      if (node is dom.Text) {
        final text = node.data.replaceAll('\u00A0', ' ');
        if (text.isEmpty) continue;
        spans.add(
          pw.TextSpan(
            text: text,
            style: _inlineStyle(
              regular: regular,
              bold: bold,
              fontSize: fontSize,
              isBold: isBold,
              isItalic: isItalic,
              isStrike: isStrike,
              isLink: isLink,
            ),
          ),
        );
      } else if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        switch (tag) {
          case 'br':
            spans.add(pw.TextSpan(text: '\n'));
          case 'strong':
          case 'b':
            spans.addAll(
              _inlineSpans(
                node.nodes,
                regular: regular,
                bold: bold,
                fontSize: fontSize,
                isBold: true,
                isItalic: isItalic,
                isStrike: isStrike,
                isLink: isLink,
              ),
            );
          case 'em':
          case 'i':
          case 'cite':
            spans.addAll(
              _inlineSpans(
                node.nodes,
                regular: regular,
                bold: bold,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: true,
                isStrike: isStrike,
                isLink: isLink,
              ),
            );
          case 'del':
          case 's':
          case 'strike':
            spans.addAll(
              _inlineSpans(
                node.nodes,
                regular: regular,
                bold: bold,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                isStrike: true,
                isLink: isLink,
              ),
            );
          case 'code':
          case 'kbd':
          case 'samp':
            spans.add(
              pw.TextSpan(
                text: node.text,
                style: _inlineStyle(
                  regular: regular,
                  bold: bold,
                  fontSize: fontSize - 1,
                  isBold: isBold,
                  isItalic: isItalic,
                  isStrike: isStrike,
                  isLink: isLink,
                ),
              ),
            );
          case 'a':
            final href = _attr(node, 'href').trim();
            final inner = _inlineSpans(
              node.nodes,
              regular: regular,
              bold: bold,
              fontSize: fontSize,
              isBold: isBold,
              isItalic: isItalic,
              isStrike: isStrike,
              isLink: true,
            );
            spans.addAll(inner);
            if (href.isNotEmpty &&
                !href.toLowerCase().startsWith('javascript:')) {
              final innerText = inner
                  .map((span) => span.toPlainText())
                  .join()
                  .trim();
              if (innerText != href) {
                spans.add(
                  pw.TextSpan(
                    text: ' ($href)',
                    style: _inlineStyle(
                      regular: regular,
                      bold: bold,
                      fontSize: fontSize - 1,
                      isBold: false,
                      isItalic: false,
                      isStrike: false,
                      isLink: false,
                    ),
                  ),
                );
              }
            }
          case 'img':
            final alt = _attr(node, 'alt').trim();
            if (alt.isNotEmpty) {
              spans.add(pw.TextSpan(text: alt));
            }
          default:
            spans.addAll(
              _inlineSpans(
                node.nodes,
                regular: regular,
                bold: bold,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                isStrike: isStrike,
                isLink: isLink,
              ),
            );
        }
      }
    }
    return spans;
  }

  pw.TextStyle _inlineStyle({
    required pw.Font regular,
    required pw.Font bold,
    required double fontSize,
    required bool isBold,
    required bool isItalic,
    required bool isStrike,
    required bool isLink,
  }) {
    return pw.TextStyle(
      font: isBold ? bold : regular,
      fontSize: fontSize,
      fontStyle: isItalic ? pw.FontStyle.italic : pw.FontStyle.normal,
      decoration: isStrike || isLink
          ? pw.TextDecoration.combine(<pw.TextDecoration>[
              if (isStrike) pw.TextDecoration.lineThrough,
              if (isLink) pw.TextDecoration.underline,
            ])
          : pw.TextDecoration.none,
      color: isLink ? PdfColors.blue800 : PdfColors.black,
    );
  }

  String _clean(String text) => _normalizeWhitespace(text);

  String _normalizeWhitespace(String text) {
    final sanitized = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\t', ' ');
    return sanitized
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r' {2,}'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  String _attr(dom.Element element, String name) {
    for (final entry in element.attributes.entries) {
      final key = entry.key;
      final keyName = key is String
          ? key.toLowerCase()
          : key.toString().toLowerCase();
      if (keyName == name || keyName.endsWith(':$name')) return entry.value;
    }
    return '';
  }
}

const Set<String> _blockTags = <String>{
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'p',
  'pre',
  'blockquote',
  'ul',
  'ol',
  'menu',
  'table',
  'hr',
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
  'details',
  'summary',
  'dl',
  'dt',
  'dd',
  'address',
};
