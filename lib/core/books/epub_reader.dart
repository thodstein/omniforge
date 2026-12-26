import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'book_document.dart';

/// Чтение EPUB (ZIP + `META-INF/container.xml` + OPF).
///
/// Поддерживает метаданные `dc:title`/`dc:creator`/`dc:language`, порядок глав
/// из `spine`, оглавление EPUB 3 (`nav`) и EPUB 2 (`NCX`), изображения/обложку
/// как [BookAsset]. Сеть не используется; ошибки формата/отсутствующие файлы
/// приводят к [BookFormatException].
abstract final class EpubReader {
  static Future<BookDocument> read(File file) async {
    if (!await file.exists()) {
      throw BookFormatException('Файл EPUB не найден: ${file.path}');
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
        'Не удалось прочитать EPUB${sourceName == null ? '' : ' «$sourceName»'}: $error',
        cause: error,
      );
    }
  }

  static BookDocument _parse(Uint8List bytes, {String? sourceName}) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } on Object catch (error) {
      throw BookFormatException(
        'Не удалось открыть EPUB${sourceName == null ? '' : ' «$sourceName»'}: '
        'повреждённый или неподдерживаемый ZIP-архив.',
        cause: error,
      );
    }
    final files = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (file.isDirectory) continue;
      files[_normalizeZipPath(file.name)] = file;
    }

    Uint8List readEntry(String path, {String? description}) {
      final entry = files[path];
      if (entry == null) {
        throw BookFormatException(
          'В EPUB отсутствует ${description ?? 'файл'}: $path',
        );
      }
      final data = entry.readBytes();
      if (data == null) {
        throw BookFormatException('Не удалось прочитать файл EPUB: $path');
      }
      return data;
    }

    String readTextEntry(String path, {String? description}) =>
        _decodeTextBytes(readEntry(path, description: description));

    if (!files.containsKey('META-INF/container.xml')) {
      throw const BookFormatException(
        'В EPUB отсутствует META-INF/container.xml.',
      );
    }
    final containerDoc = _parseXml(
      readTextEntry('META-INF/container.xml'),
      'META-INF/container.xml',
    );
    final rootfile = _firstDescendantByLocal(
      containerDoc.rootElement,
      'rootfile',
    );
    final fullPath = rootfile == null
        ? null
        : _attribute(rootfile, 'full-path');
    if (fullPath == null || fullPath.trim().isEmpty) {
      throw const BookFormatException(
        'В META-INF/container.xml не указан путь к OPF-документу.',
      );
    }
    final opfPath = _normalizeZipPath(_decodeHref(fullPath.trim()));
    if (!files.containsKey(opfPath)) {
      throw BookFormatException('В EPUB отсутствует OPF-документ: $opfPath');
    }
    final opfDoc = _parseXml(readTextEntry(opfPath), opfPath);
    final package = opfDoc.rootElement;
    final baseDir = _dirOf(opfPath);

    final metadata = _firstElementByLocal(package, 'metadata');
    final title = _childText(metadata, 'title') ?? '';
    final authors = <String>[];
    if (metadata != null) {
      for (final element in _childrenByLocal(metadata, 'creator')) {
        final name = element.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (name.isNotEmpty && !authors.contains(name)) authors.add(name);
      }
    }
    final language = _childText(metadata, 'language');

    final manifest = _firstElementByLocal(package, 'manifest');
    final itemsById = <String, _ManifestEntry>{};
    final items = <_ManifestEntry>[];
    if (manifest != null) {
      for (final element in _childrenByLocal(manifest, 'item')) {
        final id = (_attribute(element, 'id') ?? '').trim();
        final href = (_attribute(element, 'href') ?? '').trim();
        if (href.isEmpty) continue;
        final entry = _ManifestEntry(
          id: id,
          path: _resolveReference(baseDir, href),
          mediaType: (_attribute(element, 'media-type') ?? '').trim(),
          properties: (_attribute(element, 'properties') ?? '').trim(),
        );
        items.add(entry);
        if (id.isNotEmpty) itemsById[id] = entry;
      }
    }

    final spine = _firstElementByLocal(package, 'spine');
    final itemRefs = spine == null
        ? const <XmlElement>[]
        : _childrenByLocal(spine, 'itemref').toList(growable: false);
    if (itemRefs.isEmpty) {
      throw const BookFormatException(
        'В OPF-документе EPUB отсутствует spine (список глав).',
      );
    }

    final tocLabels = <String, String>{};
    final navEntry = items.cast<_ManifestEntry?>().firstWhere(
      (entry) =>
          entry != null &&
          entry.properties
              .split(RegExp(r'\s+'))
              .any((token) => token.toLowerCase() == 'nav'),
      orElse: () => null,
    );
    if (navEntry != null && files.containsKey(navEntry.path)) {
      tocLabels.addAll(
        _parseNav(readTextEntry(navEntry.path), _dirOf(navEntry.path)),
      );
    }
    final ncxEntry = _findNcxEntry(items, itemsById, spine);
    if (ncxEntry != null && files.containsKey(ncxEntry.path)) {
      for (final entry in _parseNcx(
        readTextEntry(ncxEntry.path),
        _dirOf(ncxEntry.path),
      ).entries) {
        tocLabels.putIfAbsent(entry.key, () => entry.value);
      }
    }

    final chapters = <BookChapter>[];
    for (final itemRef in itemRefs) {
      final idref = (_attribute(itemRef, 'idref') ?? '').trim();
      final item = itemsById[idref];
      if (item == null) {
        throw BookFormatException(
          'В spine EPUB указан отсутствующий элемент манифеста: $idref',
        );
      }
      final xhtml = readTextEntry(item.path, description: 'файл главы');
      final bodyMatch = RegExp(
        r'<body\b[^>]*>(.*)</body\s*>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(xhtml);
      final bodyHtml = (bodyMatch?.group(1) ?? xhtml).trim();
      final chapterTitle =
          tocLabels[item.path] ??
          _extractChapterTitle(xhtml) ??
          _extractHtmlTitle(xhtml) ??
          '';
      chapters.add(
        BookChapter(
          title: chapterTitle,
          html: bodyHtml,
          text: BookHtml.toPlainText(bodyHtml),
        ),
      );
    }

    final assets = <BookAsset>[];
    String? coverPath;
    final coverId = _coverMetaId(metadata);
    for (final item in items) {
      final mediaType = item.mediaType.toLowerCase();
      if (mediaType.startsWith('image/')) {
        if (!files.containsKey(item.path)) {
          throw BookFormatException(
            'В EPUB отсутствует файл изображения: ${item.path}',
          );
        }
        assets.add(
          BookAsset(
            path: item.path,
            bytes: readEntry(item.path, description: 'файл изображения'),
            mediaType: item.mediaType,
          ),
        );
      }
    }
    for (final item in items) {
      final tokens = item.properties
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((token) => token.isNotEmpty)
          .toSet();
      if (tokens.contains('cover-image')) {
        coverPath = item.path;
        break;
      }
    }
    if (coverPath == null && coverId != null && coverId.isNotEmpty) {
      coverPath = itemsById[coverId]?.path;
    }
    if (coverPath == null) {
      final guide = _firstElementByLocal(package, 'guide');
      if (guide != null) {
        for (final reference in _childrenByLocal(guide, 'reference')) {
          final type = (_attribute(reference, 'type') ?? '').toLowerCase();
          final href = _attribute(reference, 'href');
          if (type.contains('cover') &&
              href != null &&
              href.trim().isNotEmpty) {
            final resolved = _resolveReference(baseDir, href);
            if (assets.any((asset) => asset.path == resolved)) {
              coverPath = resolved;
              break;
            }
          }
        }
      }
    }

    return BookDocument(
      title: title,
      authors: authors,
      language: language,
      chapters: chapters,
      assets: assets,
      coverAssetPath: coverPath,
      sourceFormat: 'epub',
    );
  }

  static String? _coverMetaId(XmlElement? metadata) {
    if (metadata == null) return null;
    for (final meta in _childrenByLocal(metadata, 'meta')) {
      final name = (_attribute(meta, 'name') ?? '').toLowerCase();
      if (name == 'cover') {
        final content = (_attribute(meta, 'content') ?? '').trim();
        if (content.isNotEmpty) return content;
      }
    }
    return null;
  }

  static _ManifestEntry? _findNcxEntry(
    List<_ManifestEntry> items,
    Map<String, _ManifestEntry> itemsById,
    XmlElement? spine,
  ) {
    final tocId = spine == null
        ? null
        : (_attribute(spine, 'toc') ?? '').trim();
    if (tocId != null && tocId.isNotEmpty && itemsById.containsKey(tocId)) {
      final entry = itemsById[tocId];
      if (entry != null) return entry;
    }
    for (final item in items) {
      if (item.mediaType.toLowerCase() == 'application/x-dtbncx+xml' ||
          item.path.toLowerCase().endsWith('.ncx')) {
        return item;
      }
    }
    return null;
  }

  static Map<String, String> _parseNcx(String source, String ncxDir) {
    final labels = <String, String>{};
    final XmlDocument document;
    try {
      document = XmlDocument.parse(source);
    } on Object {
      return labels;
    }
    for (final navPoint in _elementsByLocal(document.rootElement, 'navPoint')) {
      final navLabel = _firstElementByLocal(navPoint, 'navLabel');
      final textElement = navLabel == null
          ? null
          : _firstElementByLocal(navLabel, 'text');
      final label = textElement?.innerText
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final content = _firstElementByLocal(navPoint, 'content');
      final src = content == null ? null : _attribute(content, 'src');
      if (label == null || label.isEmpty || src == null || src.trim().isEmpty) {
        continue;
      }
      final resolved = _resolveReference(ncxDir, src);
      if (resolved.isNotEmpty) labels.putIfAbsent(resolved, () => label);
    }
    return labels;
  }

  static Map<String, String> _parseNav(String source, String navDir) {
    final labels = <String, String>{};
    var parsed = false;
    try {
      final document = XmlDocument.parse(source);
      final root = document.rootElement;
      final navs = _elementsByLocal(root, 'nav').toList(growable: false);
      Iterable<XmlElement> targets = navs;
      if (navs.isNotEmpty) {
        final toc = navs
            .where((nav) {
              final type = (_attribute(nav, 'type') ?? '').toLowerCase();
              return type.split(RegExp(r'\s+')).contains('toc');
            })
            .toList(growable: false);
        if (toc.isNotEmpty) targets = toc;
      }
      for (final nav in targets) {
        for (final anchor in _elementsByLocal(nav, 'a')) {
          final href = _attribute(anchor, 'href');
          if (href == null || href.trim().isEmpty) continue;
          final label = anchor.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (label.isEmpty) continue;
          final resolved = _resolveReference(navDir, href);
          if (resolved.isNotEmpty) labels.putIfAbsent(resolved, () => label);
        }
      }
      parsed = true;
    } on Object {
      parsed = false;
    }
    if (parsed && labels.isNotEmpty) return labels;
    final anchorPattern = RegExp(
      r'''<a\b[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a\s*>''',
      caseSensitive: false,
      dotAll: true,
    );
    for (final match in anchorPattern.allMatches(source)) {
      final href = match.group(1)!.trim();
      final label = _plainFromMarkup(match.group(2)!);
      if (href.isEmpty || label.isEmpty) continue;
      final resolved = _resolveReference(navDir, href);
      if (resolved.isNotEmpty) labels.putIfAbsent(resolved, () => label);
    }
    return labels;
  }

  static String? _extractChapterTitle(String xhtml) {
    final bodyMatch = RegExp(
      r'<body\b[^>]*>(.*)</body\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(xhtml);
    final body = bodyMatch?.group(1) ?? xhtml;
    final heading = RegExp(
      r'<h[1-6]\b[^>]*>(.*?)</h[1-6]\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(body);
    if (heading == null) return null;
    final title = _plainFromMarkup(heading.group(1)!);
    return title.isEmpty ? null : title;
  }

  static String? _extractHtmlTitle(String xhtml) {
    final match = RegExp(
      r'<title\b[^>]*>(.*?)</title\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(xhtml);
    if (match == null) return null;
    final title = _plainFromMarkup(match.group(1)!);
    return title.isEmpty ? null : title;
  }

  static String _plainFromMarkup(String markup) {
    final withoutTags = markup.replaceAll(RegExp(r'<[^>]+>'), ' ');
    return BookHtml.decodeEntities(withoutTags)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static XmlDocument _parseXml(String source, String label) {
    try {
      return XmlDocument.parse(source);
    } on Object catch (error) {
      throw BookFormatException(
        'Не удалось разобрать XML «$label» в EPUB.',
        cause: error,
      );
    }
  }

  static String? _childText(XmlElement? parent, String localName) {
    if (parent == null) return null;
    final element = _firstElementByLocal(parent, localName);
    if (element == null) return null;
    final text = element.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.isEmpty ? null : text;
  }

  static String _dirOf(String zipPath) {
    final dir = p.posix.dirname(zipPath);
    return dir == '.' ? '' : dir;
  }

  static String _normalizeZipPath(String rawPath) {
    var value = rawPath.replaceAll('\\', '/').trim();
    while (value.startsWith('./')) {
      value = value.substring(2);
    }
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    final parts = <String>[];
    for (final segment in value.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(segment);
    }
    return parts.join('/');
  }

  static String _decodeHref(String value) {
    try {
      return Uri.decodeComponent(value);
    } on ArgumentError {
      return value;
    }
  }

  static String _resolveReference(String baseDir, String href) {
    var value = href.trim();
    final hash = value.indexOf('#');
    if (hash >= 0) value = value.substring(0, hash);
    final query = value.indexOf('?');
    if (query >= 0) value = value.substring(0, query);
    value = _decodeHref(value);
    if (value.isEmpty) return '';
    final raw = value.startsWith('/')
        ? value
        : (baseDir.isEmpty ? value : '$baseDir/$value');
    return _normalizeZipPath(raw);
  }

  static String _decodeTextBytes(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(bytes, start: 2, littleEndian: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(bytes, start: 2, littleEndian: false);
    }
    final start =
        bytes.length >= 3 &&
            bytes[0] == 0xEF &&
            bytes[1] == 0xBB &&
            bytes[2] == 0xBF
        ? 3
        : 0;
    return utf8.decode(bytes.sublist(start), allowMalformed: true);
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
}

class _ManifestEntry {
  const _ManifestEntry({
    required this.id,
    required this.path,
    required this.mediaType,
    required this.properties,
  });

  final String id;
  final String path;
  final String mediaType;
  final String properties;
}

String? _attribute(XmlElement element, String name) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == name || attribute.name.qualified == name) {
      return attribute.value;
    }
  }
  return null;
}

Iterable<XmlElement> _childrenByLocal(XmlElement parent, String localName) {
  return parent.children.whereType<XmlElement>().where(
    (element) => element.name.local == localName,
  );
}

XmlElement? _firstElementByLocal(XmlElement parent, String localName) {
  for (final child in parent.children) {
    if (child is XmlElement && child.name.local == localName) return child;
  }
  return null;
}

XmlElement? _firstDescendantByLocal(XmlElement parent, String localName) {
  for (final element in parent.descendants.whereType<XmlElement>()) {
    if (element.name.local == localName) return element;
  }
  return null;
}

Iterable<XmlElement> _elementsByLocal(XmlElement root, String localName) {
  return root.descendants.whereType<XmlElement>().where(
    (element) => element.name.local == localName,
  );
}
