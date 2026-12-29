import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../mail/mail_charset.dart';
import 'book_document.dart';

/// Чтение книг Mobipocket/Kindle: MOBI (PalmDOC/MOBI v6), KF8/AZW3 (MOBI v8)
/// и комбинированных файлов MOBI6 + KF8.
///
/// Поддерживаются:
/// - Palm Database (PDB) с сигнатурами `BOOKMOBI` и `TEXtREAd` (PalmDOC);
/// - сжатие без сжатия (1), PalmDOC LZ77 (2) и HUFF/CDIC (17480);
/// - метаданные MOBI-заголовка и EXTH (авторы, язык, обновлённое название,
///   обложка, граница KF8);
/// - извлечение изображений (JPEG/PNG/GIF/BMP/WebP) и обложки;
/// - KF8: FDST-потоки, восстановление XHTML из скелетов и фрагментов
///   (индексы SKEL/FRAG/INDX), заголовки и главы.
///
/// DRM (шифрование MOBI/AZW3) не поддерживается: такие файлы отклоняются с
/// понятной ошибкой [BookFormatException]. Сеть не используется.
abstract final class MobiReader {
  static Future<BookDocument> read(File file) async {
    if (!await file.exists()) {
      throw BookFormatException('Файл MOBI/AZW3 не найден: ${file.path}');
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
        'Не удалось прочитать MOBI/AZW3${sourceName == null ? '' : ' «$sourceName»'}: $error',
        cause: error,
      );
    }
  }

  static BookDocument _parse(Uint8List bytes, {String? sourceName}) {
    if (bytes.isEmpty) {
      throw const BookFormatException('Файл MOBI пуст.');
    }
    final pdb = _PalmDatabase.parse(bytes);
    final main = _MobiHeader.parse(pdb, 0);
    _ensureNotEncrypted(main);
    if (main.isKf8) {
      return _buildDocument(pdb, main, kf8: true, sourceName: sourceName);
    }
    if (main.hasMobiHeader) {
      final kf8Header = _locateKf8Header(pdb, main);
      if (kf8Header != null) {
        _ensureNotEncrypted(kf8Header);
        try {
          final document = _buildDocument(
            pdb,
            kf8Header,
            kf8: true,
            fallback: main,
            sourceName: sourceName,
          );
          if (document.hasContent) return document;
        } on BookFormatException {
          // Повреждённая KF8-секция комбинированного файла: пробуем MOBI6-часть.
        }
      }
    }
    return _buildDocument(pdb, main, kf8: false, sourceName: sourceName);
  }

  static void _ensureNotEncrypted(_MobiHeader header) {
    if (header.encryptionType != 0) {
      throw const BookFormatException(
        'Файл защищён DRM: защищённые книги MOBI/AZW3 не поддерживаются.',
      );
    }
  }

  static _MobiHeader? _locateKf8Header(_PalmDatabase pdb, _MobiHeader main) {
    int? start;
    final boundary = main.exthInt(121);
    if (boundary != null && boundary > 0 && boundary < pdb.recordCount) {
      if (_looksLikeMobiHeader(pdb.record(boundary))) {
        start = boundary;
      } else if (boundary + 1 < pdb.recordCount &&
          _looksLikeMobiHeader(pdb.record(boundary + 1))) {
        start = boundary + 1;
      }
    }
    if (start == null) {
      for (var i = 1; i + 1 < pdb.recordCount; i++) {
        final record = pdb.record(i);
        if (record.length == 8 && _asciiEquals(record, 0, 'BOUNDARY')) {
          if (_looksLikeMobiHeader(pdb.record(i + 1))) {
            start = i + 1;
            break;
          }
        }
      }
    }
    if (start == null) return null;
    final header = _MobiHeader.parse(pdb, start);
    return header.hasMobiHeader ? header : null;
  }

  static bool _looksLikeMobiHeader(Uint8List record) {
    if (record.length < 20) return false;
    return record[16] == 0x4D &&
        record[17] == 0x4F &&
        record[18] == 0x42 &&
        record[19] == 0x49;
  }

  static BookDocument _buildDocument(
    _PalmDatabase pdb,
    _MobiHeader header, {
    required bool kf8,
    _MobiHeader? fallback,
    String? sourceName,
  }) {
    final title = _resolveTitle(pdb, header, fallback, sourceName);
    final authors = _resolveAuthors(header, fallback);
    final language = _resolveLanguage(header, fallback);
    final rawText = _extractSectionBytes(pdb, header);
    final coverRecord = _resolveCoverRecord(header, fallback);
    final resources = _extractResources(pdb, header, coverRecord: coverRecord);
    final coverPath = coverRecord == null
        ? null
        : resources.assetsByRecord[coverRecord]?.path;
    final chapters = kf8
        ? _buildKf8Chapters(pdb, header, rawText, title, resources)
        : _buildMobiChapters(rawText, header, title, resources);
    if (chapters.isEmpty) {
      throw BookFormatException(
        kf8
            ? 'В файле AZW3/KF8 не найдено текста книги.'
            : 'В файле MOBI не найдено текста книги.',
      );
    }
    return BookDocument(
      title: title,
      authors: authors,
      language: language,
      chapters: chapters,
      assets: resources.assets,
      coverAssetPath: coverPath,
      sourceFormat: kf8 ? 'azw3' : (header.hasMobiHeader ? 'mobi' : 'palmdoc'),
    );
  }

  static String _resolveTitle(
    _PalmDatabase pdb,
    _MobiHeader header,
    _MobiHeader? fallback,
    String? sourceName,
  ) {
    final candidates = <String>[
      header.exthTitle,
      header.fullName,
      if (fallback != null) fallback.exthTitle,
      if (fallback != null) fallback.fullName,
      pdb.name,
      if (sourceName != null && sourceName.trim().isNotEmpty)
        p.basenameWithoutExtension(sourceName).trim(),
    ];
    for (final candidate in candidates) {
      final value = candidate.trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  static List<String> _resolveAuthors(
    _MobiHeader header,
    _MobiHeader? fallback,
  ) {
    final source = <String>[...header.exthAuthors];
    if (source.isEmpty && fallback != null) {
      source.addAll(fallback.exthAuthors);
    }
    final result = <String>[];
    for (final author in source) {
      final value = author.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (value.isNotEmpty && !result.contains(value)) result.add(value);
    }
    return result;
  }

  static String? _resolveLanguage(_MobiHeader header, _MobiHeader? fallback) {
    String? normalize(String? value) {
      if (value == null) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final direct = normalize(header.exthLanguage);
    if (direct != null) return direct;
    final fromLocale = normalize(_languageFromLocale(header.localeLanguage));
    if (fromLocale != null) return fromLocale;
    if (fallback != null) {
      final fallbackDirect = normalize(fallback.exthLanguage);
      if (fallbackDirect != null) return fallbackDirect;
      return normalize(_languageFromLocale(fallback.localeLanguage));
    }
    return null;
  }

  static int? _resolveCoverRecord(_MobiHeader header, _MobiHeader? fallback) {
    int? resolve(_MobiHeader source) {
      final offset = source.exthInt(201);
      if (offset == null || offset < 0 || offset == 0xFFFFFFFF) return null;
      return source.firstResource + offset;
    }

    final primary = resolve(header);
    if (primary != null) return primary;
    if (fallback != null) return resolve(fallback);
    return null;
  }

  // ---------------------------------------------------------------------------
  // Текст: записи, сжатие, хвостовые данные

  static Uint8List _extractSectionBytes(_PalmDatabase pdb, _MobiHeader header) {
    final compression = header.compression;
    if (compression != 1 && compression != 2 && compression != 17480) {
      throw BookFormatException(
        'Неподдерживаемый тип сжатия MOBI: $compression.',
      );
    }
    final huff = compression == 17480 ? _loadHuffCdic(pdb, header) : null;
    final recordSize = header.recordSize > 0 ? header.recordSize : 4096;
    final perRecordLimit = math.max(recordSize, 4096) * 4 + 65536;
    final totalLimit = _maxTextBytes(header.textLength);
    final chunks = <Uint8List>[];
    var total = 0;
    for (var i = 1; i <= header.textRecordCount; i++) {
      final record = pdb.record(header.startRecord + i);
      final trimmed = _trimTrailingEntries(record, header.trailingFlags);
      final unpacked = switch (compression) {
        1 => trimmed,
        2 => _PalmDoc.decompress(trimmed, maxOutput: perRecordLimit),
        17480 => huff!.unpack(trimmed, maxOutput: perRecordLimit),
        _ => throw BookFormatException(
          'Неподдерживаемый тип сжатия MOBI: $compression.',
        ),
      };
      total += unpacked.length;
      if (total > totalLimit) {
        throw const BookFormatException(
          'Текст книги MOBI/AZW3 превышает допустимый размер.',
        );
      }
      chunks.add(unpacked);
    }
    final builder = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      builder.add(chunk);
    }
    var result = builder.takeBytes();
    final textLength = header.textLength;
    if (textLength > 0 && result.length > textLength) {
      result = Uint8List.sublistView(result, 0, textLength);
    }
    return result;
  }

  static int _maxTextBytes(int textLength) {
    const absoluteLimit = 256 * 1024 * 1024;
    final base = textLength > 0 ? textLength + 1024 * 1024 : 64 * 1024 * 1024;
    final limit = math.max(base, 16 * 1024 * 1024);
    return math.min(limit, absoluteLimit);
  }

  static _HuffCdic _loadHuffCdic(_PalmDatabase pdb, _MobiHeader header) {
    final offset = header.huffOffset;
    final count = header.huffRecordCount;
    if (offset == null || offset == 0xFFFFFFFF || count <= 0) {
      throw const BookFormatException(
        'Неподдерживаемое сжатие HUFF/CDIC: отсутствуют таблицы сжатия.',
      );
    }
    final start = header.startRecord + offset;
    if (start < 0 || start + count > pdb.recordCount) {
      throw const BookFormatException(
        'Повреждённые таблицы сжатия HUFF/CDIC: записи вне файла.',
      );
    }
    final records = <Uint8List>[
      for (var i = 0; i < count; i++) pdb.record(start + i),
    ];
    return _HuffCdic.load(records);
  }

  static Uint8List _trimTrailingEntries(Uint8List data, int flags) {
    if (flags == 0 || data.isEmpty) return data;
    var end = data.length;
    var trailers = 0;
    var bits = flags >> 1;
    while (bits != 0) {
      if ((bits & 1) != 0) trailers++;
      bits >>= 1;
    }
    for (var i = 0; i < trailers; i++) {
      final size = _readTrailingEntrySize(data, end);
      if (size <= 0 || size > end) {
        throw const BookFormatException(
          'Повреждённые данные MOBI: некорректный размер хвостовой записи.',
        );
      }
      end -= size;
    }
    if ((flags & 1) != 0) {
      if (end <= 0) {
        throw const BookFormatException(
          'Повреждённые данные MOBI: отсутствует байт перекрытия символа.',
        );
      }
      final overlap = (data[end - 1] & 0x03) + 1;
      if (overlap > end) {
        throw const BookFormatException(
          'Повреждённые данные MOBI: некорректное перекрытие символа.',
        );
      }
      end -= overlap;
    }
    return end == data.length ? data : Uint8List.sublistView(data, 0, end);
  }

  static int _readTrailingEntrySize(Uint8List data, int end) {
    final start = end - 4 < 0 ? 0 : end - 4;
    var value = 0;
    for (var i = start; i < end; i++) {
      final byte = data[i];
      if ((byte & 0x80) != 0) value = 0;
      value = (value << 7) | (byte & 0x7F);
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // Ресурсы и изображения

  static _Resources _extractResources(
    _PalmDatabase pdb,
    _MobiHeader header, {
    required int? coverRecord,
  }) {
    final assets = <BookAsset>[];
    final byRecord = <int, BookAsset>{};

    void addRecord(int record, {required bool isCover}) {
      if (record < 0 || record >= pdb.recordCount) return;
      if (byRecord.containsKey(record) || assets.length >= 8192) return;
      final data = pdb.record(record);
      if (_isKnownNonImageRecord(data)) return;
      final kind = _detectImageKind(data);
      if (kind == null) return;
      final index = record.toString().padLeft(5, '0');
      final name = '${isCover ? 'cover' : 'image'}$index.${kind.extension}';
      final asset = BookAsset(
        path: 'images/$name',
        bytes: data,
        mediaType: kind.mediaType,
      );
      assets.add(asset);
      byRecord[record] = asset;
    }

    final first = header.firstResource;
    if (first >= 0 && first < pdb.recordCount) {
      var last = pdb.recordCount - 1;
      final lastContent = header.lastContentRecord;
      if (!header.isKf8 &&
          lastContent != null &&
          lastContent >= first &&
          lastContent < pdb.recordCount) {
        last = lastContent;
      }
      for (var record = first; record <= last; record++) {
        addRecord(
          record,
          isCover: coverRecord != null && record == coverRecord,
        );
      }
    }
    if (coverRecord != null) {
      addRecord(coverRecord, isCover: true);
    }
    return _Resources(assets: assets, assetsByRecord: byRecord);
  }

  static bool _isKnownNonImageRecord(Uint8List data) {
    if (data.isEmpty) return true;
    if (data.length == 4 &&
        data[0] == 0xE9 &&
        data[1] == 0x8E &&
        data[2] == 0x0D &&
        data[3] == 0x0A) {
      return true;
    }
    if (data.length < 4) return false;
    const magics = <String>[
      'FLIS',
      'FCIS',
      'FDST',
      'DATP',
      'FONT',
      'CRES',
      'SRCS',
      'CMET',
      'RESC',
      'INDX',
      'PAGE',
      'CONT',
      'AUDI',
      'VIDE',
      'BOUND',
      'kind',
      'TAGX',
    ];
    for (final magic in magics) {
      if (_asciiEquals(data, 0, magic)) return true;
    }
    return false;
  }

  static _ImageKind? _detectImageKind(Uint8List data) {
    if (data.length >= 3 &&
        data[0] == 0xFF &&
        data[1] == 0xD8 &&
        data[2] == 0xFF) {
      return const _ImageKind('jpg', 'image/jpeg');
    }
    if (data.length >= 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47 &&
        data[4] == 0x0D &&
        data[5] == 0x0A &&
        data[6] == 0x1A &&
        data[7] == 0x0A) {
      return const _ImageKind('png', 'image/png');
    }
    if (data.length >= 6 &&
        (_asciiEquals(data, 0, 'GIF87a') || _asciiEquals(data, 0, 'GIF89a'))) {
      return const _ImageKind('gif', 'image/gif');
    }
    if (data.length >= 2 && data[0] == 0x42 && data[1] == 0x4D) {
      return const _ImageKind('bmp', 'image/bmp');
    }
    if (data.length >= 12 &&
        _asciiEquals(data, 0, 'RIFF') &&
        _asciiEquals(data, 8, 'WEBP')) {
      return const _ImageKind('webp', 'image/webp');
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // MOBI6: HTML → главы

  static List<BookChapter> _buildMobiChapters(
    Uint8List rawText,
    _MobiHeader header,
    String bookTitle,
    _Resources resources,
  ) {
    var html = _decodeBookText(rawText, header.codepage);
    html = _stripDocumentShell(html);
    html = _rewriteMobiImages(html, header, resources);
    return _chaptersFromMarkup(html, fallbackTitle: bookTitle);
  }

  static String _rewriteMobiImages(
    String html,
    _MobiHeader header,
    _Resources resources,
  ) {
    if (!html.contains('recindex')) return html;
    final tagPattern = RegExp(r'<img\b[^>]*>', caseSensitive: false);
    final recPattern = RegExp(
      r'''recindex\s*=\s*["']?\s*0*(\d+)''',
      caseSensitive: false,
    );
    final srcPattern = RegExp(r'''\bsrc\s*=''', caseSensitive: false);
    final endPattern = RegExp(r'\s*/?>$');
    return html.replaceAllMapped(tagPattern, (match) {
      final tag = match.group(0)!;
      if (srcPattern.hasMatch(tag)) return tag;
      final recMatch = recPattern.firstMatch(tag);
      if (recMatch == null) return tag;
      final number = int.tryParse(recMatch.group(1)!);
      if (number == null || number <= 0) return tag;
      final record = header.firstResource + number - 1;
      final asset = resources.assetsByRecord[record];
      if (asset == null) return tag;
      return tag.replaceFirst(endPattern, ' src="${asset.path}" />');
    });
  }

  // ---------------------------------------------------------------------------
  // KF8: FDST, SKEL/FRAG, XHTML → главы

  static List<BookChapter> _buildKf8Chapters(
    _PalmDatabase pdb,
    _MobiHeader header,
    Uint8List rawText,
    String bookTitle,
    _Resources resources,
  ) {
    final flows = _splitFlows(pdb, header, rawText);
    final flow0 = flows.isEmpty ? rawText : flows.first;

    List<BookChapter> parseMarkup(
      String markup, {
      required String fallbackTitle,
      required bool stripShell,
    }) {
      var html = markup;
      final titleTag = _extractHtmlTitle(html);
      if (stripShell) html = _stripDocumentShell(html);
      html = _rewriteKf8Images(html, header, resources);
      html = _stripKindleLinks(html);
      final fallback = titleTag.isNotEmpty ? titleTag : fallbackTitle;
      return _chaptersFromMarkup(html, fallbackTitle: fallback);
    }

    final parts = _reconstructKf8Parts(pdb, header, flow0);
    if (parts != null && parts.isNotEmpty) {
      final chapters = <BookChapter>[];
      for (final part in parts) {
        final markup = _decodeBookText(part, header.codepage);
        chapters.addAll(
          parseMarkup(
            markup,
            fallbackTitle: chapters.isEmpty ? bookTitle : '',
            stripShell: true,
          ),
        );
      }
      if (chapters.isNotEmpty) return chapters;
    }
    final fallbackHtml = _decodeBookText(flow0, header.codepage);
    return parseMarkup(
      fallbackHtml,
      fallbackTitle: bookTitle,
      stripShell: true,
    );
  }

  static List<Uint8List> _splitFlows(
    _PalmDatabase pdb,
    _MobiHeader header,
    Uint8List rawText,
  ) {
    final fdstRecord = header.fdstRecord;
    if (fdstRecord == null || fdstRecord < 0 || fdstRecord >= pdb.recordCount) {
      return <Uint8List>[rawText];
    }
    final record = pdb.record(fdstRecord);
    if (record.length < 12 || !_asciiEquals(record, 0, 'FDST')) {
      return <Uint8List>[rawText];
    }
    final sections = _readU32(record, 8);
    if (sections == null || sections <= 0 || sections > 1024) {
      return <Uint8List>[rawText];
    }
    if (12 + sections * 8 > record.length) {
      return <Uint8List>[rawText];
    }
    final starts = <int>[];
    for (var i = 0; i < sections; i++) {
      final start = _readU32(record, 12 + i * 8);
      if (start == null || start < 0 || start > rawText.length) {
        return <Uint8List>[rawText];
      }
      if (i == 0 && start != 0) return <Uint8List>[rawText];
      if (i > 0 && start < starts[i - 1]) return <Uint8List>[rawText];
      starts.add(start);
    }
    final flows = <Uint8List>[];
    for (var i = 0; i < sections; i++) {
      final start = starts[i];
      final end = i + 1 < sections ? starts[i + 1] : rawText.length;
      flows.add(Uint8List.sublistView(rawText, start, end));
    }
    return flows;
  }

  static List<Uint8List>? _reconstructKf8Parts(
    _PalmDatabase pdb,
    _MobiHeader header,
    Uint8List flow0,
  ) {
    final skelIndex = header.skeletonIndexRecord;
    if (skelIndex == null || skelIndex < 0 || skelIndex >= pdb.recordCount) {
      return null;
    }
    final skelData = _readIndexData(pdb, skelIndex);
    if (skelData == null || skelData.entries.isEmpty) return null;
    final skeletons = <_SkeletonEntry>[];
    for (final entry in skelData.entries) {
      final fragCount = entry.tagValues(1);
      final range = entry.tagValues(6);
      if (fragCount == null ||
          fragCount.isEmpty ||
          range == null ||
          range.length < 2) {
        return null;
      }
      final count = fragCount.first;
      if (count < 0 || count > 100000) return null;
      skeletons.add(
        _SkeletonEntry(fragmentCount: count, start: range[0], length: range[1]),
      );
    }
    final hasFragments = skeletons.any((s) => s.fragmentCount > 0);
    final fragments = <_FragmentEntry>[];
    if (hasFragments) {
      final fragIndex = header.fragmentIndexRecord;
      if (fragIndex == null || fragIndex < 0 || fragIndex >= pdb.recordCount) {
        return null;
      }
      final fragData = _readIndexData(pdb, fragIndex);
      if (fragData == null) return null;
      for (final entry in fragData.entries) {
        final insertPos = int.tryParse(entry.text.trim());
        if (insertPos == null) return null;
        final ctocOffset = entry.tagValues(2);
        final fileNum = entry.tagValues(3);
        final seqNum = entry.tagValues(4);
        final range = entry.tagValues(6);
        if (ctocOffset == null ||
            ctocOffset.isEmpty ||
            fileNum == null ||
            fileNum.isEmpty ||
            seqNum == null ||
            seqNum.isEmpty ||
            range == null ||
            range.length < 2) {
          return null;
        }
        fragments.add(
          _FragmentEntry(
            insertPos: insertPos,
            idText: fragData.ctoc[ctocOffset.first],
            fileNum: fileNum.first,
            sequence: seqNum.first,
            start: range[0],
            length: range[1],
          ),
        );
      }
    }
    final parts = <Uint8List>[];
    var fragPointer = 0;
    for (final skeleton in skeletons) {
      final skelStart = skeleton.start;
      final skelEnd = skelStart + skeleton.length;
      if (skelStart < 0 ||
          skeleton.length < 0 ||
          skelEnd > flow0.length ||
          skelStart > skelEnd) {
        return null;
      }
      var basePointer = skelEnd;
      var skeletonBytes = flow0.sublist(skelStart, skelEnd);
      for (var i = 0; i < skeleton.fragmentCount; i++) {
        if (fragPointer >= fragments.length) return null;
        final fragment = fragments[fragPointer];
        final sliceStart = basePointer;
        final sliceEnd = sliceStart + fragment.length;
        if (fragment.length < 0 || sliceStart < 0 || sliceEnd > flow0.length) {
          return null;
        }
        final slice = Uint8List.sublistView(flow0, sliceStart, sliceEnd);
        basePointer = sliceEnd;
        var insert = fragment.insertPos - skelStart;
        if (insert < 0 || insert > skeletonBytes.length) return null;
        if (_insertSplitsTag(skeletonBytes, insert)) {
          final fixed = _locateAidTagEnd(
            skeletonBytes,
            _aidText(fragment.idText),
          );
          if (fixed != null) insert = fixed;
        }
        final builder = BytesBuilder(copy: false)
          ..add(skeletonBytes.sublist(0, insert))
          ..add(slice)
          ..add(skeletonBytes.sublist(insert));
        skeletonBytes = builder.takeBytes();
        fragPointer++;
      }
      parts.add(skeletonBytes);
    }
    return parts;
  }

  static bool _insertSplitsTag(Uint8List data, int pos) {
    int findForward(int byte) {
      for (var i = pos; i < data.length; i++) {
        if (data[i] == byte) return i;
      }
      return -1;
    }

    int findBackward(int byte) {
      for (var i = pos - 1; i >= 0; i--) {
        if (data[i] == byte) return i;
      }
      return -1;
    }

    final tailGt = findForward(0x3E);
    final tailLt = findForward(0x3C);
    if (tailGt < tailLt) return true;
    final headGt = findBackward(0x3E);
    final headLt = findBackward(0x3C);
    return headGt < headLt;
  }

  static String _aidText(Uint8List? idText) {
    if (idText == null || idText.length <= 14) return '';
    return String.fromCharCodes(idText.sublist(12, idText.length - 2));
  }

  static int? _locateAidTagEnd(Uint8List skeleton, String aid) {
    if (aid.isEmpty) return null;
    final text = String.fromCharCodes(skeleton);
    final pattern = RegExp(
      '<[^>]*\\said\\s*=\\s*[\'"]${RegExp.escape(aid)}[\'"][^>]*>',
      caseSensitive: false,
    );
    final match = pattern.firstMatch(text);
    return match?.end;
  }

  static String _rewriteKf8Images(
    String html,
    _MobiHeader header,
    _Resources resources,
  ) {
    if (!html.contains('kindle:embed')) return html;
    final pattern = RegExp(
      r'''['"]kindle:embed:([0-9A-Va-v]+)[^'"]*['"]''',
      caseSensitive: false,
    );
    return html.replaceAllMapped(pattern, (match) {
      final value = _fromBase32(match.group(1)!);
      if (value <= 0) return match.group(0)!;
      final record = header.firstResource + value - 1;
      final asset = resources.assetsByRecord[record];
      if (asset == null) return match.group(0)!;
      final quote = match.group(0)!.startsWith("'") ? "'" : '"';
      return '$quote${asset.path}$quote';
    });
  }

  static String _stripKindleLinks(String html) {
    if (!html.contains('kindle:')) return html;
    return html.replaceAll(
      RegExp(r'''\s+href\s*=\s*["']kindle:[^"']*["']''', caseSensitive: false),
      '',
    );
  }

  static int _fromBase32(String value) {
    var result = 0;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      int digit;
      if (code >= 0x30 && code <= 0x39) {
        digit = code - 0x30;
      } else if (code >= 0x41 && code <= 0x56) {
        digit = code - 0x41 + 10;
      } else if (code >= 0x61 && code <= 0x76) {
        digit = code - 0x61 + 10;
      } else {
        continue;
      }
      result = result * 32 + digit;
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // INDX/TAGX/CTOC (индексы SKEL/FRAG)

  static _IndexData? _readIndexData(_PalmDatabase pdb, int indexRecord) {
    if (indexRecord < 0 || indexRecord >= pdb.recordCount) return null;
    final main = pdb.record(indexRecord);
    if (main.length < 56 || !_asciiEquals(main, 0, 'INDX')) return null;
    final headerLength = _readU32(main, 4);
    final indexCount = _readU32(main, 24);
    final nctoc = _readU32(main, 52);
    if (headerLength == null || indexCount == null || nctoc == null) {
      return null;
    }
    if (headerLength < 56 || headerLength > main.length) return null;
    if (indexCount < 0 || indexCount > 4096) return null;
    if (nctoc < 0 || nctoc > 1024) return null;
    final tagTable = _readTagSection(main, headerLength);
    if (tagTable == null) return null;
    final ctoc = <int, Uint8List>{};
    for (var j = 0; j < nctoc; j++) {
      final record = indexRecord + indexCount + 1 + j;
      if (record < 0 || record >= pdb.recordCount) return null;
      _parseCtoc(pdb.record(record), j * 0x10000, ctoc);
    }
    final entries = <_IndexEntry>[];
    for (var r = 0; r < indexCount; r++) {
      final record = indexRecord + 1 + r;
      if (record < 0 || record >= pdb.recordCount) return null;
      final data = pdb.record(record);
      if (data.length < 56 || !_asciiEquals(data, 0, 'INDX')) return null;
      final idxtPos = _readU32(data, 20);
      final entryCount = _readU32(data, 24);
      if (idxtPos == null || entryCount == null) return null;
      if (idxtPos < 56 || idxtPos + 4 > data.length) return null;
      if (entryCount < 0 || entryCount > 65535) return null;
      if (idxtPos + 4 + entryCount * 2 > data.length) return null;
      final positions = <int>[];
      for (var j = 0; j < entryCount; j++) {
        final position = _readU16(data, idxtPos + 4 + j * 2);
        if (position == null) return null;
        positions.add(position);
      }
      positions.add(idxtPos);
      for (var j = 0; j < entryCount; j++) {
        final start = positions[j];
        final end = positions[j + 1];
        if (start < 56 || start >= end || end > idxtPos) return null;
        final textLength = data[start];
        final textStart = start + 1;
        final textEnd = textStart + textLength;
        if (textEnd > end) return null;
        final text = String.fromCharCodes(
          Uint8List.sublistView(data, textStart, textEnd),
        );
        final tags = _readTagMap(
          tagTable.controlByteCount,
          tagTable.tags,
          data,
          textEnd,
          end,
        );
        if (tags == null) return null;
        entries.add(_IndexEntry(text, tags));
      }
    }
    return _IndexData(entries, ctoc);
  }

  static _TagTable? _readTagSection(Uint8List data, int start) {
    if (start < 0 || start + 12 > data.length) return null;
    if (!_asciiEquals(data, start, 'TAGX')) return null;
    final firstEntryOffset = _readU32(data, start + 4);
    final controlByteCount = _readU32(data, start + 8);
    if (firstEntryOffset == null || controlByteCount == null) return null;
    if (firstEntryOffset < 12 || start + firstEntryOffset > data.length) {
      return null;
    }
    if (controlByteCount <= 0 || controlByteCount > 8) return null;
    final tags = <_TagSpec>[];
    for (var i = 12; i + 4 <= firstEntryOffset; i += 4) {
      tags.add(
        _TagSpec(
          data[start + i],
          data[start + i + 1],
          data[start + i + 2],
          data[start + i + 3],
        ),
      );
    }
    return _TagTable(controlByteCount, tags);
  }

  static void _parseCtoc(Uint8List data, int base, Map<int, Uint8List> out) {
    var offset = 0;
    while (offset < data.length) {
      if (data[offset] == 0) break;
      final entryStart = offset;
      final decoded = _readVarint(data, offset);
      if (decoded == null) break;
      offset += decoded.consumed;
      final length = decoded.value;
      if (length < 0 || offset + length > data.length) break;
      out[base + entryStart] = Uint8List.sublistView(
        data,
        offset,
        offset + length,
      );
      offset += length;
    }
  }

  static Map<int, List<int>>? _readTagMap(
    int controlByteCount,
    List<_TagSpec> tagTable,
    Uint8List data,
    int startPos,
    int endPos,
  ) {
    if (startPos + controlByteCount > endPos) return null;
    final pending = <_PendingTag>[];
    var controlByteIndex = 0;
    var dataStart = startPos + controlByteCount;
    for (final spec in tagTable) {
      if (spec.endFlag == 0x01) {
        controlByteIndex++;
        continue;
      }
      if (controlByteIndex >= controlByteCount) return null;
      final controlByte = data[startPos + controlByteIndex];
      var mask = spec.mask;
      var value = controlByte & mask;
      if (value == 0) continue;
      if (value == mask) {
        if (_popcount(mask) > 1) {
          final decoded = _readVarint(data, dataStart);
          if (decoded == null || dataStart + decoded.consumed > endPos) {
            return null;
          }
          dataStart += decoded.consumed;
          pending.add(
            _PendingTag(spec.tag, null, decoded.value, spec.valuesPerEntry),
          );
        } else {
          pending.add(_PendingTag(spec.tag, 1, null, spec.valuesPerEntry));
        }
      } else {
        while ((mask & 0x01) == 0) {
          mask >>= 1;
          value >>= 1;
        }
        pending.add(_PendingTag(spec.tag, value, null, spec.valuesPerEntry));
      }
    }
    final result = <int, List<int>>{};
    for (final tag in pending) {
      final values = <int>[];
      final valueCount = tag.valueCount;
      if (valueCount != null) {
        final total = valueCount * tag.valuesPerEntry;
        for (var i = 0; i < total; i++) {
          final decoded = _readVarint(data, dataStart);
          if (decoded == null || dataStart + decoded.consumed > endPos) {
            return null;
          }
          dataStart += decoded.consumed;
          values.add(decoded.value);
        }
      } else {
        final target = tag.valueBytes ?? 0;
        var consumedTotal = 0;
        while (consumedTotal < target) {
          final decoded = _readVarint(data, dataStart);
          if (decoded == null || dataStart + decoded.consumed > endPos) {
            return null;
          }
          dataStart += decoded.consumed;
          consumedTotal += decoded.consumed;
          values.add(decoded.value);
        }
        if (consumedTotal != target) return null;
      }
      result[tag.tag] = values;
    }
    return result;
  }

  static int _popcount(int value) {
    var count = 0;
    var bits = value;
    while (bits != 0) {
      if ((bits & 1) != 0) count++;
      bits >>= 1;
    }
    return count;
  }

  static _Varint? _readVarint(Uint8List data, int offset) {
    var value = 0;
    var consumed = 0;
    while (offset + consumed < data.length) {
      final byte = data[offset + consumed];
      consumed++;
      value = (value << 7) | (byte & 0x7F);
      if ((byte & 0x80) != 0) return _Varint(consumed, value);
      if (consumed >= 8) return null;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // HTML → главы

  static String _stripDocumentShell(String html) {
    var value = html;
    value = value.replaceAll(
      RegExp(
        r'<guide\b[^>]*>.*?</guide\s*>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    value = value.replaceAll(
      RegExp(r'<reference\b[^>]*/?>', caseSensitive: false),
      '',
    );
    value = value.replaceAll(
      RegExp(
        r'<script\b[^>]*>.*?</script\s*>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    value = value.replaceAll(
      RegExp(
        r'<style\b[^>]*>.*?</style\s*>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    value = value.replaceAll(
      RegExp(r'<head\b[^>]*>.*?</head\s*>', caseSensitive: false, dotAll: true),
      '',
    );
    value = value.replaceAll(
      RegExp(r'<head\b[^>]*>', caseSensitive: false),
      '',
    );
    value = value.replaceAll(RegExp(r'</head\s*>', caseSensitive: false), '');
    final body = RegExp(
      r'<body\b[^>]*>(.*)</body\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(value);
    if (body != null) return body.group(1)!;
    return value;
  }

  static String _extractHtmlTitle(String html) {
    final match = RegExp(
      r'<title\b[^>]*>(.*?)</title\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (match == null) return '';
    return BookHtml.toPlainText(match.group(1)!)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _extractHeadingTitle(String html) {
    final match = RegExp(
      r'<h[12]\b[^>]*>(.*?)</h[12]\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (match == null) return '';
    return BookHtml.toPlainText(match.group(1)!)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static List<BookChapter> _chaptersFromMarkup(
    String html, {
    required String fallbackTitle,
  }) {
    final chapters = <BookChapter>[];
    final pageSegments = html.split(
      RegExp(r'<mbp:pagebreak\b[^>]*/?>', caseSensitive: false),
    );
    var fallbackUsed = false;
    for (final segment in pageSegments) {
      final trimmedSegment = segment.trim();
      if (trimmedSegment.isEmpty) continue;
      final headingMatches = RegExp(
        r'<h[12]\b[^>]*>',
        caseSensitive: false,
      ).allMatches(trimmedSegment).toList();
      final chunks = <String>[];
      if (headingMatches.isEmpty) {
        chunks.add(trimmedSegment);
      } else {
        final firstStart = headingMatches.first.start;
        if (firstStart > 0) {
          final prefix = trimmedSegment.substring(0, firstStart);
          if (BookHtml.toPlainText(prefix).trim().isNotEmpty) {
            chunks.add(prefix);
          }
        }
        for (var i = 0; i < headingMatches.length; i++) {
          final start = headingMatches[i].start;
          final end = i + 1 < headingMatches.length
              ? headingMatches[i + 1].start
              : trimmedSegment.length;
          final chunk = trimmedSegment.substring(start, end).trim();
          if (chunk.isNotEmpty) chunks.add(chunk);
        }
      }
      for (final chunk in chunks) {
        final plain = BookHtml.toPlainText(chunk);
        if (plain.trim().isEmpty) continue;
        final headingTitle = _extractHeadingTitle(chunk);
        var title = headingTitle;
        if (title.isEmpty) {
          if (!fallbackUsed && fallbackTitle.trim().isNotEmpty) {
            title = fallbackTitle.trim();
          } else {
            title = 'Текст';
          }
        }
        chapters.add(BookChapter(title: title, html: chunk, text: plain));
        fallbackUsed = true;
      }
    }
    return chapters;
  }

  // ---------------------------------------------------------------------------
  // Кодировки и мелочи

  static String _decodeBookText(List<int> bytes, int codepage) {
    if (codepage == 0) {
      try {
        final text = utf8.decode(bytes, allowMalformed: false);
        return text.startsWith('\uFEFF') ? text.substring(1) : text;
      } on FormatException {
        return MailCharset.decode(bytes, 'windows-1252');
      }
    }
    final charset = switch (codepage) {
      65001 => 'utf-8',
      1251 => 'windows-1251',
      1252 => 'windows-1252',
      _ => 'windows-1252',
    };
    final text = MailCharset.decode(bytes, charset);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  static String? _languageFromLocale(int locale) {
    if (locale == 0) return null;
    final primary = locale & 0xFF;
    final sub = (locale >> 10) & 0x3F;
    final base = _mobiPrimaryLanguages[primary];
    if (base == null) return null;
    return switch (base) {
      'en' => switch (sub) {
        1 => 'en-us',
        2 => 'en-gb',
        3 => 'en-au',
        4 => 'en-ca',
        _ => 'en',
      },
      'de' => switch (sub) {
        2 => 'de-ch',
        3 => 'de-at',
        _ => 'de',
      },
      'fr' => switch (sub) {
        2 => 'fr-be',
        3 => 'fr-ca',
        4 => 'fr-ch',
        _ => 'fr',
      },
      'pt' => switch (sub) {
        1 => 'pt-br',
        _ => 'pt',
      },
      'zh' => switch (sub) {
        2 => 'zh-cn',
        3 => 'zh-hk',
        1 => 'zh-tw',
        _ => 'zh',
      },
      _ => base,
    };
  }
}

const Map<int, String> _mobiPrimaryLanguages = <int, String>{
  1: 'ar',
  2: 'bg',
  3: 'ca',
  4: 'zh',
  5: 'cs',
  6: 'da',
  7: 'de',
  8: 'el',
  9: 'en',
  10: 'es',
  11: 'fi',
  12: 'fr',
  13: 'he',
  14: 'hu',
  15: 'is',
  16: 'it',
  17: 'ja',
  18: 'ko',
  19: 'nl',
  20: 'no',
  21: 'pl',
  22: 'pt',
  23: 'rm',
  24: 'ro',
  25: 'ru',
  26: 'hr',
  27: 'sk',
  28: 'sq',
  29: 'sv',
  30: 'th',
  31: 'tr',
  32: 'ur',
  33: 'id',
  34: 'uk',
  35: 'be',
  36: 'sl',
  37: 'et',
  38: 'lv',
  39: 'lt',
  41: 'fa',
  42: 'vi',
  43: 'hy',
  44: 'az',
  45: 'eu',
  47: 'mk',
  49: 'ts',
  50: 'tn',
  52: 'xh',
  53: 'zu',
  54: 'af',
  55: 'ka',
  56: 'fo',
  57: 'hi',
  58: 'mt',
  62: 'ms',
  63: 'kk',
  65: 'sw',
  67: 'uz',
  68: 'tt',
  69: 'bn',
  70: 'pa',
  71: 'gu',
  72: 'or',
  73: 'ta',
  74: 'te',
  75: 'kn',
  76: 'ml',
  77: 'as',
  78: 'mr',
  79: 'sa',
  97: 'ne',
};

class _ImageKind {
  const _ImageKind(this.extension, this.mediaType);

  final String extension;
  final String mediaType;
}

class _Resources {
  const _Resources({required this.assets, required this.assetsByRecord});

  final List<BookAsset> assets;
  final Map<int, BookAsset> assetsByRecord;
}

class _PalmDatabase {
  _PalmDatabase._(this._bytes, this._offsets, this.name);

  final Uint8List _bytes;
  final List<int> _offsets;
  final String name;

  int get recordCount => _offsets.length;

  Uint8List record(int index) {
    if (index < 0 || index >= _offsets.length) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: запись вне Palm Database.',
      );
    }
    final start = _offsets[index];
    final end = index + 1 < _offsets.length
        ? _offsets[index + 1]
        : _bytes.length;
    return Uint8List.sublistView(_bytes, start, end);
  }

  static _PalmDatabase parse(Uint8List bytes) {
    if (bytes.length < 78) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: заголовок Palm Database обрезан.',
      );
    }
    final typeCreator = String.fromCharCodes(bytes.sublist(60, 68));
    if (typeCreator != 'BOOKMOBI' && typeCreator != 'TEXtREAd') {
      if (typeCreator.startsWith('TPZ')) {
        throw const BookFormatException(
          'Формат Topaz (TPZ) не поддерживается; поддерживаются MOBI и AZW3/KF8.',
        );
      }
      throw const BookFormatException(
        'Файл не является книгой MOBI/AZW3: неизвестный заголовок Palm Database.',
      );
    }
    final count = (bytes[76] << 8) | bytes[77];
    if (count == 0) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: в Palm Database нет записей.',
      );
    }
    final listEnd = 78 + count * 8;
    if (listEnd > bytes.length) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: список записей выходит за пределы файла.',
      );
    }
    final offsets = <int>[];
    var previous = listEnd;
    for (var i = 0; i < count; i++) {
      final at = 78 + i * 8;
      final offset =
          (bytes[at] << 24) |
          (bytes[at + 1] << 16) |
          (bytes[at + 2] << 8) |
          bytes[at + 3];
      if (offset < previous || offset > bytes.length) {
        throw const BookFormatException(
          'Повреждённый файл MOBI: некорректные смещения записей.',
        );
      }
      offsets.add(offset);
      previous = offset;
    }
    var nameEnd = 32;
    for (var i = 0; i < 32; i++) {
      if (bytes[i] == 0) {
        nameEnd = i;
        break;
      }
    }
    final name = MailCharset.decode(
      bytes.sublist(0, nameEnd),
      'windows-1252',
    ).trim();
    return _PalmDatabase._(bytes, offsets, name);
  }
}

class _MobiHeader {
  _MobiHeader._({
    required this.startRecord,
    required this.hasMobiHeader,
    required this.compression,
    required this.textLength,
    required this.textRecordCount,
    required this.recordSize,
    required this.encryptionType,
    required this.codepage,
    required this.version,
    required this.fullName,
    required this.exthTitle,
    required this.exthAuthors,
    required this.exthLanguage,
    required this.exth,
    required this.localeLanguage,
    required this.firstResource,
    required this.huffOffset,
    required this.huffRecordCount,
    required this.fdstRecord,
    required this.fragmentIndexRecord,
    required this.skeletonIndexRecord,
    required this.lastContentRecord,
    required this.trailingFlags,
    required this.isKf8,
  });

  final int startRecord;
  final bool hasMobiHeader;
  final int compression;
  final int textLength;
  final int textRecordCount;
  final int recordSize;
  final int encryptionType;
  final int codepage;
  final int version;
  final String fullName;
  final String exthTitle;
  final List<String> exthAuthors;
  final String? exthLanguage;
  final Map<int, List<Uint8List>> exth;
  final int localeLanguage;
  final int firstResource;
  final int? huffOffset;
  final int huffRecordCount;
  final int? fdstRecord;
  final int? fragmentIndexRecord;
  final int? skeletonIndexRecord;
  final int? lastContentRecord;
  final int trailingFlags;
  final bool isKf8;

  int? exthInt(int tag) {
    final values = exth[tag];
    if (values == null || values.isEmpty) return null;
    return _exthNumeric(values.first);
  }

  static _MobiHeader parse(_PalmDatabase pdb, int startRecord) {
    final record0 = pdb.record(startRecord);
    if (record0.length < 16) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: запись 0 слишком короткая.',
      );
    }
    final compression = _readU16(record0, 0)!;
    final textLength = _readU32(record0, 4)!;
    final textRecordCount = _readU16(record0, 8)!;
    final recordSize = _readU16(record0, 10)!;
    if (textRecordCount == 0) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: нет текстовых записей.',
      );
    }
    if (startRecord + textRecordCount >= pdb.recordCount) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: записи текста выходят за пределы файла.',
      );
    }
    final hasMobiHeader = MobiReader._looksLikeMobiHeader(record0);
    if (!hasMobiHeader) {
      return _MobiHeader._(
        startRecord: startRecord,
        hasMobiHeader: false,
        compression: compression,
        textLength: textLength,
        textRecordCount: textRecordCount,
        recordSize: recordSize,
        encryptionType: 0,
        codepage: 0,
        version: 0,
        fullName: '',
        exthTitle: '',
        exthAuthors: const <String>[],
        exthLanguage: null,
        exth: const <int, List<Uint8List>>{},
        localeLanguage: 0,
        firstResource: startRecord + textRecordCount + 1,
        huffOffset: null,
        huffRecordCount: 0,
        fdstRecord: null,
        fragmentIndexRecord: null,
        skeletonIndexRecord: null,
        lastContentRecord: null,
        trailingFlags: 0,
        isKf8: false,
      );
    }
    final headerLength = _readU32(record0, 0x14);
    if (headerLength == null ||
        headerLength < 8 ||
        16 + headerLength > record0.length) {
      throw const BookFormatException(
        'Повреждённый файл MOBI: некорректная длина заголовка.',
      );
    }
    final available = 16 + headerLength;
    int? field32(int offset) =>
        offset + 4 <= available ? _readU32(record0, offset) : null;
    int? field16(int offset) =>
        offset + 2 <= available ? _readU16(record0, offset) : null;

    final encryptionType = _readU16(record0, 0x0C)!;
    final codepage = field32(0x1C) ?? 1252;
    final version = field32(0x24) ?? 0;
    final isKf8 = startRecord != 0 || version >= 8;
    final minVersion = field32(0x68) ?? version;
    final localeLanguage = field32(0x5C) ?? 0;

    final titleOffset = field32(0x54);
    final titleLength = field32(0x58);
    var fullName = '';
    if (titleOffset != null &&
        titleLength != null &&
        titleLength > 0 &&
        titleOffset + titleLength <= record0.length) {
      fullName = MobiReader._decodeBookText(
        Uint8List.sublistView(record0, titleOffset, titleOffset + titleLength),
        codepage,
      ).trim();
    }

    final firstImageRaw = field32(0x6C);
    final firstResource =
        startRecord +
        (firstImageRaw != null && firstImageRaw != 0xFFFFFFFF
            ? firstImageRaw
            : textRecordCount + 1);
    final huffOffsetRaw = field32(0x70);
    final huffOffset = huffOffsetRaw != null && huffOffsetRaw != 0xFFFFFFFF
        ? huffOffsetRaw
        : null;
    final huffRecordCount = field32(0x74) ?? 0;
    final exthFlags = field32(0x80) ?? 0;
    final exth = <int, List<Uint8List>>{};
    if ((exthFlags & 0x40) != 0) {
      _parseExth(record0, 16 + headerLength, exth);
    }
    String exthString(int tag) {
      final values = exth[tag];
      if (values == null || values.isEmpty) return '';
      return MobiReader._decodeBookText(values.first, codepage).trim();
    }

    List<String> exthStrings(int tag) {
      final values = exth[tag];
      if (values == null) return const <String>[];
      final result = <String>[];
      for (final value in values) {
        final text = MobiReader._decodeBookText(value, codepage).trim();
        if (text.isNotEmpty && !result.contains(text)) result.add(text);
      }
      return result;
    }

    final exthTitle = exthString(503);
    final exthAuthors = exthStrings(100);
    final exthLanguageRaw = exthString(524);
    final exthLanguage = exthLanguageRaw.isEmpty ? null : exthLanguageRaw;

    int? fdstRecord;
    int? fragmentIndexRecord;
    int? skeletonIndexRecord;
    int? lastContentRecord;
    if (isKf8) {
      final fdstOffsetRaw = field32(0xC0);
      final fdstFlowCount = field32(0xC4) ?? 0;
      if (fdstOffsetRaw != null &&
          fdstOffsetRaw != 0xFFFFFFFF &&
          fdstFlowCount > 1) {
        fdstRecord = startRecord + fdstOffsetRaw;
      }
      final fragRaw = field32(0xF8);
      if (fragRaw != null && fragRaw != 0xFFFFFFFF) {
        fragmentIndexRecord = startRecord + fragRaw;
      }
      final skelRaw = field32(0xFC);
      if (skelRaw != null && skelRaw != 0xFFFFFFFF) {
        skeletonIndexRecord = startRecord + skelRaw;
      }
    } else {
      final lastContent = field16(0xC2);
      if (lastContent != null && lastContent != 0xFFFF) {
        lastContentRecord = startRecord + lastContent;
      }
    }
    var trailingFlags = 0;
    if (headerLength >= 0xE4 && minVersion >= 5) {
      trailingFlags = field16(0xF2) ?? 0;
    }
    return _MobiHeader._(
      startRecord: startRecord,
      hasMobiHeader: true,
      compression: compression,
      textLength: textLength,
      textRecordCount: textRecordCount,
      recordSize: recordSize,
      encryptionType: encryptionType,
      codepage: codepage,
      version: version,
      fullName: fullName,
      exthTitle: exthTitle,
      exthAuthors: exthAuthors,
      exthLanguage: exthLanguage,
      exth: exth,
      localeLanguage: localeLanguage,
      firstResource: firstResource,
      huffOffset: huffOffset,
      huffRecordCount: huffRecordCount,
      fdstRecord: fdstRecord,
      fragmentIndexRecord: fragmentIndexRecord,
      skeletonIndexRecord: skeletonIndexRecord,
      lastContentRecord: lastContentRecord,
      trailingFlags: trailingFlags,
      isKf8: isKf8,
    );
  }

  static void _parseExth(
    Uint8List record0,
    int offset,
    Map<int, List<Uint8List>> out,
  ) {
    if (offset < 0 || offset + 12 > record0.length) return;
    if (!_asciiEquals(record0, offset, 'EXTH')) return;
    final declaredLength = _readU32(record0, offset + 4) ?? 0;
    final declaredCount = _readU32(record0, offset + 8) ?? 0;
    var end = offset + declaredLength;
    if (end < offset + 12 || end > record0.length) end = record0.length;
    final limit = declaredCount > 4096 ? 4096 : declaredCount;
    var position = offset + 12;
    var read = 0;
    while (read < limit && position + 8 <= end) {
      final type = _readU32(record0, position);
      final size = _readU32(record0, position + 4);
      if (type == null || size == null || size < 8 || position + size > end) {
        break;
      }
      final contentStart = position + 8;
      final contentEnd = position + size;
      out
          .putIfAbsent(type, () => <Uint8List>[])
          .add(Uint8List.sublistView(record0, contentStart, contentEnd));
      position += size;
      read++;
    }
  }
}

class _SkeletonEntry {
  const _SkeletonEntry({
    required this.fragmentCount,
    required this.start,
    required this.length,
  });

  final int fragmentCount;
  final int start;
  final int length;
}

class _FragmentEntry {
  const _FragmentEntry({
    required this.insertPos,
    required this.idText,
    required this.fileNum,
    required this.sequence,
    required this.start,
    required this.length,
  });

  final int insertPos;
  final Uint8List? idText;
  final int fileNum;
  final int sequence;
  final int start;
  final int length;
}

class _IndexEntry {
  const _IndexEntry(this.text, this.tags);

  final String text;
  final Map<int, List<int>> tags;

  List<int>? tagValues(int tag) => tags[tag];
}

class _IndexData {
  const _IndexData(this.entries, this.ctoc);

  final List<_IndexEntry> entries;
  final Map<int, Uint8List> ctoc;
}

class _TagSpec {
  const _TagSpec(this.tag, this.valuesPerEntry, this.mask, this.endFlag);

  final int tag;
  final int valuesPerEntry;
  final int mask;
  final int endFlag;
}

class _TagTable {
  const _TagTable(this.controlByteCount, this.tags);

  final int controlByteCount;
  final List<_TagSpec> tags;
}

class _PendingTag {
  const _PendingTag(
    this.tag,
    this.valueCount,
    this.valueBytes,
    this.valuesPerEntry,
  );

  final int tag;
  final int? valueCount;
  final int? valueBytes;
  final int valuesPerEntry;
}

class _Varint {
  const _Varint(this.consumed, this.value);

  final int consumed;
  final int value;
}

abstract final class _PalmDoc {
  static Uint8List decompress(Uint8List input, {required int maxOutput}) {
    final out = Uint8List(maxOutput);
    var length = 0;

    void addByte(int byte) {
      if (length >= maxOutput) {
        throw const BookFormatException(
          'Распакованный текст PalmDOC превышает допустимый размер.',
        );
      }
      out[length++] = byte;
    }

    var position = 0;
    while (position < input.length) {
      final code = input[position++];
      if (code >= 1 && code <= 8) {
        if (position + code > input.length) {
          throw const BookFormatException(
            'Повреждённые данные PalmDOC: усечённая литеральная последовательность.',
          );
        }
        for (var i = 0; i < code; i++) {
          addByte(input[position++]);
        }
      } else if (code < 0x80) {
        addByte(code);
      } else if (code >= 0xC0) {
        addByte(0x20);
        addByte(code ^ 0x80);
      } else {
        if (position >= input.length) {
          throw const BookFormatException(
            'Повреждённые данные PalmDOC: незавершённая обратная ссылка.',
          );
        }
        final pair = (code << 8) | input[position++];
        final distance = (pair >> 3) & 0x07FF;
        final copyLength = (pair & 0x07) + 3;
        if (distance == 0 || distance > length) {
          throw const BookFormatException(
            'Повреждённые данные PalmDOC: обратная ссылка за пределы текста.',
          );
        }
        final start = length - distance;
        for (var i = 0; i < copyLength; i++) {
          addByte(out[start + i]);
        }
      }
    }
    return Uint8List.sublistView(out, 0, length);
  }
}

class _HuffEntry {
  const _HuffEntry(this.codelen, this.term, this.maxcode);

  final int codelen;
  final bool term;
  final int maxcode;
}

class _CdicEntry {
  _CdicEntry(this.bytes, this.expanded);

  Uint8List bytes;
  bool expanded;
}

class _HuffCdic {
  _HuffCdic._(this._dict1, this._mincode, this._maxcode, this._dictionary);

  final List<_HuffEntry> _dict1;
  final List<int> _mincode;
  final List<int> _maxcode;
  final List<_CdicEntry> _dictionary;

  static _HuffCdic load(List<Uint8List> records) {
    if (records.isEmpty) {
      throw const BookFormatException('Повреждённые таблицы сжатия HUFF/CDIC.');
    }
    final huff = records.first;
    if (huff.length < 24 ||
        !_asciiEquals(huff, 0, 'HUFF') ||
        huff[4] != 0 ||
        huff[5] != 0 ||
        huff[6] != 0 ||
        huff[7] != 0x18) {
      throw const BookFormatException(
        'Повреждённая таблица сжатия HUFF/CDIC (HUFF).',
      );
    }
    final off1 = _readU32(huff, 8);
    final off2 = _readU32(huff, 12);
    if (off1 == null ||
        off2 == null ||
        off1 + 1024 > huff.length ||
        off2 + 256 > huff.length) {
      throw const BookFormatException(
        'Повреждённая таблица сжатия HUFF/CDIC (HUFF).',
      );
    }
    final dict1 = <_HuffEntry>[];
    for (var i = 0; i < 256; i++) {
      final value = _readU32(huff, off1 + i * 4)!;
      final codelen = value & 0x1F;
      final term = (value & 0x80) != 0;
      final maxcodeRaw = value >> 8;
      if (codelen == 0 || codelen > 32) {
        throw const BookFormatException(
          'Повреждённая таблица сжатия HUFF/CDIC (коды).',
        );
      }
      final maxcode = ((maxcodeRaw + 1) << (32 - codelen)) - 1;
      dict1.add(_HuffEntry(codelen, term, maxcode));
    }
    final mincode = List<int>.filled(33, 0);
    final maxcodeTable = List<int>.filled(33, 0);
    maxcodeTable[0] = 0xFFFFFFFF;
    for (var codelen = 1; codelen <= 32; codelen++) {
      final minRaw = _readU32(huff, off2 + (codelen - 1) * 8)!;
      final maxRaw = _readU32(huff, off2 + (codelen - 1) * 8 + 4)!;
      if (codelen < 32 &&
          (minRaw >= (1 << codelen) || maxRaw >= (1 << codelen))) {
        throw const BookFormatException(
          'Повреждённая таблица сжатия HUFF/CDIC (диапазоны кодов).',
        );
      }
      mincode[codelen] = minRaw << (32 - codelen);
      maxcodeTable[codelen] = ((maxRaw + 1) << (32 - codelen)) - 1;
    }
    final dictionary = <_CdicEntry>[];
    for (var r = 1; r < records.length; r++) {
      final cdic = records[r];
      if (cdic.length < 18 ||
          !_asciiEquals(cdic, 0, 'CDIC') ||
          cdic[4] != 0 ||
          cdic[5] != 0 ||
          cdic[6] != 0 ||
          cdic[7] != 0x10) {
        throw const BookFormatException(
          'Повреждённая таблица сжатия HUFF/CDIC (CDIC).',
        );
      }
      final phrases = _readU32(cdic, 8)!;
      final bits = _readU32(cdic, 12)!;
      final remaining = phrases - dictionary.length;
      if (remaining <= 0) continue;
      final maxEntries = bits >= 24 ? remaining : (1 << bits);
      final count = math.min(maxEntries, remaining);
      if (count <= 0 || 16 + count * 2 > cdic.length) {
        throw const BookFormatException(
          'Повреждённая таблица сжатия HUFF/CDIC (CDIC).',
        );
      }
      for (var i = 0; i < count; i++) {
        final offset = _readU16(cdic, 16 + i * 2)!;
        final headerPosition = 16 + offset;
        if (headerPosition + 2 > cdic.length) {
          throw const BookFormatException(
            'Повреждённая таблица сжатия HUFF/CDIC (CDIC).',
          );
        }
        final lengthField = _readU16(cdic, headerPosition)!;
        final sliceLength = lengthField & 0x7FFF;
        final sliceStart = 18 + offset;
        if (sliceStart + sliceLength > cdic.length) {
          throw const BookFormatException(
            'Повреждённая таблица сжатия HUFF/CDIC (CDIC).',
          );
        }
        dictionary.add(
          _CdicEntry(
            Uint8List.sublistView(cdic, sliceStart, sliceStart + sliceLength),
            (lengthField & 0x8000) != 0,
          ),
        );
      }
    }
    if (dictionary.isEmpty) {
      throw const BookFormatException(
        'Повреждённая таблица сжатия HUFF/CDIC: пустой словарь.',
      );
    }
    return _HuffCdic._(dict1, mincode, maxcodeTable, dictionary);
  }

  Uint8List unpack(Uint8List data, {required int maxOutput}) {
    return _decodeStream(data, maxOutput, <int>{}, 0);
  }

  Uint8List _decodeStream(
    Uint8List input,
    int maxOutput,
    Set<int> active,
    int depth,
  ) {
    if (depth > 32) {
      throw const BookFormatException(
        'Повреждённые данные сжатия HUFF/CDIC: слишком глубокая вложенность словаря.',
      );
    }
    final padded = Uint8List(input.length + 8);
    if (input.isNotEmpty) padded.setRange(0, input.length, input);
    final builder = BytesBuilder(copy: false);
    var outputLength = 0;

    void append(List<int> bytes) {
      if (outputLength + bytes.length > maxOutput) {
        throw const BookFormatException(
          'Распакованный текст HUFF/CDIC превышает допустимый размер.',
        );
      }
      builder.add(bytes);
      outputLength += bytes.length;
    }

    var bitsLeft = input.length * 8;
    var position = 0;
    var n = 32;
    while (true) {
      if (n <= 0) {
        position += 4;
        n += 32;
      }
      if (position + 8 > padded.length) {
        throw const BookFormatException(
          'Повреждённые данные сжатия HUFF/CDIC.',
        );
      }
      final code = _codeAt(padded, position, n);
      final first = _dict1[code >> 24];
      var codelen = first.codelen;
      var maxcode = first.maxcode;
      if (!first.term) {
        while (codelen <= 32 && code < _mincode[codelen]) {
          codelen++;
          if (codelen > 32) break;
          maxcode = _maxcode[codelen];
        }
        if (codelen > 32) {
          throw const BookFormatException(
            'Повреждённые данные сжатия HUFF/CDIC.',
          );
        }
      }
      n -= codelen;
      bitsLeft -= codelen;
      if (bitsLeft < 0) break;
      final index = (maxcode - code) >> (32 - codelen);
      if (index < 0 || index >= _dictionary.length) {
        throw const BookFormatException(
          'Повреждённые данные сжатия HUFF/CDIC.',
        );
      }
      append(_expand(index, active, depth, maxOutput));
    }
    return builder.takeBytes();
  }

  Uint8List _expand(int index, Set<int> active, int depth, int maxOutput) {
    final entry = _dictionary[index];
    if (entry.expanded) return entry.bytes;
    if (active.contains(index)) {
      throw const BookFormatException(
        'Повреждённые данные сжатия HUFF/CDIC: циклический словарь.',
      );
    }
    active.add(index);
    try {
      final expanded = _decodeStream(entry.bytes, maxOutput, active, depth + 1);
      entry.bytes = expanded;
      entry.expanded = true;
      return expanded;
    } finally {
      active.remove(index);
    }
  }

  static int _codeAt(Uint8List data, int position, int n) {
    final hi = _readU32(data, position)!;
    final lo = _readU32(data, position + 4)!;
    if (n == 0) return lo;
    if (n == 32) return hi;
    return ((hi << (32 - n)) | (lo >> n)) & 0xFFFFFFFF;
  }
}

int? _readU32(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) return null;
  return (data[offset] << 24) |
      (data[offset + 1] << 16) |
      (data[offset + 2] << 8) |
      data[offset + 3];
}

int? _readU16(Uint8List data, int offset) {
  if (offset < 0 || offset + 2 > data.length) return null;
  return (data[offset] << 8) | data[offset + 1];
}

int? _exthNumeric(Uint8List value) {
  if (value.length == 1) return value[0];
  if (value.length == 2) return (value[0] << 8) | value[1];
  if (value.length == 4) {
    return (value[0] << 24) | (value[1] << 16) | (value[2] << 8) | value[3];
  }
  return null;
}

bool _asciiEquals(Uint8List data, int offset, String text) {
  if (offset < 0 || offset + text.length > data.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (data[offset + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}
