import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;

import 'markdown_dom.dart';

/// Чистый OOXML-писатель DOCX из Markdown (заголовки, абзацы, инлайн-
/// форматирование, гиперссылки, списки, цитаты, код, таблицы).
abstract final class MarkdownDocxWriter {
  static const String _wNs =
      'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
  static const String _rNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const String _xmlHeader =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

  static Uint8List write(String markdown, {String title = ''}) {
    final builder = _DocxBodyBuilder();
    final nodes = MarkdownHtml.nodesFromMarkdown(markdown);
    builder.writeBlocks(nodes);
    final documentXml = _buildDocumentXml(builder.bodyXml.toString());
    final documentRels = _buildDocumentRels(builder.hyperlinks);

    final archive = Archive();
    archive.add(ArchiveFile.string('[Content_Types].xml', _contentTypes));
    archive.add(ArchiveFile.string('word/document.xml', documentXml));
    archive.add(ArchiveFile.string('word/styles.xml', _stylesXml));
    archive.add(ArchiveFile.string('word/numbering.xml', _numberingXml));
    archive.add(
      ArchiveFile.string('word/_rels/document.xml.rels', documentRels),
    );
    archive.add(
      ArchiveFile.string(
        'docProps/core.xml',
        _buildCoreProps(title.trim().isEmpty ? 'Документ' : title.trim()),
      ),
    );
    archive.add(ArchiveFile.string('_rels/.rels', _rootRelsWithCore));
    return ZipEncoder().encodeBytes(
      archive,
      level: DeflateLevel.defaultCompression,
    );
  }

  static String _buildDocumentXml(String bodyXml) {
    return '$_xmlHeader'
        '<w:document xmlns:w="$_wNs" xmlns:r="$_rNs">'
        '<w:body>$bodyXml'
        '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1134" w:right="850" w:bottom="1134" w:left="1701" '
        'w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>'
        '</w:body></w:document>';
  }

  static String _buildDocumentRels(List<String> hyperlinks) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      )
      ..write(
        '<Relationship Id="rId1" Type="$_rNs/styles" Target="styles.xml"/>',
      )
      ..write(
        '<Relationship Id="rId2" Type="$_rNs/numbering" Target="numbering.xml"/>',
      );
    for (var i = 0; i < hyperlinks.length; i++) {
      buffer.write(
        '<Relationship Id="rId${i + 3}" '
        'Type="$_rNs/hyperlink" Target="${MarkdownHtml.escapeXmlAttr(hyperlinks[i])}" '
        'TargetMode="External"/>',
      );
    }
    buffer.write('</Relationships>');
    return buffer.toString();
  }

  static String _buildCoreProps(String title) {
    final now = DateTime.now().toUtc().toIso8601String();
    return '$_xmlHeader'
        '<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>${MarkdownHtml.escapeXmlText(title)}</dc:title>'
        '<dc:creator>OmniForge</dc:creator>'
        '<cp:lastModifiedBy>OmniForge</cp:lastModifiedBy>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">$now</dcterms:created>'
        '<dcterms:modified xsi:type="dcterms:W3CDTF">$now</dcterms:modified>'
        '</cp:coreProperties>';
  }

  static const String _rootRelsWithCore =
      '$_xmlHeader'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="$_rNs/officeDocument" Target="word/document.xml"/>'
      '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
      '</Relationships>';

  static const String _contentTypes =
      '$_xmlHeader'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
      '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>'
      '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
      '</Types>';

  static const String _stylesXml =
      '$_xmlHeader'
      '<w:styles xmlns:w="$_wNs">'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal">'
      '<w:name w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr>'
      '</w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="0"/><w:spacing w:before="240" w:after="120"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="40"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="1"/><w:spacing w:before="200" w:after="100"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="2"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading4"><w:name w:val="heading 4"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="3"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="26"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading5"><w:name w:val="heading 5"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="4"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="24"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading6"><w:name w:val="heading 6"/>'
      '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:keepNext/><w:outlineLvl w:val="5"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="22"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/>'
      '<w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60"/></w:pPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/>'
      '<w:basedOn w:val="Normal"/><w:rPr><w:i/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="CodeBlock"><w:name w:val="Code Block"/>'
      '<w:basedOn w:val="Normal"/><w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F6F8FA"/><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>'
      '<w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/><w:sz w:val="18"/></w:rPr></w:style>'
      '</w:styles>';

  static final String _numberingXml = _buildNumberingXml();

  static String _buildNumberingXml() {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write('<w:numbering xmlns:w="$_wNs">')
      ..write(
        '<w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>',
      );
    for (var level = 0; level < 9; level++) {
      buffer.write(
        '<w:lvl w:ilvl="$level"><w:start w:val="1"/>'
        '<w:numFmt w:val="bullet"/><w:lvlText w:val="•"/>'
        '<w:lvlJc w:val="left"/>'
        '<w:pPr><w:ind w:left="${720 + level * 360}" w:hanging="360"/></w:pPr>'
        '<w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/></w:rPr></w:lvl>',
      );
    }
    buffer.write('</w:abstractNum>');
    buffer.write(
      '<w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/>',
    );
    for (var level = 0; level < 9; level++) {
      buffer.write(
        '<w:lvl w:ilvl="$level"><w:start w:val="1"/>'
        '<w:numFmt w:val="decimal"/><w:lvlText w:val="%${level + 1}."/>'
        '<w:lvlJc w:val="left"/>'
        '<w:pPr><w:ind w:left="${720 + level * 360}" w:hanging="360"/></w:pPr>'
        '</w:lvl>',
      );
    }
    buffer.write('</w:abstractNum>');
    buffer
      ..write('<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>')
      ..write('<w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>')
      ..write('</w:numbering>');
    return buffer.toString();
  }
}

