import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../archive/zip_preflight.dart';
import '../books/book_document.dart';
import '../books/fb2_reader.dart';
import '../books/mobi_reader.dart';

/// Ошибка извлечения изображений-страниц из книги (понятное сообщение).
class BookImageException implements Exception {
  const BookImageException(this.message, {this.cause});

  /// Русское сообщение для пользователя.
  final String message;

  /// Исходная ошибка (ZIP, XML, ридер книги), если есть.
  final Object? cause;

  @override
  String toString() => message;
}

/// Извлечённая страница-изображение книги для OCR.
class BookPageImage {
  const BookPageImage({
    required this.bookName,
    required this.pageIndex,
    required this.bytes,
    required this.extension,
  });

  /// Имя файла книги без пути.
  final String bookName;

  /// Порядковый номер изображения в книге (с нуля, в порядке spine/страниц).
  final int pageIndex;

  /// Байты изображения.
  final Uint8List bytes;

  /// Расширение без точки: `jpg`, `png`, `webp`, `bmp`, `gif`, `tiff`.
  final String extension;
}

/// Извлечение упорядоченных изображений-страниц из электронных книг:
/// CBZ/ZIP, EPUB (spine), FB2 (`<binary>`), MOBI/AZW3 (ресурсы) и XPS.
///
/// Безопасность и лимиты:
/// * ZIP-контейнеры читаются через [inspectZipBytes] + [readZipEntryLimited]
///   (запрет symlink, ZIP64, шифрования, ZIP-bomb по числу записей и размеру);
/// * не более [maxImages] изображений и [maxTotalBytes] суммарного размера на
///   книгу; превышение — понятная ошибка [BookImageException], без усечения.
abstract final class BookImageExtractor {
  /// Максимум изображений на одну книгу.
  static const int maxImages = 500;

  /// Максимум суммарного размера изображений книги — 200 МБ.
  static const int maxTotalBytes = 200 * 1024 * 1024;

  /// Максимум размера файла книги — 256 МБ.
  static const int maxBookFileBytes = 256 * 1024 * 1024;

  static const int _maxZipEntries = 8192;
  static const int _maxTextEntryBytes = 16 * 1024 * 1024;

