import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;

import 'markdown_dom.dart';

/// Чистый OOXML-генератор PPTX из Markdown (16:9).
///
/// Каждый заголовок `h1`/`h2` открывает слайд; абзацы и пункты списков
/// становятся маркерами, таблицы — таблицами PowerPoint, ссылки —
/// гиперссылками, `h3`–`h6` — подзаголовками. Без заголовков создаётся один
/// слайд с заголовком из имени файла.
abstract final class MarkdownPptxWriter {
  static const String _pNs =
      'http://schemas.openxmlformats.org/presentationml/2006/main';
  static const String _aNs =
      'http://schemas.openxmlformats.org/drawingml/2006/main';
  static const String _rNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const String _relNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';
  static const String _xmlHeader =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

  static Uint8List write(String markdown, {String title = ''}) {
    final slides = _buildSlides(markdown, title);
    if (slides.isEmpty) {
      slides.add(
        _Slide(
          title: title.trim().isEmpty ? 'Документ' : title.trim(),
          blocks: const <_SlideBlock>[],
        ),
      );
    }
    final archive = Archive();
    archive.add(
      ArchiveFile.string('[Content_Types].xml', _contentTypes(slides.length)),
    );
    archive.add(ArchiveFile.string('_rels/.rels', _rootRels));
    archive.add(
      ArchiveFile.string(
        'ppt/presentation.xml',
        _presentationXml(slides.length),
      ),
    );
    archive.add(
      ArchiveFile.string(
        'ppt/_rels/presentation.xml.rels',
        _presentationRels(slides.length),
      ),
    );
    archive.add(
      ArchiveFile.string('ppt/slideMasters/slideMaster1.xml', _slideMasterXml),
    );
    archive.add(
      ArchiveFile.string(
        'ppt/slideMasters/_rels/slideMaster1.xml.rels',
        _slideMasterRels,
      ),
    );
    archive.add(
      ArchiveFile.string('ppt/slideLayouts/slideLayout1.xml', _slideLayoutXml),
    );
    archive.add(
      ArchiveFile.string(
        'ppt/slideLayouts/_rels/slideLayout1.xml.rels',
        _slideLayoutRels,
      ),
    );
    archive.add(ArchiveFile.string('ppt/theme/theme1.xml', _themeXml));
    archive.add(
      ArchiveFile.string(
        'docProps/core.xml',
        _coreXml(title.trim().isEmpty ? 'OmniForge' : title.trim()),
      ),
    );
    for (var i = 0; i < slides.length; i++) {
      final rendered = _renderSlide(slides[i], i + 1);
      archive.add(
        ArchiveFile.string('ppt/slides/slide${i + 1}.xml', rendered.xml),
      );
      archive.add(
        ArchiveFile.string(
          'ppt/slides/_rels/slide${i + 1}.xml.rels',
          _slideRels(rendered.hyperlinks),
        ),
      );
    }
    return ZipEncoder().encodeBytes(
      archive,
      level: DeflateLevel.defaultCompression,
    );
  }

