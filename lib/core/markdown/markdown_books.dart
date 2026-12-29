import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;

import 'markdown_dom.dart';

/// Генератор EPUB 3 (чистый ZIP + XHTML + OPF) из Markdown.
abstract final class MarkdownEpubWriter {
  static Uint8List write(
    String markdown, {
    String title = '',
    String language = 'ru',
    List<String> authors = const <String>[],
  }) {
    final nodes = MarkdownHtml.nodesFromMarkdown(markdown);
    final extractedTitle = _firstHeadingText(nodes);
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : (extractedTitle.isNotEmpty ? extractedTitle : 'Документ');
    final lang = language.trim().isEmpty ? 'ru' : language.trim();
    final bodyXml = nodes
        .map((node) => MarkdownHtml.toXml(node))
        .where((xml) => xml.trim().isNotEmpty)
        .join('\n');
    final xhtml =
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" lang="${MarkdownHtml.escapeXmlAttr(lang)}" xml:lang="${MarkdownHtml.escapeXmlAttr(lang)}">\n'
        '<head>\n'
        '<meta charset="utf-8"/>\n'
        '<title>${MarkdownHtml.escapeXmlText(effectiveTitle)}</title>\n'
        '<link rel="stylesheet" type="text/css" href="style.css"/>\n'
        '</head>\n'
        '<body>\n$bodyXml\n</body>\n'
        '</html>\n';
    final nav =
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="${MarkdownHtml.escapeXmlAttr(lang)}" xml:lang="${MarkdownHtml.escapeXmlAttr(lang)}">\n'
        '<head><meta charset="utf-8"/><title>Оглавление</title></head>\n'
        '<body>\n'
        '<nav epub:type="toc" id="toc"><h1>Оглавление</h1><ol>'
        '<li><a href="text/chapter1.xhtml">${MarkdownHtml.escapeXmlText(effectiveTitle)}</a></li>'
        '</ol></nav>\n'
        '</body>\n'
        '</html>\n';
    final creatorXml = authors
        .map((author) => author.trim())
        .where((author) => author.isNotEmpty)
        .map(
          (author) =>
              '<dc:creator id="creator">${MarkdownHtml.escapeXmlText(author)}</dc:creator>',
        )
        .join();
    final identifier = 'urn:omniforge:md:${_stableHash(effectiveTitle)}';
    final opf =
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="${MarkdownHtml.escapeXmlAttr(lang)}">\n'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '<dc:identifier id="bookid">${MarkdownHtml.escapeXmlText(identifier)}</dc:identifier>\n'
        '<dc:title>${MarkdownHtml.escapeXmlText(effectiveTitle)}</dc:title>\n'
        '$creatorXml'
        '<dc:language>$lang</dc:language>\n'
        '<meta property="dcterms:modified">${DateTime.now().toUtc().toIso8601String().split('.').first}Z</meta>\n'
        '</metadata>\n'
        '<manifest>\n'
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\n'
        '<item id="chapter1" href="text/chapter1.xhtml" media-type="application/xhtml+xml"/>\n'
        '<item id="style" href="style.css" media-type="text/css"/>\n'
        '</manifest>\n'
        '<spine>\n'
        '<itemref idref="chapter1"/>\n'
        '</spine>\n'
        '</package>\n';
    final container =
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>\n'
        '</container>\n';
    const css =
        'body { font-family: serif; line-height: 1.5; margin: 1em; }\n'
        'table { border-collapse: collapse; }\n'
        'td, th { border: 1px solid #999; padding: 4px 8px; }\n'
        'pre { background: #f4f4f4; padding: 8px; white-space: pre-wrap; }\n';

    final archive = Archive();
    final mimetype = ArchiveFile.bytes(
      'mimetype',
      utf8.encode('application/epub+zip'),
    )..compression = CompressionType.none;
    archive.add(mimetype);
    archive.add(ArchiveFile.string('META-INF/container.xml', container));
    archive.add(ArchiveFile.string('OEBPS/content.opf', opf));
    archive.add(ArchiveFile.string('OEBPS/nav.xhtml', nav));
    archive.add(ArchiveFile.string('OEBPS/text/chapter1.xhtml', xhtml));
    archive.add(ArchiveFile.string('OEBPS/style.css', css));
    return ZipEncoder().encodeBytes(
      archive,
      level: DeflateLevel.defaultCompression,
    );
  }

