import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'book_document.dart';

/// Чтение FB2 (FictionBook 2) через `package:xml`.
///
/// Поддерживает XML-декларацию `encoding` (UTF-8 и windows-1251 с собственной
/// таблицей CP1251), авторов/название/язык из `description/title-info`,
/// секции (включая вложенные) как главы, параграфы, эпиграфы, цитаты, стихи,
/// подзаголовки, ссылки и изображения-ссылки. Base64-секции `<binary>`
/// пропускаются.
abstract final class Fb2Reader {
  static const List<int> _cp1251 = <int>[
    0x0402,
    0x0403,
    0x201A,
    0x0453,
    0x201E,
    0x2026,
    0x2020,
    0x2021,
    0x20AC,
    0x2030,
    0x0409,
    0x2039,
    0x040A,
    0x040C,
    0x040B,
    0x040F,
    0x0452,
    0x2018,
    0x2019,
    0x201C,
    0x201D,
    0x2022,
    0x2013,
    0x2014,
    0x0098,
    0x2122,
    0x0459,
    0x203A,
    0x045A,
    0x045C,
    0x045B,
    0x045F,
    0x00A0,
    0x040E,
    0x045E,
    0x0408,
    0x00A4,
    0x0490,
    0x00A6,
    0x00A7,
    0x0401,
    0x00A9,
    0x0404,
    0x00AB,
    0x00AC,
    0x00AD,
    0x00AE,
    0x0407,
    0x00B0,
    0x00B1,
    0x0406,
    0x0456,
    0x0491,
    0x00B5,
    0x00B6,
    0x00B7,
    0x0451,
    0x2116,
    0x0454,
    0x00BB,
    0x0458,
    0x0405,
    0x0455,
    0x0457,
    0x0410,
    0x0411,
    0x0412,
    0x0413,
    0x0414,
    0x0415,
    0x0416,
    0x0417,
    0x0418,
    0x0419,
    0x041A,
    0x041B,
    0x041C,
    0x041D,
    0x041E,
    0x041F,
    0x0420,
    0x0421,
    0x0422,
    0x0423,
    0x0424,
    0x0425,
    0x0426,
    0x0427,
    0x0428,
    0x0429,
    0x042A,
    0x042B,
    0x042C,
    0x042D,
    0x042E,
    0x042F,
    0x0430,
    0x0431,
    0x0432,
    0x0433,
    0x0434,
    0x0435,
    0x0436,
    0x0437,
    0x0438,
    0x0439,
    0x043A,
    0x043B,
    0x043C,
    0x043D,
    0x043E,
    0x043F,
    0x0440,
    0x0441,
    0x0442,
    0x0443,
    0x0444,
    0x0445,
    0x0446,
    0x0447,
    0x0448,
    0x0449,
    0x044A,
    0x044B,
    0x044C,
    0x044D,
    0x044E,
    0x044F,
  ];

  static Future<BookDocument> read(File file) async {
    if (!await file.exists()) {
      throw BookFormatException('Файл FB2 не найден: ${file.path}');
    }
    final bytes = await file.readAsBytes();
    return readBytes(bytes, sourceName: file.path);
  }

  static BookDocument readBytes(Uint8List bytes, {String? sourceName}) {
    try {
      return _parse(bytes, sourceName: sourceName);
    } on BookFormatException {
      rethrow;
    } on Object catch (error) {
      throw BookFormatException(
        'Не удалось прочитать FB2${sourceName == null ? '' : ' «$sourceName»'}: $error',
        cause: error,
      );
    }
  }

  /// Декодирует байты windows-1251 (таблица CP1251).
  static String decodeWindows1251(List<int> bytes) {
    final codes = <int>[];
    for (final byte in bytes) {
      final value = byte & 0xFF;
      if (value < 0x80) {
        codes.add(value);
      } else {
        codes.add(_cp1251[value - 0x80]);
      }
    }
    return String.fromCharCodes(codes);
  }