  static List<_Slide> _buildSlides(String markdown, String title) {
    final nodes = MarkdownHtml.nodesFromMarkdown(markdown);
    final slides = <_Slide>[];
    _Slide? current;
    final leadingBlocks = <_SlideBlock>[];

    void ensureSlide() {
      if (current != null) return;
      current = _Slide(
        title: title.trim().isEmpty ? 'Документ' : title.trim(),
        blocks: leadingBlocks,
      );
      leadingBlocks.clear();
    }

    void addBlock(_SlideBlock block) {
      if (current == null) {
        leadingBlocks.add(block);
      } else {
        current!.blocks.add(block);
      }
    }

    void visitNodes(Iterable<dom.Node> list) {
      final inline = <dom.Node>[];
      void flushInline() {
        if (inline.isEmpty) return;
        final nodesCopy = List<dom.Node>.from(inline);
        inline.clear();
        final hasText = _plainInline(nodesCopy).trim().isNotEmpty;
        if (hasText) {
          addBlock(_SlideBlock(inlineNodes: nodesCopy, bulletLevel: 0));
        }
      }

      for (final node in list) {
        if (node is dom.Text) {
          inline.add(node);
          continue;
        }
        if (node is dom.Comment) continue;
        if (node is! dom.Element) continue;
        final tag = (node.localName ?? '').toLowerCase();
        if (tag == 'h1' || tag == 'h2') {
          flushInline();
          final headingText = _plainInline(node.nodes).trim();
          if (headingText.isNotEmpty) {
            current = _Slide(title: headingText, blocks: <_SlideBlock>[]);
            slides.add(current!);
          }
        } else if (tag == 'h3' || tag == 'h4' || tag == 'h5' || tag == 'h6') {
          flushInline();
          final headingText = _plainInline(node.nodes).trim();
          if (headingText.isNotEmpty) {
            addBlock(
              _SlideBlock(
                inlineNodes: node.nodes,
                bulletLevel: 0,
                subheading: true,
              ),
            );
          }
        } else if (tag == 'ul' || tag == 'ol') {
          flushInline();
          _collectList(node, 0, addBlock);
        } else if (tag == 'table') {
          flushInline();
          final table = _extractTable(node);
          if (table != null) addBlock(_SlideBlock(table: table));
        } else if (tag == 'pre') {
          flushInline();
          final code = node.text.trim();
          if (code.isNotEmpty) {
            for (final line in code.split('\n')) {
              if (line.trim().isEmpty) continue;
              addBlock(
                _SlideBlock(
                  inlineNodes: <dom.Node>[dom.Text(line)],
                  bulletLevel: 0,
                  code: true,
                ),
              );
            }
          }
        } else if (_blockTags.contains(tag)) {
          flushInline();
          final inner = _plainInline(node.nodes).trim();
          if (inner.isNotEmpty) {
            addBlock(_SlideBlock(inlineNodes: node.nodes, bulletLevel: 0));
          }
        } else if (tag == 'hr') {
          flushInline();
        } else {
          inline.add(node);
        }
      }
      flushInline();
    }

    visitNodes(nodes);
    if (current == null && leadingBlocks.isNotEmpty) {
      ensureSlide();
    }
    if (slides.isEmpty && leadingBlocks.isEmpty) {
      // Пустой документ — один слайд с заголовком.
    }
    return slides;
  }