  static String _firstHeadingText(List<dom.Node> nodes) {
    for (final node in nodes) {
      if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        if (tag == 'h1') {
          final text = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (text.isNotEmpty) return text;
        }
      }
    }
    return '';
  }

  static String _stableHash(String input) {
    var hash = 0x811C9DC5;
    for (final code in utf8.encode(input)) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}

/// Генератор FictionBook 2 (FB2) из Markdown.
abstract final class MarkdownFb2Writer {
  static Uint8List write(
    String markdown, {
    String title = '',
    String language = 'ru',
    List<String> authors = const <String>[],
  }) {
    final nodes = MarkdownHtml.nodesFromMarkdown(markdown);
    final extractedTitle = _firstHeadingText(nodes);
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : (extractedTitle.isNotEmpty ? extractedTitle : 'Документ');
    final lang = language.trim().isEmpty ? 'ru' : language.trim();
    final author = authors
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .join(', ');
    final body = StringBuffer();
    final renderer = _Fb2Renderer();
    renderer.writeNodes(nodes, body);
    renderer.close();

    final xml =
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">\n'
        '<description>\n'
        '<title-info>\n'
        '<genre>nonfiction</genre>\n'
        '${author.isEmpty ? '' : '<author><nickname>${MarkdownHtml.escapeXmlText(author)}</nickname></author>\n'}'
        '<book-title>${MarkdownHtml.escapeXmlText(effectiveTitle)}</book-title>\n'
        '<lang>$lang</lang>\n'
        '</title-info>\n'
        '</description>\n'
        '<body>\n$body</body>\n'
        '</FictionBook>\n';
    return Uint8List.fromList(utf8.encode(xml));
  }

  static String _firstHeadingText(List<dom.Node> nodes) {
    for (final node in nodes) {
      if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        if (tag == 'h1') {
          final text = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (text.isNotEmpty) return text;
        }
      }
    }
    return '';
  }
}

class _Fb2Renderer {
  StringBuffer _out = StringBuffer();
  bool _sectionOpen = false;