class _RunStyle {
  const _RunStyle({
    this.bold = false,
    this.italic = false,
    this.strike = false,
    this.code = false,
    this.link = false,
  });

  final bool bold;
  final bool italic;
  final bool strike;
  final bool code;
  final bool link;

  _RunStyle copyWith({
    bool? bold,
    bool? italic,
    bool? strike,
    bool? code,
    bool? link,
  }) => _RunStyle(
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    strike: strike ?? this.strike,
    code: code ?? this.code,
    link: link ?? this.link,
  );
}

class _DocxBodyBuilder {
  final StringBuffer bodyXml = StringBuffer();
  final List<String> hyperlinks = <String>[];

  void writeBlocks(
    Iterable<dom.Node> nodes, {
    int indent = 0,
    int listLevel = 0,
  }) {
    final inline = <dom.Node>[];
    void flushInline() {
      if (inline.isEmpty) return;
      final visible = inline.any(
        (node) =>
            node is dom.Element ||
            (node is dom.Text && node.data.trim().isNotEmpty),
      );
      final xml = visible ? _runsXml(inline, const _RunStyle()) : '';
      inline.clear();
      if (xml.trim().isEmpty) return;
      _writeParagraphXml(xml, indent: indent);
    }

    for (final node in nodes) {
      if (node is dom.Text) {
        inline.add(node);
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'ul' || tag == 'ol') {
        flushInline();
        _writeList(
          node,
          ordered: tag == 'ol',
          level: listLevel,
          indent: indent,
        );
      } else if (_isBlockTag(tag)) {
        flushInline();
        _writeBlock(node, indent: indent, listLevel: listLevel);
      } else {
        inline.add(node);
      }
    }
    flushInline();
  }

  bool _isBlockTag(String tag) => const <String>{
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'p',
    'pre',
    'blockquote',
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
  }.contains(tag);