  /// Определяет кодировку по BOM/XML-декларации и декодирует текст FB2.
  static String decodeXmlBytes(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(
        bytes,
        start: 2,
        littleEndian: true,
      ).replaceFirst('\uFEFF', '');
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(
        bytes,
        start: 2,
        littleEndian: false,
      ).replaceFirst('\uFEFF', '');
    }
    final start =
        bytes.length >= 3 &&
            bytes[0] == 0xEF &&
            bytes[1] == 0xBB &&
            bytes[2] == 0xBF
        ? 3
        : 0;
    final probeEnd = bytes.length < start + 512 ? bytes.length : start + 512;
    final head = latin1.decode(bytes.sublist(start, probeEnd));
    final match = RegExp(
      r'''<\?xml[^>]*encoding\s*=\s*["']([^"']+)["']''',
      caseSensitive: false,
    ).firstMatch(head);
    final encoding = match?.group(1)?.trim().toLowerCase();
    if (encoding == null ||
        encoding.isEmpty ||
        encoding == 'utf-8' ||
        encoding == 'utf8') {
      return utf8.decode(bytes.sublist(start)).replaceFirst('\uFEFF', '');
    }
    if (encoding == 'windows-1251' ||
        encoding == 'cp1251' ||
        encoding == 'win-1251') {
      return decodeWindows1251(bytes.sublist(start)).replaceFirst('\uFEFF', '');
    }
    if (encoding == 'us-ascii' || encoding == 'ascii') {
      return latin1.decode(bytes.sublist(start)).replaceFirst('\uFEFF', '');
    }
    throw BookFormatException('Неподдерживаемая кодировка FB2: $encoding');
  }

  static String _decodeUtf16(
    Uint8List bytes, {
    required int start,
    required bool littleEndian,
  }) {
    final data = ByteData.sublistView(bytes);
    final units = <int>[];
    for (var i = start; i + 1 < bytes.length; i += 2) {
      units.add(data.getUint16(i, littleEndian ? Endian.little : Endian.big));
    }
    return String.fromCharCodes(units);
  }

  static BookDocument _parse(Uint8List bytes, {String? sourceName}) {
    if (bytes.isEmpty) {
      throw const BookFormatException('Файл FB2 пуст.');
    }
    final text = decodeXmlBytes(bytes);
    final XmlDocument document;
    try {
      document = XmlDocument.parse(text);
    } on Object catch (error) {
      throw BookFormatException(
        'Не удалось разобрать FB2 как XML: повреждённый или некорректный файл.',
        cause: error,
      );
    }
    final root = document.rootElement;
    if (root.name.local.toLowerCase() != 'fictionbook') {
      throw BookFormatException(
        'Файл не является FB2: корневой элемент <${root.name.qualified}>.',
      );
    }
    final description = _firstChild(root, 'description');
    final titleInfo = description == null
        ? null
        : _firstChild(description, 'title-info');
    final rawTitle = titleInfo == null
        ? null
        : _childNormalizedText(titleInfo, 'book-title');
    final title =
        rawTitle ??
        (sourceName == null
            ? ''
            : p.basenameWithoutExtension(sourceName).trim());
    final authors = <String>[];
    if (titleInfo != null) {
      for (final authorElement in _children(titleInfo, 'author')) {
        final name = _authorName(authorElement);
        if (name.isNotEmpty && !authors.contains(name)) authors.add(name);
      }
    }
    final language = titleInfo == null
        ? null
        : _childNormalizedText(titleInfo, 'lang');

    final bodies = _children(root, 'body').toList(growable: false);
    if (bodies.isEmpty) {
      throw const BookFormatException(
        'В FB2 отсутствует содержимое (элементы body).',
      );
    }

    final chapters = <BookChapter>[];
    for (final body in bodies) {
      final sections = _children(body, 'section').toList(growable: false);
      if (sections.isNotEmpty) {
        for (final section in sections) {
          final chapter = _sectionChapter(section);
          if (chapter != null) chapters.add(chapter);
        }
      } else {
        final html = StringBuffer();
        _renderFb2Blocks(body, html);
        final chapterTitle = _titleText(_firstChild(body, 'title'));
        final htmlText = html.toString().trim();
        if (chapterTitle.isNotEmpty || htmlText.isNotEmpty) {
          chapters.add(
            BookChapter(
              title: chapterTitle,
              html: htmlText,
              text: BookHtml.toPlainText(htmlText),
            ),
          );
        }
      }
    }
    if (chapters.isEmpty) {
      throw const BookFormatException(
        'В FB2 не найдено глав (секций с содержимым).',
      );
    }

    return BookDocument(
      title: title.trim(),
      authors: authors,
      language: language,
      chapters: chapters,
      sourceFormat: 'fb2',
    );
  }

  static BookChapter? _sectionChapter(XmlElement section) {
    final title = _titleText(_firstChild(section, 'title'));
    final html = StringBuffer();
    for (final child in section.children) {
      if (child is XmlElement) {
        final local = child.name.local.toLowerCase();
        if (local == 'title') continue;
        if (local == 'section') {
          _renderNestedSection(child, html, headingLevel: 3);
        } else {
          _renderFb2Block(child, html);
        }
      }
    }
    final htmlText = html.toString().trim();
    if (title.isEmpty && htmlText.isEmpty) return null;
    return BookChapter(
      title: title,
      html: htmlText,
      text: BookHtml.toPlainText(htmlText),
    );
  }

  static void _renderNestedSection(
    XmlElement section,
    StringBuffer out, {
    required int headingLevel,
  }) {
    final title = _titleText(_firstChild(section, 'title'));
    if (title.isNotEmpty) {
      final level = headingLevel.clamp(3, 6);
      out.write('<h$level>${_escapeHtml(title)}</h$level>');
    }
    for (final child in section.children) {
      if (child is XmlElement) {
        final local = child.name.local.toLowerCase();
        if (local == 'title') continue;
        if (local == 'section') {
          _renderNestedSection(child, out, headingLevel: headingLevel + 1);
        } else {
          _renderFb2Block(child, out);
        }
      }
    }
  }

  static void _renderFb2Blocks(XmlElement parent, StringBuffer out) {
    for (final node in parent.children) {
      if (node is XmlElement) {
        final local = node.name.local.toLowerCase();
        if (local == 'title') continue;
        if (local == 'section') {
          _renderNestedSection(node, out, headingLevel: 3);
        } else {
          _renderFb2Block(node, out);
        }
      } else if (node is XmlText) {
        final value = node.value.trim();
        if (value.isNotEmpty) {
          out.write('<p>${_escapeHtml(value)}</p>');
        }
      }
    }
  }

  static void _renderFb2Block(XmlElement element, StringBuffer out) {
    final local = element.name.local.toLowerCase();
    switch (local) {
      case 'p':
        final content = _renderInlineChildren(element);
        if (content.trim().isNotEmpty) out.write('<p>$content</p>');
      case 'subtitle':
        final content = _renderInlineChildren(element);
        if (content.trim().isNotEmpty) out.write('<h4>$content</h4>');
      case 'empty-line':
        return;
      case 'epigraph':
      case 'cite':
        final inner = StringBuffer();
        _renderFb2Blocks(element, inner);
        if (inner.isNotEmpty) out.write('<blockquote>$inner</blockquote>');
      case 'poem':
        _renderPoem(element, out);
      case 'stanza':
        _renderStanza(element, out);
      case 'text-author':
        final content = _renderInlineChildren(element);
        if (content.trim().isNotEmpty) {
          out.write('<p><em>$content</em></p>');
        }
      case 'image':
        final img = _imageTag(element);
        if (img.isNotEmpty) out.write('<p>$img</p>');
      case 'a':
      case 'emphasis':
      case 'strong':
      case 'strikethrough':
      case 'code':
      case 'sub':
      case 'sup':
      case 'style':
        final content = _renderInlineNode(element);
        if (content.trim().isNotEmpty) out.write('<p>$content</p>');
      case 'table':
        _renderTable(element, out);
      case 'title':
        return;
      case 'annotation':
        final inner = StringBuffer();
        _renderFb2Blocks(element, inner);
        if (inner.isNotEmpty) out.write(inner.toString());
      default:
        final hasBlockChildren = element.children.whereType<XmlElement>().any(
          (child) => _blockNames.contains(child.name.local.toLowerCase()),
        );
        if (hasBlockChildren) {
          _renderFb2Blocks(element, out);
        } else {
          final content = _renderInlineChildren(element);
          if (content.trim().isNotEmpty) out.write('<p>$content</p>');
        }
    }
  }

  static void _renderPoem(XmlElement poem, StringBuffer out) {
    for (final child in poem.children) {
      if (child is XmlElement) {
        final local = child.name.local.toLowerCase();
        if (local == 'title') {
          final title = _titleText(child);
          if (title.isNotEmpty) out.write('<h4>${_escapeHtml(title)}</h4>');
        } else if (local == 'epigraph') {
          _renderFb2Block(child, out);
        } else if (local == 'stanza') {
          _renderStanza(child, out);
        } else if (local == 'text-author') {
          _renderFb2Block(child, out);
        } else if (local == 'date') {
          final content = _renderInlineChildren(child);
          if (content.trim().isNotEmpty) out.write('<p>$content</p>');
        }
      }
    }
  }

  static void _renderStanza(XmlElement stanza, StringBuffer out) {
    final lines = <String>[];
    for (final child in stanza.children) {
      if (child is XmlElement) {
        final local = child.name.local.toLowerCase();
        if (local == 'v') {
          final content = _renderInlineChildren(child).trim();
          if (content.isNotEmpty) lines.add(content);
        } else if (local == 'title') {
          final title = _titleText(child);
          if (title.isNotEmpty) out.write('<h4>${_escapeHtml(title)}</h4>');
        } else if (local == 'text-author') {
          _renderFb2Block(child, out);
        }
      }
    }
    if (lines.isNotEmpty) {
      out.write('<p>${lines.join('<br>')}</p>');
    }
  }

  static void _renderTable(XmlElement table, StringBuffer out) {
    for (final row in _elements(table, 'tr')) {
      final cells = <String>[];
      for (final cell in row.children.whereType<XmlElement>()) {
        final local = cell.name.local.toLowerCase();
        if (local == 'td' || local == 'th') {
          final content = _renderInlineChildren(cell)
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          cells.add(content);
        }
      }
      if (cells.any((cell) => cell.isNotEmpty)) {
        out.write('<p>${_escapeHtml(cells.join(' | '))}</p>');
      }
    }
  }

  static String _imageTag(XmlElement element) {
    final href = _attributeLocal(element, 'href') ?? '';
    final altAttribute = _attributeLocal(element, 'alt')?.trim();
    final titleAttribute = _attributeLocal(element, 'title')?.trim();
    final alt = (altAttribute != null && altAttribute.isNotEmpty)
        ? altAttribute
        : (titleAttribute != null && titleAttribute.isNotEmpty)
        ? titleAttribute
        : href.replaceFirst('#', '');
    if (href.isEmpty && alt.isEmpty) return '';
    return '<img src="${_escapeHtml(href)}" alt="${_escapeHtml(alt)}">';
  }

  static String _renderInlineChildren(XmlNode node) {
    final buffer = StringBuffer();
    for (final child in node.children) {
      buffer.write(_renderInlineNode(child));
    }
    return buffer.toString();
  }

  static String _renderInlineNode(XmlNode node) {
    if (node is XmlText) return _escapeHtml(node.value);
    if (node is! XmlElement) return '';
    final local = node.name.local.toLowerCase();
    final inner = _renderInlineChildren(node);
    switch (local) {
      case 'emphasis':
        return '<em>$inner</em>';
      case 'strong':
        return '<strong>$inner</strong>';
      case 'strikethrough':
        return '<s>$inner</s>';
      case 'code':
        return '<code>$inner</code>';
      case 'sub':
        return '<sub>$inner</sub>';
      case 'sup':
        return '<sup>$inner</sup>';
      case 'a':
        final href = _attributeLocal(node, 'href') ?? '';
        if (href.isEmpty) return inner;
        return '<a href="${_escapeHtml(href)}">$inner</a>';
      case 'image':
        return _imageTag(node);
      case 'style':
        return inner;
      default:
        return inner;
    }
  }

  static String _authorName(XmlElement author) {
    final first = _childNormalizedText(author, 'first-name');
    final middle = _childNormalizedText(author, 'middle-name');
    final last = _childNormalizedText(author, 'last-name');
    final nickname = _childNormalizedText(author, 'nickname');
    final parts = <String>[?first, ?middle, ?last];
    final full = parts.join(' ').trim();
    if (full.isNotEmpty) return full;
    return nickname ?? '';
  }

  static String _titleText(XmlElement? titleElement) {
    if (titleElement == null) return '';
    final paragraphs = _children(titleElement, 'p').toList(growable: false);
    if (paragraphs.isEmpty) {
      return titleElement.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    return paragraphs
        .map((p) => p.innerText.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((text) => text.isNotEmpty)
        .join(' ');
  }

  static String? _childNormalizedText(XmlElement parent, String localName) {
    final child = _firstChild(parent, localName);
    if (child == null) return null;
    final text = child.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.isEmpty ? null : text;
  }
}

const Set<String> _blockNames = <String>{
  'p',
  'subtitle',
  'empty-line',
  'epigraph',
  'cite',
  'poem',
  'stanza',
  'text-author',
  'image',
  'table',
  'section',
  'annotation',
};

XmlElement? _firstChild(XmlElement parent, String localName) {
  for (final child in parent.children) {
    if (child is XmlElement && child.name.local == localName) return child;
  }
  return null;
}

Iterable<XmlElement> _children(XmlElement parent, String localName) {
  return parent.children.whereType<XmlElement>().where(
    (child) => child.name.local == localName,
  );
}

Iterable<XmlElement> _elements(XmlElement root, String localName) {
  return root.descendants.whereType<XmlElement>().where(
    (element) => element.name.local == localName,
  );
}

String? _attributeLocal(XmlElement element, String localName) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == localName) return attribute.value;
  }
  return null;
}

String _escapeHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