  static void _collectList(
    dom.Element list,
    int level,
    void Function(_SlideBlock) add,
  ) {
    final ordered = (list.localName ?? '').toLowerCase() == 'ol';
    final start = ordered ? (int.tryParse(_attr(list, 'start')) ?? 1) : 1;
    var index = 0;
    for (final item in list.children) {
      if ((item.localName ?? '').toLowerCase() != 'li') continue;
      final prefix = ordered ? '${start + index}. ' : '';
      index++;
      final inlineNodes = <dom.Node>[if (prefix.isNotEmpty) dom.Text(prefix)];
      final nested = <dom.Element>[];
      for (final node in item.nodes) {
        if (node is dom.Element) {
          final tag = (node.localName ?? '').toLowerCase();
          if (tag == 'ul' || tag == 'ol') {
            nested.add(node);
            continue;
          }
          if (_blockTags.contains(tag) && tag != 'p') {
            nested.add(node);
            continue;
          }
        }
        inlineNodes.add(node);
      }
      if (_plainInline(inlineNodes).trim().isNotEmpty) {
        add(_SlideBlock(inlineNodes: inlineNodes, bulletLevel: level));
      }
      for (final child in nested) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'ul' || tag == 'ol') {
          _collectList(child, level + 1, add);
        } else {
          final inner = _plainInline(child.nodes).trim();
          if (inner.isNotEmpty) {
            add(_SlideBlock(inlineNodes: child.nodes, bulletLevel: level + 1));
          }
        }
      }
    }
  }

  static _SlideTable? _extractTable(dom.Element table) {
    final rows = <List<String>>[];
    void collect(dom.Element parent) {
      for (final child in parent.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'tr') {
          final cells = <String>[];
          for (final cell in child.children) {
            final cellTag = (cell.localName ?? '').toLowerCase();
            if (cellTag != 'td' && cellTag != 'th') continue;
            cells.add(
              _plainInline(cell.nodes).replaceAll(RegExp(r'\s+'), ' ').trim(),
            );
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
    return _SlideTable(
      rows: <List<String>>[
        for (final row in rows)
          <String>[
            for (var i = 0; i < columns; i++) i < row.length ? row[i] : '',
          ],
      ],
    );
  }

  static _RenderedSlide _renderSlide(_Slide slide, int slideNumber) {
    final shapes = StringBuffer();
    var shapeId = 2;
    final hyperlinks = <String>[];

    // Заголовок слайда.
    shapes.write(
      _textBoxXml(
        id: shapeId++,
        name: 'Title $slideNumber',
        x: 457200,
        y: 274638,
        cx: 8229600,
        cy: 800100,
        titlePlaceholder: true,
        paragraphs: <String>[
          _paragraphXml(
            _inlineRuns(
              slide.title,
              _RunStyle(fontSize: 3000, bold: true),
              hyperlinks,
            ),
          ),
        ],
      ),
    );

    var y = 1219200;
    final bodyBottom = 4800600;
    for (final block in slide.blocks) {
      if (y > bodyBottom) break;
      if (block.table != null) {
        final table = block.table!;
        final rowHeight = 320040;
        final height = rowHeight * table.rows.length;
        final clampedHeight = height > (bodyBottom - y)
            ? bodyBottom - y
            : height;
        shapes.write(
          _tableXml(
            id: shapeId++,
            name: 'Table $slideNumber',
            x: 457200,
            y: y,
            cx: 8229600,
            cy: clampedHeight,
            rows: table.rows,
            rowHeight: rowHeight,
          ),
        );
        y += clampedHeight + 120000;
        continue;
      }
      final style = block.code
          ? const _RunStyle(fontSize: 1400, code: true)
          : _RunStyle(
              fontSize: block.bulletLevel == 0 ? 1800 : 1600,
              bold: block.subheading,
            );
      final runs = _inlineRunsNodes(block.inlineNodes, style, hyperlinks);
      if (runs.trim().isEmpty) continue;
      final level = block.bulletLevel.clamp(0, 8);
      final indent = 228600 + level * 342900;
      shapes.write(
        _textBoxXml(
          id: shapeId++,
          name: 'Content $slideNumber',
          x: 457200,
          y: y,
          cx: 8229600,
          cy: 420000,
          wrap: false,
          paragraphs: <String>[
            _paragraphXml(
              runs,
              level: level,
              bullet: block.code || block.subheading ? null : '•',
              marginLeft: indent,
              indent: -indent + 228600,
            ),
          ],
        ),
      );
      y += 420000;
    }

    final xml =
        '$_xmlHeader'
        '<p:sld xmlns:a="$_aNs" xmlns:r="$_rNs" xmlns:p="$_pNs">'
        '<p:cSld><p:spTree>'
        '$_groupProps'
        '$shapes'
        '</p:spTree></p:cSld>'
        '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>'
        '</p:sld>';
    return _RenderedSlide(xml: xml, hyperlinks: hyperlinks);
  }

  static String _textBoxXml({
    required int id,
    required String name,
    required int x,
    required int y,
    required int cx,
    required int cy,
    required List<String> paragraphs,
    bool wrap = true,
    bool titlePlaceholder = false,
  }) {
    final wrapAttr = wrap ? 'square' : 'none';
    final placeholder = titlePlaceholder ? '<p:ph type="title"/>' : '';
    return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="$name"/>'
        '<p:cNvSpPr txBox="1"/><p:nvPr>$placeholder</p:nvPr></p:nvSpPr>'
        '<p:spPr><a:xfrm><a:off x="$x" y="$y"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>'
        '<p:txBody><a:bodyPr wrap="$wrapAttr" lIns="91440" tIns="45720" rIns="91440" bIns="45720"/>'
        '<a:lstStyle/>${paragraphs.join()}</p:txBody></p:sp>';
  }

  static String _paragraphXml(
    String runs, {
    int? level,
    String? bullet,
    int? marginLeft,
    int? indent,
  }) {
    final pPrAttrs = StringBuffer();
    if (level != null) pPrAttrs.write(' lvl="$level"');
    if (marginLeft != null) pPrAttrs.write(' marL="$marginLeft"');
    if (indent != null) pPrAttrs.write(' indent="$indent"');
    final bulletXml = bullet != null
        ? '<a:buFont typeface="Arial"/><a:buChar char="$bullet"/>'
        : '<a:buNone/>';
    return '<a:p><a:pPr$pPrAttrs>$bulletXml</a:pPr>$runs</a:p>';
  }

  static String _tableXml({
    required int id,
    required String name,
    required int x,
    required int y,
    required int cx,
    required int cy,
    required List<List<String>> rows,
    required int rowHeight,
  }) {
    final columns = rows.isEmpty ? 0 : rows.first.length;
    if (columns == 0) return '';
    final columnWidth = cx ~/ columns;
    final buffer = StringBuffer()
      ..write('<p:graphicFrame><p:nvGraphicFramePr>')
      ..write('<p:cNvPr id="$id" name="$name"/>')
      ..write(
        '<p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr>',
      )
      ..write('<p:nvPr/></p:nvGraphicFramePr>')
      ..write(
        '<p:xfrm><a:off x="$x" y="$y"/><a:ext cx="$cx" cy="$cy"/></p:xfrm>',
      )
      ..write(
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">',
      )
      ..write('<a:tbl><a:tblPr firstRow="1" bandRow="1"/>')
      ..write('<a:tblGrid>');
    for (var c = 0; c < columns; c++) {
      buffer.write('<a:gridCol w="$columnWidth"/>');
    }
    buffer.write('</a:tblGrid>');
    for (var r = 0; r < rows.length; r++) {
      buffer.write('<a:tr h="$rowHeight">');
      for (var c = 0; c < columns; c++) {
        final text = c < rows[r].length ? rows[r][c] : '';
        buffer.write('<a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p>');
        if (text.isNotEmpty) {
          buffer.write(
            '<a:r><a:rPr lang="ru-RU" sz="1400"/>'
            '<a:t>${MarkdownHtml.escapeXmlText(text)}</a:t></a:r>',
          );
        }
        buffer.write('</a:p></a:txBody><a:tcPr/></a:tc>');
      }
      buffer.write('</a:tr>');
    }
    buffer.write('</a:tbl></a:graphicData></a:graphic></p:graphicFrame>');
    return buffer.toString();
  }

  static String _inlineRuns(
    String text,
    _RunStyle style,
    List<String> hyperlinks,
  ) {
    return '<a:r><a:rPr lang="ru-RU" sz="${style.fontSize}"'
        '${style.bold ? ' b="1"' : ''}${style.italic ? ' i="1"' : ''}>'
        '${style.code ? '<a:latin typeface="Consolas"/>' : ''}'
        '</a:rPr><a:t>${MarkdownHtml.escapeXmlText(text)}</a:t></a:r>';
  }

  static String _inlineRunsNodes(
    Iterable<dom.Node> nodes,
    _RunStyle style,
    List<String> hyperlinks,
  ) {
    final buffer = StringBuffer();
    for (final node in nodes) {
      if (node is dom.Text) {
        final text = node.data.replaceAll('\u00A0', ' ');
        if (text.isEmpty) continue;
        buffer.write(_runXml(text, style));
      } else if (node is dom.Element) {
        final tag = (node.localName ?? '').toLowerCase();
        switch (tag) {
          case 'br':
            buffer.write(_runXml('\n', style));
          case 'strong':
          case 'b':
            buffer.write(
              _inlineRunsNodes(
                node.nodes,
                style.copyWith(bold: true),
                hyperlinks,
              ),
            );
          case 'em':
          case 'i':
          case 'cite':
            buffer.write(
              _inlineRunsNodes(
                node.nodes,
                style.copyWith(italic: true),
                hyperlinks,
              ),
            );
          case 'code':
          case 'kbd':
          case 'samp':
            buffer.write(_runXml(node.text, style.copyWith(code: true)));
          case 'a':
            final href = _attr(node, 'href').trim();
            final inner = _inlineRunsNodes(
              node.nodes,
              style.copyWith(link: true),
              hyperlinks,
            );
            if (href.isEmpty || inner.trim().isEmpty) {
              buffer.write(inner);
            } else {
              hyperlinks.add(href);
              final relId = 'rId${hyperlinks.length + 1}';
              buffer.write(
                inner.replaceFirst(
                  '></a:rPr>',
                  '><a:hlinkClick r:id="$relId"/></a:rPr>',
                ),
              );
            }
          case 'img':
            final alt = _attr(node, 'alt').trim();
            if (alt.isNotEmpty) {
              buffer.write(_runXml(alt, style.copyWith(italic: true)));
            }
          default:
            buffer.write(_inlineRunsNodes(node.nodes, style, hyperlinks));
        }
      }
    }
    return buffer.toString();
  }

  static String _runXml(String text, _RunStyle style) {
    if (text.isEmpty) return '';
    final props = StringBuffer()..write('lang="ru-RU" sz="${style.fontSize}"');
    if (style.bold) props.write(' b="1"');
    if (style.italic) props.write(' i="1"');
    if (style.link) props.write(' u="sng"');
    final extra = style.code ? '<a:latin typeface="Consolas"/>' : '';
    final color = style.link
        ? '<a:solidFill><a:srgbClr val="0563C1"/></a:solidFill>'
        : '';
    return '<a:r><a:rPr $props>$color$extra</a:rPr>'
        '<a:t>${MarkdownHtml.escapeXmlText(text)}</a:t></a:r>';
  }

  static String _slideRels(List<String> hyperlinks) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write('<Relationships xmlns="$_relNs">')
      ..write(
        '<Relationship Id="rId1" Type="$_rNs/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>',
      );
    for (var i = 0; i < hyperlinks.length; i++) {
      buffer.write(
        '<Relationship Id="rId${i + 2}" Type="$_rNs/hyperlink" '
        'Target="${MarkdownHtml.escapeXmlAttr(hyperlinks[i])}" TargetMode="External"/>',
      );
    }
    buffer.write('</Relationships>');
    return buffer.toString();
  }

  static String _presentationXml(int slideCount) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write(
        '<p:presentation xmlns:a="$_aNs" xmlns:r="$_rNs" xmlns:p="$_pNs" saveSubsetFonts="1">',
      )
      ..write(
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>',
      )
      ..write('<p:sldIdLst>');
    for (var i = 0; i < slideCount; i++) {
      buffer.write('<p:sldId id="${256 + i}" r:id="rId${i + 2}"/>');
    }
    buffer
      ..write('</p:sldIdLst>')
      ..write('<p:sldSz cx="9144000" cy="5143500" type="screen16x9"/>')
      ..write('<p:notesSz cx="6858000" cy="9144000"/>')
      ..write('</p:presentation>');
    return buffer.toString();
  }

  static String _presentationRels(int slideCount) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write('<Relationships xmlns="$_relNs">')
      ..write(
        '<Relationship Id="rId1" Type="$_rNs/slideMaster" Target="slideMasters/slideMaster1.xml"/>',
      );
    for (var i = 0; i < slideCount; i++) {
      buffer.write(
        '<Relationship Id="rId${i + 2}" Type="$_rNs/slide" Target="slides/slide${i + 1}.xml"/>',
      );
    }
    buffer.write('</Relationships>');
    return buffer.toString();
  }

  static String _contentTypes(int slideCount) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write(
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
        '<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>'
        '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>'
        '<Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>',
      );
    for (var i = 0; i < slideCount; i++) {
      buffer.write(
        '<Override PartName="/ppt/slides/slide${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>',
      );
    }
    buffer.write('</Types>');
    return buffer.toString();
  }

  static String _coreXml(String title) {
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

  static const String _groupProps =
      '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
      '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>'
      '<a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>';

  static const String _rootRels =
      '$_xmlHeader'
      '<Relationships xmlns="$_relNs">'
      '<Relationship Id="rId1" Type="$_rNs/officeDocument" Target="ppt/presentation.xml"/>'
      '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
      '</Relationships>';

  static const String _slideMasterRels =
      '$_xmlHeader'
      '<Relationships xmlns="$_relNs">'
      '<Relationship Id="rId1" Type="$_rNs/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>'
      '<Relationship Id="rId2" Type="$_rNs/theme" Target="../theme/theme1.xml"/>'
      '</Relationships>';

  static const String _slideLayoutRels =
      '$_xmlHeader'
      '<Relationships xmlns="$_relNs">'
      '<Relationship Id="rId1" Type="$_rNs/slideMaster" Target="../slideMasters/slideMaster1.xml"/>'
      '</Relationships>';

  static const String _slideMasterXml =
      '$_xmlHeader'
      '<p:sldMaster xmlns:a="$_aNs" xmlns:r="$_rNs" xmlns:p="$_pNs">'
      '<p:cSld name="Master"><p:spTree>$_groupProps</p:spTree></p:cSld>'
      '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" '
      'accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" '
      'accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
      '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>'
      '</p:sldMaster>';

  static const String _slideLayoutXml =
      '$_xmlHeader'
      '<p:sldLayout xmlns:a="$_aNs" xmlns:r="$_rNs" xmlns:p="$_pNs" type="blank" preserve="1">'
      '<p:cSld name="Blank"><p:spTree>$_groupProps</p:spTree></p:cSld>'
      '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>'
      '</p:sldLayout>';

  static const String _themeXml =
      '$_xmlHeader'
      '<a:theme xmlns:a="$_aNs" name="OmniForge"><a:themeElements>'
      '<a:clrScheme name="OmniForge">'
      '<a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1>'
      '<a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1>'
      '<a:dk2><a:srgbClr val="1F497D"/></a:dk2>'
      '<a:lt2><a:srgbClr val="EEECE1"/></a:lt2>'
      '<a:accent1><a:srgbClr val="4F81BD"/></a:accent1>'
      '<a:accent2><a:srgbClr val="C0504D"/></a:accent2>'
      '<a:accent3><a:srgbClr val="9BBB59"/></a:accent3>'
      '<a:accent4><a:srgbClr val="8064A2"/></a:accent4>'
      '<a:accent5><a:srgbClr val="4BACC6"/></a:accent5>'
      '<a:accent6><a:srgbClr val="F79646"/></a:accent6>'
      '<a:hlink><a:srgbClr val="0000FF"/></a:hlink>'
      '<a:folHlink><a:srgbClr val="800080"/></a:folHlink>'
      '</a:clrScheme>'
      '<a:fontScheme name="OmniForge">'
      '<a:majorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>'
      '<a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>'
      '</a:fontScheme>'
      '<a:fmtScheme name="OmniForge">'
      '<a:fillStyleLst>'
      '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
      '<a:gradFill rotWithShape="1"><a:gsLst>'
      '<a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="50000"/></a:schemeClr></a:gs>'
      '<a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:gs>'
      '</a:gsLst><a:lin ang="5400000" scaled="0"/></a:gradFill>'
      '<a:gradFill rotWithShape="1"><a:gsLst>'
      '<a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="80000"/></a:schemeClr></a:gs>'
      '<a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="30000"/></a:schemeClr></a:gs>'
      '</a:gsLst><a:lin ang="5400000" scaled="0"/></a:gradFill>'
      '</a:fillStyleLst>'
      '<a:lnStyleLst>'
      '<a:ln w="9525" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/><a:miter lim="800000"/></a:ln>'
      '<a:ln w="25400" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/><a:miter lim="800000"/></a:ln>'
      '<a:ln w="38100" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/><a:miter lim="800000"/></a:ln>'
      '</a:lnStyleLst>'
      '<a:effectStyleLst>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '</a:effectStyleLst>'
      '<a:bgFillStyleLst>'
      '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:tint val="95000"/></a:schemeClr></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:shade val="90000"/></a:schemeClr></a:solidFill>'
      '</a:bgFillStyleLst>'
      '</a:fmtScheme>'
      '</a:themeElements></a:theme>';

  static String _plainInline(Iterable<dom.Node> nodes) {
    final buffer = StringBuffer();
    void visit(Iterable<dom.Node> list) {
      for (final node in list) {
        if (node is dom.Text) {
          buffer.write(node.data);
        } else if (node is dom.Element) {
          final tag = (node.localName ?? '').toLowerCase();
          if (tag == 'br') {
            buffer.write(' ');
          } else {
            visit(node.nodes);
          }
        }
      }
    }

    visit(nodes);
    return buffer.toString();
  }

  static String _attr(dom.Element element, String name) {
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
  'div',
  'section',
  'article',
  'main',
  'header',
  'footer',
  'aside',
  'nav',
  'blockquote',
  'figure',
  'figcaption',
  'details',
  'summary',
  'dl',
  'dt',
  'dd',
  'address',
};

class _Slide {
  _Slide({required this.title, required this.blocks});

  final String title;
  final List<_SlideBlock> blocks;
}

class _SlideBlock {
  _SlideBlock({
    this.inlineNodes = const <dom.Node>[],
    this.bulletLevel = 0,
    this.subheading = false,
    this.code = false,
    this.table,
  });

  final List<dom.Node> inlineNodes;
  final int bulletLevel;
  final bool subheading;
  final bool code;
  final _SlideTable? table;
}

class _SlideTable {
  const _SlideTable({required this.rows});

  final List<List<String>> rows;
}

class _RunStyle {
  const _RunStyle({
    this.fontSize = 1800,
    this.bold = false,
    this.italic = false,
    this.link = false,
    this.code = false,
  });

  final int fontSize;
  final bool bold;
  final bool italic;
  final bool link;
  final bool code;

  _RunStyle copyWith({
    int? fontSize,
    bool? bold,
    bool? italic,
    bool? link,
    bool? code,
  }) {
    return _RunStyle(
      fontSize: fontSize ?? this.fontSize,
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      link: link ?? this.link,
      code: code ?? this.code,
    );
  }
}

class _RenderedSlide {
  const _RenderedSlide({required this.xml, required this.hyperlinks});

  final String xml;
  final List<String> hyperlinks;
}