  void _writeBlock(dom.Element element, {int indent = 0, int listLevel = 0}) {
    final tag = (element.localName ?? '').toLowerCase();
    if (tag.startsWith('h') &&
        tag.length == 2 &&
        int.tryParse(tag.substring(1)) != null) {
      final level = int.parse(tag.substring(1));
      final xml = _runsXml(
        element.nodes,
        const _RunStyle(),
        headingLevel: level,
      );
      if (xml.trim().isNotEmpty) {
        _writeParagraphXml(xml, style: 'Heading$level', indent: indent);
      }
      return;
    }
    switch (tag) {
      case 'p':
      case 'address':
        final xml = _runsXml(element.nodes, const _RunStyle());
        if (xml.trim().isNotEmpty) _writeParagraphXml(xml, indent: indent);
      case 'pre':
        _writeCodeBlock(element.text, indent: indent);
      case 'blockquote':
        writeBlocks(element.nodes, indent: indent + 360, listLevel: listLevel);
      case 'table':
        _writeTable(element, indent: indent);
      case 'hr':
        bodyXml.write(
          '<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="999999"/></w:pBdr></w:pPr></w:p>',
        );
      case 'dt':
      case 'summary':
        final xml = _runsXml(element.nodes, const _RunStyle(bold: true));
        if (xml.trim().isNotEmpty) _writeParagraphXml(xml, indent: indent);
      case 'figcaption':
        final xml = _runsXml(element.nodes, const _RunStyle(italic: true));
        if (xml.trim().isNotEmpty) _writeParagraphXml(xml, indent: indent);
      default:
        writeBlocks(element.nodes, indent: indent, listLevel: listLevel);
    }
  }