  static const Set<String> _rasterExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'bmp',
    'gif',
    'tif',
    'tiff',
  };

  static const Map<String, String> _mediaTypeExtensions = <String, String>{
    'image/jpeg': 'jpg',
    'image/jpg': 'jpg',
    'image/png': 'png',
    'image/gif': 'gif',
    'image/webp': 'webp',
    'image/bmp': 'bmp',
    'image/tiff': 'tiff',
    'image/tif': 'tiff',
  };

  /// Поддерживаемые расширения книг (без точки, в нижнем регистре).
  static const Set<String> supportedExtensions = <String>{
    'cbz',
    'zip',
    'epub',
    'fb2',
    'mobi',
    'azw3',
    'azw',
    'prc',
    'xps',
    'oxps',
  };

  /// Проверяет, поддерживается ли расширение книги (с точкой или без).
  static bool isSupportedExtension(String extension) {
    final normalized = extension.trim().replaceFirst('.', '').toLowerCase();
    return supportedExtensions.contains(normalized);
  }

  /// Извлекает изображения-страницы из файла книги.
  static Future<List<BookPageImage>> extract(File file) async {
    final FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException catch (error) {
      throw BookImageException(
        'Не удалось проверить файл книги «${file.path}»: ${error.message}',
        cause: error,
      );
    }
    if (stat.type == FileSystemEntityType.notFound) {
      throw BookImageException('Файл книги не найден: ${file.path}');
    }
    if (stat.type != FileSystemEntityType.file) {
      throw BookImageException(
        'Ожидается файл книги, а не каталог: ${file.path}',
      );
    }
    final extension = p
        .extension(file.path)
        .replaceFirst('.', '')
        .toLowerCase();
    if (!supportedExtensions.contains(extension)) {
      throw BookImageException(
        'Формат книги '
        '«${extension.isEmpty ? 'без расширения' : '.$extension'}» '
        'не поддерживается (ожидается: cbz, epub, fb2, mobi, azw3, xps).',
      );
    }
    if (stat.size <= 0) {
      throw BookImageException('Файл книги пуст: ${file.path}');
    }
    if (stat.size > maxBookFileBytes) {
      throw BookImageException(
        'Файл книги «${file.path}» превышает лимит 256 МБ.',
      );
    }
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw BookImageException(
        'Не удалось прочитать файл книги «${file.path}»: ${error.message}',
        cause: error,
      );
    }
    return extractBytes(
      bytes,
      bookName: p.basename(file.path),
      extension: extension,
    );
  }

  /// Извлекает изображения-страницы из байтов книги с известным расширением.
  static Future<List<BookPageImage>> extractBytes(
    Uint8List bytes, {
    required String bookName,
    required String extension,
  }) async {
    if (bytes.isEmpty) {
      throw BookImageException('Файл книги «$bookName» пуст.');
    }
    final ext = extension.trim().replaceFirst('.', '').toLowerCase();
    return switch (ext) {
      'cbz' || 'zip' => _extractZipImages(bytes, bookName),
      'epub' => _extractEpub(bytes, bookName),
      'fb2' => _extractFb2(bytes, bookName),
      'mobi' || 'azw3' || 'azw' || 'prc' => _extractMobi(bytes, bookName),
      'xps' || 'oxps' => _extractXps(bytes, bookName),
      _ => throw BookImageException(
        'Формат книги '
        '«${ext.isEmpty ? 'без расширения' : '.$ext'}» '
        'не поддерживается (ожидается: cbz, epub, fb2, mobi, azw3, xps).',
      ),
    };
  }

  /* ------------------------------------------------------------- CBZ / ZIP */

  static Future<List<BookPageImage>> _extractZipImages(
    Uint8List bytes,
    String bookName,
  ) async {
    final zip = _ZipBook.open(bytes, bookName, formatLabel: 'CBZ');
    final paths = _sortedImageEntries(zip);
    if (paths.isEmpty) {
      throw BookImageException(
        'В архиве CBZ «$bookName» не найдено изображений.',
      );
    }
    return _collectZipImages(zip, bookName, paths, formatLabel: 'CBZ');
  }

  /* ------------------------------------------------------------------ EPUB */

  static Future<List<BookPageImage>> _extractEpub(
    Uint8List bytes,
    String bookName,
  ) async {
    final zip = _ZipBook.open(bytes, bookName, formatLabel: 'EPUB');
    final ordered = await _epubSpineImagePaths(zip);
    final paths = ordered ?? _sortedImageEntries(zip);
    if (paths.isEmpty) {
      throw BookImageException(
        'В книге EPUB «$bookName» не найдено изображений.',
      );
    }
    return _collectZipImages(zip, bookName, paths, formatLabel: 'EPUB');
  }

  static Future<List<String>?> _epubSpineImagePaths(_ZipBook zip) async {
    final containerText = await zip.readTextOrNull('META-INF/container.xml');
    if (containerText == null) return null;
    final container = _tryParseXml(containerText);
    if (container == null) return null;
    final rootfile = _firstDescendant(container.rootElement, 'rootfile');
    final fullPath = rootfile == null ? null : _xmlAttr(rootfile, 'full-path');
    if (fullPath == null || fullPath.trim().isEmpty) return null;
    final opfPath = _resolveZipReference('', fullPath);
    if (opfPath.isEmpty) return null;
    final opfText = await zip.readTextOrNull(opfPath);
    if (opfText == null) return null;
    final opf = _tryParseXml(opfText);
    if (opf == null) return null;
    final package = opf.rootElement;
    final manifest = _firstChild(package, 'manifest');
    if (manifest == null) return null;
    final items = <String, ({String path, String mediaType})>{};
    for (final element in _children(manifest, 'item')) {
      final id = (_xmlAttr(element, 'id') ?? '').trim();
      final href = (_xmlAttr(element, 'href') ?? '').trim();
      if (id.isEmpty || href.isEmpty) continue;
      items[id] = (
        path: _resolveZipReference(_dirOf(opfPath), href),
        mediaType: (_xmlAttr(element, 'media-type') ?? '').trim(),
      );
    }
    final spine = _firstChild(package, 'spine');
    if (spine == null) return null;
    final ordered = <String>[];
    final seen = <String>{};
    void addPath(String path) {
      if (path.isEmpty) return;
      final entry = zip.entry(path);
      if (entry == null) return;
      final actual = _normalizeZipPath(entry.name);
      if (_imageExtensionFor(actual) == null) return;
      if (seen.add(actual)) ordered.add(actual);
    }

    for (final itemRef in _children(spine, 'itemref')) {
      final idref = (_xmlAttr(itemRef, 'idref') ?? '').trim();
      final item = items[idref];
      if (item == null) continue;
      final mediaType = item.mediaType.toLowerCase();
      if (mediaType.startsWith('image/')) {
        addPath(item.path);
        continue;
      }
      final itemExt = p.posix.extension(item.path).toLowerCase();
      final isMarkup =
          itemExt == '.xhtml' ||
          itemExt == '.html' ||
          itemExt == '.htm' ||
          mediaType == 'application/xhtml+xml' ||
          mediaType == 'text/html';
      if (!isMarkup) continue;
      final text = await zip.readTextOrNull(item.path);
      if (text == null) continue;
      final baseDir = _dirOf(item.path);
      for (final reference in _markupImageRefs(text)) {
        addPath(_resolveZipReference(baseDir, reference));
      }
    }
    return ordered.isEmpty ? null : ordered;
  }

  static Iterable<String> _markupImageRefs(String markup) sync* {
    final tagPattern = RegExp(r'<(?:img|image)\b[^>]*>', caseSensitive: false);
    final attrPattern = RegExp(
      r'''(?:xlink:href|href|src)\s*=\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    );
    for (final tag in tagPattern.allMatches(markup)) {
      final attr = attrPattern.firstMatch(tag.group(0)!);
      final reference = attr?.group(1) ?? attr?.group(2);
      if (reference != null && reference.trim().isNotEmpty) {
        yield reference;
      }
    }
  }

  /* ------------------------------------------------------------------- FB2 */

  static List<BookPageImage> _extractFb2(Uint8List bytes, String bookName) {
    final String text;
    try {
      text = Fb2Reader.decodeXmlBytes(bytes);
    } on BookFormatException catch (error) {
      throw BookImageException(error.message, cause: error);
    } on Object catch (error) {
      throw BookImageException(
        'Не удалось прочитать FB2 «$bookName»: $error',
        cause: error,
      );
    }
    final document = _tryParseXml(text);
    if (document == null) {
      throw BookImageException('Не удалось разобрать FB2 «$bookName» как XML.');
    }
    final root = document.rootElement;
    if (root.name.local.toLowerCase() != 'fictionbook') {
      throw BookImageException('Файл «$bookName» не является книгой FB2.');
    }
    final collector = _ImageCollector(bookName);
    for (final element in root.descendants.whereType<XmlElement>()) {
      if (element.name.local.toLowerCase() != 'binary') continue;
      final id = (_xmlAttr(element, 'id') ?? '').trim();
      final mediaTypeRaw = (_xmlAttr(element, 'content-type') ?? '')
          .trim()
          .toLowerCase();
      final mediaType = mediaTypeRaw.split(';').first.trim();
      final cleaned = element.innerText.replaceAll(RegExp(r'\s+'), '');
      if (cleaned.isEmpty) continue;
      String? extFromType = _mediaTypeExtensions[mediaType];
      if (extFromType == null &&
          mediaType.isNotEmpty &&
          mediaType != 'application/octet-stream' &&
          mediaType != 'binary/octet-stream') {
        // Не изображение (шрифт, звук, SVG и т. п.) — пропускаем.
        continue;
      }
      final approximateBytes = (cleaned.length * 3) ~/ 4;
      if (approximateBytes > collector.remainingBytes + 8) {
        throw BookImageException(
          'Суммарный размер изображений книги «$bookName» превышает лимит '
          '${maxTotalBytes ~/ (1024 * 1024)} МБ.',
        );
      }
      final Uint8List data;
      try {
        data = base64Decode(cleaned);
      } on FormatException catch (error) {
        throw BookImageException(
          'Не удалось декодировать изображение '
          '«${id.isEmpty ? 'без id' : id}» из FB2 «$bookName»: '
          'повреждённый base64.',
          cause: error,
        );
      }
      if (data.isEmpty) continue;
      extFromType ??= _extensionForMagic(data);
      if (extFromType == null) continue;
      collector.add(data, extFromType);
    }
    return collector.finish(formatLabel: 'FB2');
  }

  /* ------------------------------------------------------------------ MOBI */

  static List<BookPageImage> _extractMobi(Uint8List bytes, String bookName) {
    final BookDocument book;
    try {
      book = MobiReader.readBytes(bytes, sourceName: bookName);
    } on BookFormatException catch (error) {
      throw BookImageException(error.message, cause: error);
    }
    final collector = _ImageCollector(bookName);
    for (final asset in book.assets) {
      final ext = _imageExtensionFor(asset.path);
      if (ext == null) continue;
      collector.add(asset.bytes, ext);
    }
    return collector.finish(formatLabel: 'MOBI/AZW3');
  }

  /* ------------------------------------------------------------------- XPS */

  static Future<List<BookPageImage>> _extractXps(
    Uint8List bytes,
    String bookName,
  ) async {
    final zip = _ZipBook.open(bytes, bookName, formatLabel: 'XPS');
    final ordered = await _xpsOrderedImagePaths(zip);
    final paths = ordered ?? _sortedImageEntries(zip);
    if (paths.isEmpty) {
      throw BookImageException(
        'В книге XPS «$bookName» не найдено изображений.',
      );
    }
    return _collectZipImages(zip, bookName, paths, formatLabel: 'XPS');
  }

  static Future<List<String>?> _xpsOrderedImagePaths(_ZipBook zip) async {
    final pagePaths = <String>[];
    final sequencePath = zip.entry('FixedDocumentSequence.fdseq') != null
        ? 'FixedDocumentSequence.fdseq'
        : zip.firstEntryNameEndingWith('.fdseq');
    if (sequencePath != null) {
      final sequenceText = await zip.readTextOrNull(sequencePath);
      final sequence = sequenceText == null ? null : _tryParseXml(sequenceText);
      if (sequence != null) {
        final sequenceDir = _dirOf(sequencePath);
        for (final element
            in sequence.rootElement.descendants.whereType<XmlElement>()) {
          final name = element.name.local.toLowerCase();
          if (name != 'documentreference' && name != 'fixeddocument') {
            continue;
          }
          final source = _xmlAttr(element, 'source');
          if (source == null || source.trim().isEmpty) continue;
          final docPath = _resolveZipReference(sequenceDir, source);
          if (docPath.isEmpty) continue;
          final docText = await zip.readTextOrNull(docPath);
          final docXml = docText == null ? null : _tryParseXml(docText);
          if (docXml == null) continue;
          final docDir = _dirOf(docPath);
          for (final pageContent in _elementsByLocalName(
            docXml.rootElement,
            'pagecontent',
          )) {
            final pageSource = _xmlAttr(pageContent, 'source');
            if (pageSource == null || pageSource.trim().isEmpty) continue;
            final pagePath = _resolveZipReference(docDir, pageSource);
            if (pagePath.isNotEmpty) pagePaths.add(pagePath);
          }
        }
      }
    }
    if (pagePaths.isEmpty) {
      pagePaths.addAll(zip.entryNamesEndingWith('.fpage'));
    }
    final ordered = <String>[];
    final seen = <String>{};
    for (final pagePath in pagePaths) {
      final pageEntry = zip.entry(pagePath);
      if (pageEntry == null) continue;
      final actualPage = _normalizeZipPath(pageEntry.name);
      final pageText = await zip.readTextOrNull(actualPage);
      if (pageText == null) continue;
      final pageXml = _tryParseXml(pageText);
      if (pageXml == null) continue;
      final pageDir = _dirOf(actualPage);
      for (final image in _elementsByLocalName(pageXml.rootElement, 'image')) {
        final source = _xmlAttr(image, 'source');
        if (source == null || source.trim().isEmpty) continue;
        final resolved = _resolveZipReference(pageDir, source);
        if (resolved.isEmpty) continue;
        final imageEntry = zip.entry(resolved);
        if (imageEntry == null) continue;
        final actualImage = _normalizeZipPath(imageEntry.name);
        if (_imageExtensionFor(actualImage) == null) continue;
        if (seen.add(actualImage)) ordered.add(actualImage);
      }
    }
    return ordered.isEmpty ? null : ordered;
  }

  /* ---------------------------------------------------------------- helpers */

  static List<String> _sortedImageEntries(_ZipBook zip) {
    final paths = <String>[];
    for (final name in zip.entries.keys) {
      if (_isJunkZipPath(name)) continue;
      if (_imageExtensionFor(name) == null) continue;
      paths.add(name);
    }
    paths.sort();
    return paths;
  }

  static Future<List<BookPageImage>> _collectZipImages(
    _ZipBook zip,
    String bookName,
    List<String> paths, {
    required String formatLabel,
  }) async {
    final collector = _ImageCollector(bookName);
    for (final path in paths) {
      final entry = zip.entry(path);
      if (entry == null) continue;
      collector.ensureSlot();
      final bytes = await zip.readImageEntry(entry, collector);
      final ext = _imageExtensionFor(entry.name);
      if (ext == null) continue;
      collector.add(bytes, ext);
    }
    return collector.finish(formatLabel: formatLabel);
  }

  static bool _isJunkZipPath(String path) {
    final segments = path.split('/');
    if (segments.any((segment) => segment == '__MACOSX')) return true;
    final name = segments.isEmpty ? path : segments.last;
    if (name.startsWith('._')) return true;
    if (name == '.DS_Store' || name == 'Thumbs.db') return true;
    return false;
  }

  static String? _imageExtensionFor(String path) {
    final ext = p.posix.extension(path).replaceFirst('.', '').toLowerCase();
    if (!_rasterExtensions.contains(ext)) return null;
    return switch (ext) {
      'jpeg' => 'jpg',
      'tif' => 'tiff',
      _ => ext,
    };
  }

  static String? _extensionForMagic(Uint8List data) {
    if (data.length >= 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47 &&
        data[4] == 0x0D &&
        data[5] == 0x0A &&
        data[6] == 0x1A &&
        data[7] == 0x0A) {
      return 'png';
    }
    if (data.length >= 3 &&
        data[0] == 0xFF &&
        data[1] == 0xD8 &&
        data[2] == 0xFF) {
      return 'jpg';
    }
    if (data.length >= 6 &&
        data[0] == 0x47 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x38 &&
        (data[4] == 0x37 || data[4] == 0x39) &&
        data[5] == 0x61) {
      return 'gif';
    }
    if (data.length >= 2 && data[0] == 0x42 && data[1] == 0x4D) {
      return 'bmp';
    }
    if (data.length >= 12 &&
        data[0] == 0x52 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x46 &&
        data[8] == 0x57 &&
        data[9] == 0x45 &&
        data[10] == 0x42 &&
        data[11] == 0x50) {
      return 'webp';
    }
    if (data.length >= 4 &&
        ((data[0] == 0x49 &&
                data[1] == 0x49 &&
                data[2] == 0x2A &&
                data[3] == 0x00) ||
            (data[0] == 0x4D &&
                data[1] == 0x4D &&
                data[2] == 0x00 &&
                data[3] == 0x2A))) {
      return 'tiff';
    }
    return null;
  }

  static String _normalizeZipPath(String raw) {
    var value = raw.replaceAll('\\', '/').trim();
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

  static String _resolveZipReference(String baseDir, String reference) {
    var value = reference.trim();
    if (value.isEmpty) return '';
    final hash = value.indexOf('#');
    if (hash >= 0) value = value.substring(0, hash);
    final query = value.indexOf('?');
    if (query >= 0) value = value.substring(0, query);
    if (value.isEmpty) return '';
    try {
      value = Uri.decodeComponent(value);
    } on ArgumentError {
      // Оставляем строку как есть — ссылка не URL-кодирована.
    }
    if (value.isEmpty) return '';
    final raw = value.startsWith('/')
        ? value
        : (baseDir.isEmpty ? value : '$baseDir/$value');
    return _normalizeZipPath(raw);
  }

  static String _dirOf(String zipPath) {
    final dir = p.posix.dirname(zipPath);
    return dir == '.' ? '' : dir;
  }

  static String _decodeTextBytes(Uint8List bytes) {
    var start = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      start = 3;
    }
    return utf8.decode(
      start == 0 ? bytes : Uint8List.sublistView(bytes, start),
      allowMalformed: true,
    );
  }

  static XmlDocument? _tryParseXml(String source) {
    try {
      return XmlDocument.parse(source);
    } on Object {
      return null;
    }
  }

  static String? _xmlAttr(XmlElement element, String name) {
    final lower = name.toLowerCase();
    for (final attribute in element.attributes) {
      final local = attribute.name.local.toLowerCase();
      final qualified = attribute.name.qualified.toLowerCase();
      if (local == lower || qualified == lower) return attribute.value;
    }
    return null;
  }

  static Iterable<XmlElement> _children(XmlElement parent, String localName) {
    final lower = localName.toLowerCase();
    return parent.children.whereType<XmlElement>().where(
      (element) => element.name.local.toLowerCase() == lower,
    );
  }

  static XmlElement? _firstChild(XmlElement parent, String localName) {
    for (final child in _children(parent, localName)) {
      return child;
    }
    return null;
  }

  static XmlElement? _firstDescendant(XmlElement parent, String localName) {
    final lower = localName.toLowerCase();
    for (final element in parent.descendants.whereType<XmlElement>()) {
      if (element.name.local.toLowerCase() == lower) return element;
    }
    return null;
  }

  static Iterable<XmlElement> _elementsByLocalName(
    XmlElement root,
    String localName,
  ) {
    final lower = localName.toLowerCase();
    return root.descendants.whereType<XmlElement>().where(
      (element) => element.name.local.toLowerCase() == lower,
    );
  }
}

/// Безопасное чтение ZIP-книги через [inspectZipBytes]/[readZipEntryLimited].
class _ZipBook {
  _ZipBook._(this.data, this.entries);

  final Uint8List data;
  final Map<String, ZipEntryInfo> entries;

  late final Map<String, ZipEntryInfo> _lowerCaseEntries =
      <String, ZipEntryInfo>{
        for (final entry in entries.entries)
          entry.key.toLowerCase(): entry.value,
      };

  static _ZipBook open(
    Uint8List data,
    String bookName, {
    required String formatLabel,
  }) {
    try {
      final result = inspectZipBytes(
        data,
        maxEntries: BookImageExtractor._maxZipEntries,
        maxTotalUncompressedBytes: BookImageExtractor.maxTotalBytes,
        rejectSymlinks: true,
      );
      final entries = <String, ZipEntryInfo>{};
      for (final entry in result.entries) {
        if (entry.isDirectory) continue;
        final name = BookImageExtractor._normalizeZipPath(entry.name);
        if (name.isEmpty) continue;
        entries[name] = entry;
      }
      return _ZipBook._(data, entries);
    } on ZipPreflightException catch (error) {
      throw BookImageException(
        'Не удалось открыть $formatLabel «$bookName»: ${error.message}',
        cause: error,
      );
    }
  }

  ZipEntryInfo? entry(String path) {
    final normalized = BookImageExtractor._normalizeZipPath(path);
    if (normalized.isEmpty) return null;
    return entries[normalized] ?? _lowerCaseEntries[normalized.toLowerCase()];
  }

  String? firstEntryNameEndingWith(String suffix) {
    final names = entryNamesEndingWith(suffix);
    return names.isEmpty ? null : names.first;
  }

  List<String> entryNamesEndingWith(String suffix) {
    final lower = suffix.toLowerCase();
    final names =
        entries.keys
            .where((name) => name.toLowerCase().endsWith(lower))
            .toList(growable: false)
          ..sort();
    return names;
  }

  Future<String?> readTextOrNull(String path) async {
    final target = entry(path);
    if (target == null) return null;
    if (target.uncompressedSize > BookImageExtractor._maxTextEntryBytes) {
      return null;
    }
    try {
      final bytes = await readZipEntryLimited(
        data,
        target,
        maxBytes: BookImageExtractor._maxTextEntryBytes,
      );
      return BookImageExtractor._decodeTextBytes(bytes);
    } on ZipPreflightException {
      return null;
    }
  }

  Future<Uint8List> readImageEntry(
    ZipEntryInfo entry,
    _ImageCollector collector,
  ) async {
    final remaining = collector.remainingBytes;
    if (remaining <= 0 || entry.uncompressedSize > remaining) {
      throw BookImageException(
        'Суммарный размер изображений книги «${collector.bookName}» превышает '
        'лимит ${BookImageExtractor.maxTotalBytes ~/ (1024 * 1024)} МБ.',
      );
    }
    try {
      return await readZipEntryLimited(data, entry, maxBytes: remaining);
    } on ZipPreflightException catch (error) {
      if (error.message.contains('превышает лимит')) {
        throw BookImageException(
          'Суммарный размер изображений книги «${collector.bookName}» '
          'превышает лимит '
          '${BookImageExtractor.maxTotalBytes ~/ (1024 * 1024)} МБ.',
          cause: error,
        );
      }
      throw BookImageException(
        'Не удалось прочитать изображение «${entry.name}» из книги '
        '«${collector.bookName}»: ${error.message}',
        cause: error,
      );
    }
  }
}

class _ImageCollector {
  _ImageCollector(this.bookName);

  final String bookName;
  final List<BookPageImage> _images = <BookPageImage>[];
  int _totalBytes = 0;

  int get remainingBytes => BookImageExtractor.maxTotalBytes - _totalBytes;

  void ensureSlot() {
    if (_images.length >= BookImageExtractor.maxImages) {
      throw BookImageException(
        'В книге «$bookName» больше ${BookImageExtractor.maxImages} '
        'изображений — превышен лимит.',
      );
    }
  }

  void add(Uint8List bytes, String extension) {
    if (bytes.isEmpty) return;
    ensureSlot();
    if (bytes.length > remainingBytes) {
      throw BookImageException(
        'Суммарный размер изображений книги «$bookName» превышает лимит '
        '${BookImageExtractor.maxTotalBytes ~/ (1024 * 1024)} МБ.',
      );
    }
    _totalBytes += bytes.length;
    _images.add(
      BookPageImage(
        bookName: bookName,
        pageIndex: _images.length,
        bytes: bytes,
        extension: extension,
      ),
    );
  }

  List<BookPageImage> finish({required String formatLabel}) {
    if (_images.isEmpty) {
      throw BookImageException(
        'В книге «$bookName» ($formatLabel) не найдено изображений.',
      );
    }
    return List<BookPageImage>.unmodifiable(_images);
  }
}