  void writeNodes(Iterable<dom.Node> nodes, StringBuffer out) {
    _out = out;
    final inline = <dom.Node>[];
    void flushInline() {
      if (inline.isEmpty) return;
      final content = _inline(inline).trim();
      inline.clear();
      if (content.isNotEmpty) {
        _ensureSection();
        _out.writeln('<p>$content</p>');
      }
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        inline.add(node);
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'h1' || tag == 'h2') {
        flushInline();
        final text = _inline(node.nodes).trim();
        if (text.isEmpty) continue;
        if (_sectionOpen) _out.writeln('</section>');
        _out.writeln('<section><title><p>$text</p></title>');
        _sectionOpen = true;
      } else if (tag == 'h3' || tag == 'h4' || tag == 'h5' || tag == 'h6') {
        flushInline();
        final text = _inline(node.nodes).trim();
        if (text.isNotEmpty) {
          _ensureSection();
          _out.writeln('<subtitle>$text</subtitle>');
        }
      } else if (_blockTags.contains(tag)) {
        flushInline();
        _ensureSection();
        _writeBlock(node);
      } else {
        inline.add(node);
      }
    }
    flushInline();
  }

  void close() {
    if (_sectionOpen) {
      _out.writeln('</section>');
      _sectionOpen = false;
    }
  }

  void _ensureSection() {
    if (!_sectionOpen) {
      _out.writeln('<section>');
      _sectionOpen = true;
    }
  }

  void _writeBlock(dom.Element element) {
    final tag = (element.localName ?? '').toLowerCase();
    switch (tag) {
      case 'p':
      case 'address':
        final content = _inline(element.nodes).trim();
        if (content.isNotEmpty) _out.writeln('<p>$content</p>');
      case 'pre':
        var code = element.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
        if (code.startsWith('\n')) code = code.substring(1);
        if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
        for (final line in code.split('\n')) {
          _out.writeln(
            '<p><code>${MarkdownHtml.escapeXmlText(line)}</code></p>',
          );
        }
      case 'blockquote':
        final inner = _renderFragment(element.nodes);
        if (inner.trim().isNotEmpty) {
          _out.writeln('<cite>');
          _out.write(inner);
          _out.writeln('</cite>');
        }
      case 'ul':
      case 'ol':
        _writeList(element);
      case 'table':
        _writeTable(element);
      case 'hr':
        _out.writeln('<empty-line/>');
      case 'dt':
      case 'summary':
        final text = _inline(element.nodes).trim();
        if (text.isNotEmpty) _out.writeln('<p><strong>$text</strong></p>');
      case 'figcaption':
        final text = _inline(element.nodes).trim();
        if (text.isNotEmpty) _out.writeln('<p><emphasis>$text</emphasis></p>');
      default:
        writeNodes(element.nodes, _out);
    }
  }

  String _renderFragment(Iterable<dom.Node> nodes) {
    final buffer = StringBuffer();
    final renderer = _Fb2Renderer();
    renderer._out = buffer;
    renderer._sectionOpen = true;
    renderer.writeNodes(nodes, buffer);
    return buffer.toString();
  }

  void _writeList(dom.Element list) {
    final ordered = (list.localName ?? '').toLowerCase() == 'ol';
    final start = ordered ? (int.tryParse(_attr(list, 'start')) ?? 1) : 1;
    var index = 0;
    for (final item in list.children) {
      if ((item.localName ?? '').toLowerCase() != 'li') continue;
      final marker = ordered ? '${start + index}.' : '•';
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
      final text = _inline(inlineNodes).trim();
      if (text.isNotEmpty) _out.writeln('<p>$marker $text</p>');
      for (final block in blocks) {
        final nested = (block.localName ?? '').toLowerCase();
        if (nested == 'ul' || nested == 'ol') {
          _writeList(block);
        } else if (nested == 'p' || nested == 'div') {
          final content = _inline(block.nodes).trim();
          if (content.isNotEmpty) _out.writeln('<p>$marker $content</p>');
        } else {
          _writeBlock(block);
        }
      }
    }
  }

  void _writeTable(dom.Element table) {
    final rows = <List<List<dom.Node>>>[];
    void collect(dom.Element parent) {
      for (final child in parent.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'tr') {
          final cells = <List<dom.Node>>[];
          for (final cell in child.children) {
            final cellTag = (cell.localName ?? '').toLowerCase();
            if (cellTag == 'td' || cellTag == 'th') cells.add(cell.nodes);
          }
          if (cells.isNotEmpty) rows.add(cells);
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          collect(child);
        }
      }
    }

    collect(table);
    if (rows.isEmpty) return;
    _out.writeln('<table>');
    for (final row in rows) {
      _out.write('<tr>');
      for (final cell in row) {
        final content = _inline(cell).trim();
        _out.write('<td><p>$content</p></td>');
      }
      _out.writeln('</tr>');
    }
    _out.writeln('</table>');
  }

  String _inline(Iterable<dom.Node> nodes) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      if (node is dom.Text) {
        buffer.write(MarkdownHtml.escapeXmlText(node.data));
      } else if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        switch (tag) {
          case 'strong':
          case 'b':
            buffer.write('<strong>${_inline(node.nodes)}</strong>');
          case 'em':
          case 'i':
          case 'cite':
            buffer.write('<emphasis>${_inline(node.nodes)}</emphasis>');
          case 'code':
          case 'kbd':
          case 'samp':
            buffer.write(
              '<code>${MarkdownHtml.escapeXmlText(node.text)}</code>',
            );
          case 'a':
            final href = _attr(node, 'href').trim();
            final inner = _inline(node.nodes);
            if (href.isEmpty) {
              buffer.write(inner);
            } else {
              buffer.write(
                '<a l:href="${MarkdownHtml.escapeXmlAttr(href)}">$inner</a>',
              );
            }
          case 'br':
            buffer.write(' ');
          case 'img':
            final alt = _attr(node, 'alt').trim();
            if (alt.isNotEmpty) {
              buffer.write(MarkdownHtml.escapeXmlText(alt));
            }
          case 'del':
          case 's':
          case 'strike':
            buffer.write(_inline(node.nodes));
          default:
            buffer.write(_inline(node.nodes));
        }
      }
    }
    return buffer.toString();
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