  void _writeCodeBlock(String code, {int indent = 0}) {
    var text = code.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.startsWith('\n')) text = text.substring(1);
    if (text.endsWith('\n')) text = text.substring(0, text.length - 1);
    final lines = text.split('\n');
    for (final line in lines) {
      final run = line.isEmpty
          ? '<w:r><w:t xml:space="preserve"></w:t></w:r>'
          : _runXml(line, const _RunStyle(code: true), preserve: true);
      _writeParagraphXml(run, style: 'CodeBlock', indent: indent);
    }
  }

  void _writeList(
    dom.Element list, {
    required bool ordered,
    required int level,
    required int indent,
  }) {
    for (final item in list.children) {
      if ((item.localName ?? '').toLowerCase() != 'li') continue;
      final numId = ordered ? 2 : 1;
      final primaryNodes = <dom.Node>[];
      final nestedBlocks = <dom.Element>[];
      var sawBlock = false;
      for (final node in item.nodes) {
        if (node is dom.Element) {
          final tag = (node.localName ?? '').toLowerCase();
          if (tag == 'ul' || tag == 'ol' || _isBlockTag(tag)) {
            sawBlock = true;
            nestedBlocks.add(node);
            continue;
          }
        }
        if (!sawBlock) {
          primaryNodes.add(node);
        } else if (node is dom.Text && node.data.trim().isNotEmpty) {
          primaryNodes.add(node);
        }
      }
      if (primaryNodes.every(
            (node) => node is dom.Text && node.data.trim().isEmpty,
          ) &&
          nestedBlocks.isNotEmpty) {
        final first = nestedBlocks.first;
        final firstTag = (first.localName ?? '').toLowerCase();
        if (firstTag == 'p' || firstTag == 'div') {
          primaryNodes
            ..clear()
            ..addAll(first.nodes);
          nestedBlocks.removeAt(0);
        }
      }
      final checkbox = _checkboxPrefix(item);
      final xml = _runsXml(primaryNodes, const _RunStyle());
      final contentXml = checkbox == null
          ? xml
          : _runXml(checkbox, const _RunStyle()) + xml;
      if (contentXml.trim().isNotEmpty) {
        _writeParagraphXml(
          contentXml,
          style: 'ListParagraph',
          indent: indent,
          numId: numId,
          ilvl: level,
        );
      }
      for (final child in nestedBlocks) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'ul' || tag == 'ol') {
          _writeList(
            child,
            ordered: tag == 'ol',
            level: level + 1,
            indent: indent,
          );
        } else if (tag == 'p' || tag == 'div') {
          final nestedXml = _runsXml(child.nodes, const _RunStyle());
          if (nestedXml.trim().isNotEmpty) {
            _writeParagraphXml(
              nestedXml,
              style: 'ListParagraph',
              indent: indent + 720,
              numId: numId,
              ilvl: level,
            );
          }
        } else {
          _writeBlock(child, indent: indent, listLevel: level + 1);
        }
      }
    }
  }

  String? _checkboxPrefix(dom.Element item) {
    for (final node in item.nodes) {
      if (node is dom.Text && node.data.trim().isEmpty) continue;
      if (node is! dom.Element) return null;
      final tag = (node.localName ?? '').toLowerCase();
      if (tag == 'input' && _attr(node, 'type').toLowerCase() == 'checkbox') {
        return node.attributes.containsKey('checked') ? '[x] ' : '[ ] ';
      }
      if (tag == 'p' || tag == 'div' || tag == 'label' || tag == 'span') {
        for (final inner in node.nodes) {
          if (inner is dom.Element &&
              (inner.localName ?? '').toLowerCase() == 'input') {
            return inner.attributes.containsKey('checked') ? '[x] ' : '[ ] ';
          }
        }
      }
      return null;
    }
    return null;
  }

  void _writeTable(dom.Element table, {required int indent}) {
    final rows = <List<List<dom.Node>>>[];
    var hasHeader = false;

    void collect(dom.Element parent, {required bool inHeader}) {
      for (final child in parent.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'tr') {
          final cells = <List<dom.Node>>[];
          for (final cell in child.children) {
            final cellTag = (cell.localName ?? '').toLowerCase();
            if (cellTag != 'td' && cellTag != 'th') continue;
            if (cellTag == 'th') hasHeader = true;
            cells.add(cell.nodes);
          }
          if (cells.isNotEmpty) rows.add(cells);
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          collect(child, inHeader: inHeader || tag == 'thead');
        }
      }
    }

    collect(table, inHeader: false);
    if (rows.isEmpty) return;
    var columns = 0;
    for (final row in rows) {
      if (row.length > columns) columns = row.length;
    }
    final buffer = StringBuffer()
      ..write(
        '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/>'
        '<w:tblBorders>'
        '<w:top w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '<w:left w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '<w:right w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '<w:insideV w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/>'
        '</w:tblBorders></w:tblPr><w:tblGrid>',
      );
    for (var i = 0; i < columns; i++) {
      buffer.write('<w:gridCol w:w="${9000 ~/ columns}"/>');
    }
    buffer.write('</w:tblGrid>');
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      final headerRow = r == 0 && (hasHeader || rows.length > 1);
      buffer.write('<w:tr>');
      if (headerRow) buffer.write('<w:trPr><w:tblHeader/></w:trPr>');
      for (var c = 0; c < columns; c++) {
        buffer.write('<w:tc><w:tcPr><w:tcW w:w="0" w:type="auto"/></w:tcPr>');
        final nodes = c < row.length ? row[c] : const <dom.Node>[];
        final xml = _runsXml(nodes, const _RunStyle());
        if (xml.trim().isEmpty) {
          buffer.write('<w:p/>');
        } else {
          buffer.write('<w:p><w:pPr><w:spacing w:after="0"/></w:pPr>');
          buffer.write(xml);
          buffer.write('</w:p>');
        }
        buffer.write('</w:tc>');
      }
      buffer.write('</w:tr>');
    }
    buffer.write('</w:tbl>');
    // Пустой абзац после таблицы (Word требует разделитель).
    buffer.write('<w:p/>');
    bodyXml.write(buffer.toString());
  }

  void _writeParagraphXml(
    String runsXml, {
    String? style,
    int indent = 0,
    int? numId,
    int? ilvl,
  }) {
    final buffer = StringBuffer('<w:p><w:pPr>');
    if (style != null) buffer.write('<w:pStyle w:val="$style"/>');
    if (numId != null) {
      buffer.write(
        '<w:numPr><w:ilvl w:val="${ilvl ?? 0}"/><w:numId w:val="$numId"/></w:numPr>',
      );
    }
    if (indent > 0) {
      buffer.write('<w:ind w:left="$indent"/>');
    }
    buffer.write('</w:pPr>$runsXml</w:p>');
    bodyXml.write(buffer.toString());
  }

  String _runsXml(
    Iterable<dom.Node> nodes,
    _RunStyle style, {
    int? headingLevel,
  }) {
    final buffer = StringBuffer();
    _visitInline(nodes, style, buffer, headingLevel: headingLevel);
    return buffer.toString();
  }

  void _visitInline(
    Iterable<dom.Node> nodes,
    _RunStyle style,
    StringBuffer buffer, {
    int? headingLevel,
  }) {
    for (final node in nodes) {
      if (node is dom.Text) {
        final text = node.data.replaceAll('\u00A0', ' ');
        if (text.isEmpty) continue;
        buffer.write(_runXml(text, style, preserve: true));
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is! dom.Element) continue;
      final tag = (node.localName ?? '').toLowerCase();
      switch (tag) {
        case 'br':
          buffer.write('<w:r><w:br/></w:r>');
        case 'strong':
        case 'b':
          _visitInline(node.nodes, style.copyWith(bold: true), buffer);
        case 'em':
        case 'i':
        case 'cite':
          _visitInline(node.nodes, style.copyWith(italic: true), buffer);
        case 'del':
        case 's':
        case 'strike':
          _visitInline(node.nodes, style.copyWith(strike: true), buffer);
        case 'code':
        case 'kbd':
        case 'samp':
          final text = node.text.replaceAll('\u00A0', ' ');
          buffer.write(
            _runXml(text, style.copyWith(code: true), preserve: true),
          );
        case 'a':
          final href = _attr(node, 'href').trim();
          if (href.isEmpty) {
            _visitInline(node.nodes, style, buffer);
            break;
          }
          final before = _runsXml(node.nodes, style.copyWith(link: true));
          if (before.trim().isEmpty) break;
          hyperlinks.add(href);
          final relId = 'rId${hyperlinks.length + 2}';
          buffer.write(
            '<w:hyperlink r:id="$relId" w:history="1">$before</w:hyperlink>',
          );
        case 'img':
          final alt = _attr(node, 'alt').trim();
          final src = _attr(node, 'src').trim();
          final label = alt.isEmpty ? (src.isEmpty ? '' : src) : alt;
          if (label.isNotEmpty) {
            buffer.write(
              _runXml('[Изображение: $label]', style.copyWith(italic: true)),
            );
          }
        case 'hr':
          break;
        default:
          _visitInline(node.nodes, style, buffer, headingLevel: headingLevel);
      }
    }
  }

  String _runXml(String text, _RunStyle style, {bool preserve = false}) {
    final props = StringBuffer();
    if (style.code) {
      props.write('<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/>');
    }
    if (style.bold) props.write('<w:b/>');
    if (style.italic) props.write('<w:i/>');
    if (style.strike) props.write('<w:strike/>');
    if (style.link) {
      props.write('<w:color w:val="0563C1"/><w:u w:val="single"/>');
    }
    final rPr = props.isEmpty ? '' : '<w:rPr>$props</w:rPr>';
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final content = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) content.write('<w:br/>');
      if (lines[i].isNotEmpty || lines.length == 1) {
        final space = preserve ? ' xml:space="preserve"' : '';
        content.write(
          '<w:t$space>${MarkdownHtml.escapeXmlText(lines[i])}</w:t>',
        );
      }
    }
    return '<w:r>$rPr$content</w:r>';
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
