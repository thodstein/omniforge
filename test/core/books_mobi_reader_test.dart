import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/book_document.dart';
import 'package:omniforge/core/books/mobi_reader.dart';
import 'package:path/path.dart' as p;

// -----------------------------------------------------------------------------
// Вспомогательные функции сборки синтетических MOBI/AZW3

void _putU16(Uint8List data, int offset, int value) {
  data[offset] = (value >> 8) & 0xFF;
  data[offset + 1] = value & 0xFF;
}

void _putU32(Uint8List data, int offset, int value) {
  data[offset] = (value >> 24) & 0xFF;
  data[offset + 1] = (value >> 16) & 0xFF;
  data[offset + 2] = (value >> 8) & 0xFF;
  data[offset + 3] = value & 0xFF;
}

List<int> _u32Bytes(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _be16Bytes(int value) => <int>[(value >> 8) & 0xFF, value & 0xFF];

Uint8List _encodeCp1252(String text) {
  const special = <int, int>{
    0x2014: 0x97,
    0x2013: 0x96,
    0x2018: 0x91,
    0x2019: 0x92,
    0x201C: 0x93,
    0x201D: 0x94,
    0x2026: 0x85,
    0x20AC: 0x80,
  };
  final out = <int>[];
  for (final rune in text.runes) {
    if (rune < 0x80 || (rune >= 0xA0 && rune <= 0xFF)) {
      out.add(rune);
    } else {
      final mapped = special[rune];
      if (mapped == null) {
        throw StateError(
          'Символ U+${rune.toRadixString(16)} не входит в тестовый набор CP1252.',
        );
      }
      out.add(mapped);
    }
  }
  return Uint8List.fromList(out);
}

int? _cp1251Code(int rune) {
  if (rune < 0x80) return rune;
  if (rune >= 0x410 && rune <= 0x42F) return 0xC0 + (rune - 0x410);
  if (rune >= 0x430 && rune <= 0x44F) return 0xE0 + (rune - 0x430);
  const special = <int, int>{
    0x401: 0xA8,
    0x451: 0xB8,
    0x2014: 0x97,
    0x2013: 0x96,
    0x2026: 0x85,
    0x00AB: 0xAB,
    0x00BB: 0xBB,
    0x2116: 0xB9,
  };
  return special[rune];
}

Uint8List _encodeCp1251(String text) {
  final out = <int>[];
  for (final rune in text.runes) {
    final code = _cp1251Code(rune);
    if (code == null) {
      throw StateError(
        'Символ U+${rune.toRadixString(16)} не входит в тестовый набор CP1251.',
      );
    }
    out.add(code);
  }
  return Uint8List.fromList(out);
}

Uint8List _encodeBookText(String text, int codepage) {
  if (text.isEmpty) return Uint8List(0);
  return switch (codepage) {
    1251 => _encodeCp1251(text),
    1252 => _encodeCp1252(text),
    _ => Uint8List.fromList(utf8.encode(text)),
  };
}

(int, List<int>) _exthU32(int tag, int value) => (tag, _u32Bytes(value));

(int, List<int>) _exthStr(int tag, String value, {int codepage = 65001}) =>
    (tag, _encodeBookText(value, codepage));

Uint8List _pngBytes(int seed) => Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  seed & 0xFF,
  1,
  2,
  3,
]);

Uint8List _gifBytes(int seed) => Uint8List.fromList(<int>[
  0x47,
  0x49,
  0x46,
  0x38,
  0x39,
  0x61,
  seed & 0xFF,
  4,
  5,
]);

Uint8List _jpegBytes(int seed) =>
    Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, seed & 0xFF, 6, 7]);

class _MobiSpec {
  _MobiSpec({
    required this.textLength,
    required this.textRecordCount,
    this.compression = 1,
    this.encryption = 0,
    this.version = 6,
    this.codepage = 65001,
    this.title = '',
    this.firstImage = 0xFFFFFFFF,
    this.huffOffset = 0xFFFFFFFF,
    this.huffCount = 0,
    this.exth = const <(int, List<int>)>[],
    this.trailingFlags = 0,
    this.lastContent,
    this.fdstOffset = 0xFFFFFFFF,
    this.fdstFlowCount = 0,
    this.fragmentIndex = 0xFFFFFFFF,
    this.skeletonIndex = 0xFFFFFFFF,
  });

  final int textLength;
  final int textRecordCount;
  final int compression;
  final int encryption;
  final int version;
  final int codepage;
  final String title;
  final int firstImage;
  final int huffOffset;
  final int huffCount;
  final List<(int, List<int>)> exth;
  final int trailingFlags;
  final int? lastContent;
  final int fdstOffset;
  final int fdstFlowCount;
  final int fragmentIndex;
  final int skeletonIndex;
}

Uint8List _buildMobiRecord0(_MobiSpec spec) {
  final isKf8Header = spec.version >= 8;
  final headerLength = isKf8Header ? 264 : 232;
  final header = Uint8List(16 + headerLength);
  _putU16(header, 0, spec.compression);
  _putU32(header, 4, spec.textLength);
  _putU16(header, 8, spec.textRecordCount);
  _putU16(header, 10, 4096);
  _putU16(header, 12, spec.encryption);
  header.setRange(16, 20, ascii.encode('MOBI'));
  _putU32(header, 0x14, headerLength);
  _putU32(header, 0x18, 2);
  _putU32(header, 0x1C, spec.codepage);
  _putU32(header, 0x20, 12345);
  _putU32(header, 0x24, spec.version);
  _putU32(header, 0x50, 0xFFFFFFFF);
  _putU32(header, 0x5C, 0x0419);
  _putU32(header, 0x68, isKf8Header ? 8 : 6);
  _putU32(header, 0x6C, spec.firstImage);
  _putU32(header, 0x70, spec.huffOffset);
  _putU32(header, 0x74, spec.huffCount);
  _putU32(header, 0x80, spec.exth.isEmpty ? 0 : 0x40);
  _putU32(header, 0xA8, 0xFFFFFFFF);
  _putU32(header, 0xAC, 0xFFFFFFFF);
  _putU32(header, 0xB0, 0);
  _putU32(header, 0xB4, 0);
  if (isKf8Header) {
    _putU32(header, 0xC0, spec.fdstOffset);
    _putU32(header, 0xC4, spec.fdstFlowCount);
    _putU32(header, 0xF8, spec.fragmentIndex);
    _putU32(header, 0xFC, spec.skeletonIndex);
  } else {
    _putU16(header, 0xC0, 1);
    _putU16(header, 0xC2, spec.lastContent ?? 0xFFFF);
  }
  _putU32(header, 0xC8, 0xFFFFFFFF);
  _putU32(header, 0xCC, 0);
  _putU32(header, 0xD0, 0xFFFFFFFF);
  _putU32(header, 0xD4, 0);
  _putU32(header, 0xE0, 0xFFFFFFFF);
  _putU32(header, 0xE4, 0);
  _putU32(header, 0xE8, 0);
  _putU32(header, 0xEC, 0);
  _putU16(header, 0xF2, spec.trailingFlags);
  _putU32(header, 0xF4, 0xFFFFFFFF);
  if (isKf8Header) {
    _putU32(header, 0x104, 0xFFFFFFFF);
  }

  final tail = BytesBuilder(copy: false);
  if (spec.exth.isNotEmpty) {
    final body = BytesBuilder(copy: false);
    for (final entry in spec.exth) {
      final tag = entry.$1;
      final data = entry.$2;
      body.add(_u32Bytes(tag));
      body.add(_u32Bytes(data.length + 8));
      body.add(data);
    }
    final bodyBytes = body.takeBytes();
    final exth = BytesBuilder(copy: false);
    exth.add(ascii.encode('EXTH'));
    exth.add(_u32Bytes(12 + bodyBytes.length));
    exth.add(_u32Bytes(spec.exth.length));
    exth.add(bodyBytes);
    final exthBytes = exth.takeBytes();
    tail.add(exthBytes);
    final padding = (4 - (exthBytes.length % 4)) % 4;
    tail.add(Uint8List(padding));
  }
  final titleBytes = _encodeBookText(spec.title, spec.codepage);
  final titleOffset = 16 + headerLength + tail.length;
  _putU32(header, 0x54, titleOffset);
  _putU32(header, 0x58, titleBytes.length);
  final out = BytesBuilder(copy: false)
    ..add(header)
    ..add(tail.takeBytes());
  if (titleBytes.isNotEmpty) {
    out.add(titleBytes);
    out.add(<int>[0, 0]);
    final padding = (4 - ((titleBytes.length + 2) % 4)) % 4;
    out.add(Uint8List(padding));
  }
  return out.takeBytes();
}

Uint8List _buildPdb(
  List<Uint8List> records, {
  String name = 'Test Book',
  String typeCreator = 'BOOKMOBI',
}) {
  final count = records.length;
  final headerSize = 78 + count * 8 + 2;
  var total = headerSize;
  for (final record in records) {
    total += record.length;
  }
  final out = Uint8List(total);
  final nameBytes = _encodeCp1252(name);
  for (var i = 0; i < nameBytes.length && i < 32; i++) {
    out[i] = nameBytes[i];
  }
  for (var i = 0; i < 8; i++) {
    out[60 + i] = typeCreator.codeUnitAt(i);
  }
  _putU16(out, 76, count);
  var offset = headerSize;
  for (var i = 0; i < count; i++) {
    _putU32(out, 78 + i * 8, offset);
    offset += records[i].length;
  }
  var cursor = headerSize;
  for (final record in records) {
    out.setRange(cursor, cursor + record.length, record);
    cursor += record.length;
  }
  return out;
}

Uint8List _palmDocEncode(Uint8List input) {
  final out = <int>[];
  var i = 0;
  while (i < input.length) {
    var bestLength = 0;
    var bestDistance = 0;
    final maxLength = math.min(10, input.length - i);
    if (maxLength >= 3 && i > 0) {
      final maxDistance = math.min(i, 2047);
      for (var distance = 1; distance <= maxDistance; distance++) {
        var length = 0;
        while (length < maxLength &&
            input[i + length] == input[i + length - distance]) {
          length++;
        }
        if (length > bestLength) {
          bestLength = length;
          bestDistance = distance;
        }
      }
    }
    if (bestLength >= 3) {
      final pair = (bestDistance << 3) | (bestLength - 3);
      out.add(0x80 | ((pair >> 8) & 0x3F));
      out.add(pair & 0xFF);
      i += bestLength;
      continue;
    }
    final byte = input[i];
    if (byte == 0 || (byte >= 0x09 && byte <= 0x7F)) {
      out.add(byte);
      i++;
    } else {
      var run = 0;
      while (run < 8 && i + run < input.length) {
        final next = input[i + run];
        if (next == 0 || (next >= 0x09 && next <= 0x7F)) break;
        run++;
      }
      if (run == 0) {
        out.add(byte);
        i++;
      } else {
        out.add(run);
        for (var k = 0; k < run; k++) {
          out.add(input[i + k]);
        }
        i += run;
      }
    }
  }
  return Uint8List.fromList(out);
}

Uint8List _withTrailingEntries(Uint8List payload) {
  // flags = 0x03: multibyte-перекрытие (N=1) + один TBS-трейлер.
  return Uint8List.fromList(<int>[
    ...payload,
    0x58,
    0x01,
    0x54,
    0x42,
    0x53,
    0x84,
  ]);
}

Uint8List _buildHuffRecord() {
  const off1 = 24;
  const off2 = off1 + 1024;
  final out = Uint8List(off2 + 256);
  out.setRange(0, 4, ascii.encode('HUFF'));
  out[4] = 0;
  out[5] = 0;
  out[6] = 0;
  out[7] = 0x18;
  _putU32(out, 8, off1);
  _putU32(out, 12, off2);
  for (var i = 0; i < 256; i++) {
    var value = 9; // по умолчанию: codelen=9, term=false, maxcodeRaw=0
    if (i == 0x41) {
      value = (0x41 << 8) | 0x80 | 8;
    } else if (i == 0x42) {
      value = (0x43 << 8) | 0x80 | 8;
    }
    _putU32(out, off1 + i * 4, value);
  }
  // Таблица 2 (min/max) остаётся нулевой.
  return out;
}

Uint8List _buildCdicRecord(Uint8List phrase) {
  final out = BytesBuilder(copy: false);
  out.add(ascii.encode('CDIC'));
  out.add(<int>[0, 0, 0, 0x10]);
  out.add(_u32Bytes(2)); // phrases
  out.add(_u32Bytes(1)); // bits
  // Смещения относительно базы 16: entry0 = 4, entry1 = 7.
  out.add(_be16Bytes(4));
  out.add(_be16Bytes(7));
  // entry0: сжатая фраза (ссылка на entry1) — флаг 0.
  out.add(_be16Bytes(1));
  out.add(<int>[0x42]);
  // entry1: несжатая фраза — флаг 0x8000.
  out.add(_be16Bytes(0x8000 | phrase.length));
  out.add(phrase);
  return out.takeBytes();
}

List<int> _varint(int value) {
  if (value == 0) return <int>[0x80];
  final groups = <int>[];
  var current = value;
  while (current > 0) {
    groups.add(current & 0x7F);
    current >>= 7;
  }
  final out = <int>[];
  for (var i = groups.length - 1; i >= 0; i--) {
    var byte = groups[i];
    if (i == 0) byte |= 0x80;
    out.add(byte);
  }
  return out;
}

Uint8List _indxEntry({
  required String text,
  required List<int> controlBytes,
  required List<int> values,
}) {
  final textBytes = ascii.encode(text);
  final out = BytesBuilder(copy: false);
  out.add(<int>[textBytes.length]);
  out.add(textBytes);
  out.add(controlBytes);
  for (final value in values) {
    out.add(_varint(value));
  }
  return out.takeBytes();
}

Uint8List _buildIndxMain({
  required int indexCount,
  required int nctoc,
  required List<(int, int, int, int)> tags,
  int controlByteCount = 1,
}) {
  final header = Uint8List(56);
  header.setRange(0, 4, ascii.encode('INDX'));
  _putU32(header, 4, 56);
  _putU32(header, 24, indexCount);
  _putU32(header, 52, nctoc);
  final tagx = BytesBuilder(copy: false);
  tagx.add(ascii.encode('TAGX'));
  tagx.add(_u32Bytes(12 + tags.length * 4));
  tagx.add(_u32Bytes(controlByteCount));
  for (final tag in tags) {
    tagx.add(<int>[tag.$1, tag.$2, tag.$3, tag.$4]);
  }
  final out = BytesBuilder(copy: false)
    ..add(header)
    ..add(tagx.takeBytes());
  return out.takeBytes();
}

Uint8List _buildIndxData(List<Uint8List> entries) {
  final header = Uint8List(56);
  header.setRange(0, 4, ascii.encode('INDX'));
  _putU32(header, 4, 56);
  final entryBytes = BytesBuilder(copy: false);
  final positions = <int>[];
  var cursor = 56;
  for (final entry in entries) {
    positions.add(cursor);
    entryBytes.add(entry);
    cursor += entry.length;
  }
  final idxtPos = cursor;
  _putU32(header, 20, idxtPos);
  _putU32(header, 24, entries.length);
  final idxt = BytesBuilder(copy: false);
  idxt.add(ascii.encode('IDXT'));
  for (final position in positions) {
    idxt.add(_be16Bytes(position));
  }
  final out = BytesBuilder(copy: false)
    ..add(header)
    ..add(entryBytes.takeBytes())
    ..add(idxt.takeBytes());
  return out.takeBytes();
}

Uint8List _buildFdstRecord(List<int> starts) {
  final out = Uint8List(12 + starts.length * 8);
  out.setRange(0, 4, ascii.encode('FDST'));
  _putU32(out, 4, 12 + starts.length * 8);
  _putU32(out, 8, starts.length);
  for (var i = 0; i < starts.length; i++) {
    _putU32(out, 12 + i * 8, starts[i]);
    _putU32(out, 12 + i * 8 + 4, starts[i]);
  }
  return out;
}

int _indexOfBytes(Uint8List data, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= data.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (data[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

Uint8List _utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  group('MOBI6', () {
    test('без сжатия: EXTH, главы, картинки, обложка и round-trip', () {
      const html =
          '<html><head><title>Служебный заголовок</title>'
          '<guide><reference type="toc" filepos="0"/></guide></head>'
          '<body><h1>Глава 1</h1><p>Первый абзац.</p>'
          '<h1>Глава 2</h1><p>Второй абзац.</p>'
          '<img recindex="00001" alt="Рисунок"/></body></html>';
      final htmlBytes = _utf8Bytes(html);
      final image = _pngBytes(1);
      final cover = _gifBytes(2);
      final header = _buildMobiRecord0(
        _MobiSpec(
          textLength: htmlBytes.length,
          textRecordCount: 1,
          title: 'Книга MOBI',
          firstImage: 2,
          lastContent: 3,
          exth: <(int, List<int>)>[
            _exthStr(100, 'Иван Автор'),
            _exthStr(100, 'Пётр Соавтор'),
            _exthStr(101, 'Издательство'),
            _exthU32(201, 1),
            _exthStr(503, 'Новое название'),
            _exthStr(524, 'ru'),
          ],
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, htmlBytes, image, cover]),
        sourceName: 'sample.mobi',
      );

      expect(book.sourceFormat, 'mobi');
      expect(book.title, 'Новое название');
      expect(book.authors, <String>['Иван Автор', 'Пётр Соавтор']);
      expect(book.authorLine, 'Иван Автор, Пётр Соавтор');
      expect(book.language, 'ru');
      expect(book.chapters, hasLength(2));
      expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
        'Глава 1',
        'Глава 2',
      ]);

      final first = book.chapters[0];
      expect(first.html, contains('<p>Первый абзац.</p>'));
      expect(first.text, contains('Глава 1'));
      expect(first.text, contains('Первый абзац.'));
      expect(first.text, isNot(contains('Служебный заголовок')));
      expect(first.markdownBody, contains('# Глава 1'));
      expect(first.markdownBody, contains('Первый абзац.'));

      final second = book.chapters[1];
      expect(second.text, contains('Второй абзац.'));
      expect(second.text, contains('Рисунок'));
      expect(second.html, contains('src="images/image00002.png"'));
      expect(
        second.markdownBody,
        contains('![Рисунок](images/image00002.png)'),
      );

      expect(book.assets, hasLength(2));
      final pic = book.assets.firstWhere(
        (asset) => asset.path == 'images/image00002.png',
      );
      expect(pic.mediaType, 'image/png');
      expect(pic.bytes, image);
      expect(pic.isImage, isTrue);
      final coverAsset = book.assets.firstWhere(
        (asset) => asset.path == 'images/cover00003.gif',
      );
      expect(coverAsset.mediaType, 'image/gif');
      expect(coverAsset.bytes, cover);
      expect(book.coverAssetPath, 'images/cover00003.gif');
      expect(book.coverAsset?.path, 'images/cover00003.gif');

      final markdown = book.toMarkdown();
      expect(markdown, contains('# Новое название'));
      expect(markdown, contains('*Иван Автор, Пётр Соавтор*'));
      expect(markdown, contains('## Глава 1'));
      expect(markdown, contains('## Глава 2'));
      expect(markdown, contains('Первый абзац.'));
      expect(markdown, isNot(contains('Служебный заголовок')));

      final plain = book.toPlainText();
      expect(plain, contains('Новое название'));
      expect(plain, contains('Иван Автор, Пётр Соавтор'));
      expect(plain, contains('Первый абзац.'));
      expect(plain, contains('Второй абзац.'));

      final htmlOut = book.toHtml();
      expect(htmlOut, contains('<h1>Новое название</h1>'));
      expect(
        htmlOut,
        contains('<p class="authors">Иван Автор, Пётр Соавтор</p>'),
      );
      expect(htmlOut, contains('Первый абзац.'));

      final round = BookChapter.fromHtml(first.html!, title: first.title);
      expect(round.text, first.text);
      expect(round.markdownBody, first.markdownBody);
      expect(BookHtml.toMarkdown(first.html!), first.markdownBody);
      expect(BookHtml.toPlainText(first.html!), first.text);
    });

    test('изображения: JPEG, PNG, GIF, BMP и WebP', () {
      final htmlBytes = _utf8Bytes('<p>Картинки.</p>');
      final jpeg = _jpegBytes(1);
      final png = _pngBytes(2);
      final gif = _gifBytes(3);
      final bmp = Uint8List.fromList(<int>[0x42, 0x4D, 1, 2, 3, 4]);
      final webp = Uint8List.fromList(<int>[
        ...ascii.encode('RIFF'),
        1,
        2,
        3,
        4,
        ...ascii.encode('WEBP'),
        5,
      ]);
      final header = _buildMobiRecord0(
        _MobiSpec(
          textLength: htmlBytes.length,
          textRecordCount: 1,
          title: 'Форматы',
          firstImage: 2,
          lastContent: 6,
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, htmlBytes, jpeg, png, gif, bmp, webp]),
      );
      expect(book.assets, hasLength(5));
      expect(book.assets.map((asset) => asset.path).toList(), <String>[
        'images/image00002.jpg',
        'images/image00003.png',
        'images/image00004.gif',
        'images/image00005.bmp',
        'images/image00006.webp',
      ]);
      expect(book.assets.map((asset) => asset.mediaType).toList(), <String>[
        'image/jpeg',
        'image/png',
        'image/gif',
        'image/bmp',
        'image/webp',
      ]);
      expect(book.assets[0].bytes, jpeg);
      expect(book.assets[4].bytes, webp);
    });

    test('PalmDOC LZ77: обратные ссылки, хвостовые записи, cp1252', () {
      const html =
          '<html><body><h1>Hello</h1>'
          '<p>Hello Hello Hello — «citation»</p>'
          '<p>Repeat repeat repeat</p></body></html>';
      final textBytes = _encodeCp1252(html);
      final split = textBytes.length ~/ 2;
      final firstText = Uint8List.sublistView(textBytes, 0, split);
      final secondText = Uint8List.sublistView(textBytes, split);
      final firstCompressed = _palmDocEncode(firstText);
      final secondCompressed = _palmDocEncode(secondText);
      expect(firstCompressed.length, lessThan(firstText.length));
      expect(secondCompressed.length, lessThan(secondText.length));

      final header = _buildMobiRecord0(
        _MobiSpec(
          compression: 2,
          codepage: 1252,
          textLength: textBytes.length,
          textRecordCount: 2,
          trailingFlags: 0x03,
          title: 'Hello Book',
          exth: <(int, List<int>)>[
            _exthStr(100, 'Author — Name', codepage: 1252),
          ],
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[
          header,
          _withTrailingEntries(firstCompressed),
          _withTrailingEntries(secondCompressed),
        ]),
      );

      expect(book.title, 'Hello Book');
      expect(book.authors, <String>['Author — Name']);
      expect(book.chapters, hasLength(1));
      expect(book.chapters.single.title, 'Hello');
      expect(
        book.chapters.single.text,
        contains('Hello Hello Hello — «citation»'),
      );
      expect(book.chapters.single.text, contains('Repeat repeat repeat'));
      expect(book.chapters.single.text, isNot(contains('TBS')));
    });

    test('PalmDOC: перекрытие обратной ссылки и кодирование пробел+символ', () {
      // 0x41 = 'A'; 0x80 0x0A = backref distance=1 length=5; 0xC1 = ' A'.
      final compressed = Uint8List.fromList(<int>[0x41, 0x80, 0x0A, 0xC1]);
      final expected = Uint8List.fromList(<int>[
        0x41,
        0x41,
        0x41,
        0x41,
        0x41,
        0x41,
        0x20,
        0x41,
      ]);
      final header = _buildMobiRecord0(
        _MobiSpec(
          compression: 2,
          textLength: expected.length,
          textRecordCount: 1,
          title: 'LZ',
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, compressed]),
      );
      expect(book.chapters.single.text, 'AAAAAA A');
    });

    test('windows-1251: кириллица в тексте/EXTH, язык из locale, обрезка', () {
      const html = '<html><body><p>Привет, мир!</p></body></html>';
      final htmlBytes = _encodeCp1251(html);
      final recordWithGarbage = Uint8List.fromList(<int>[
        ...htmlBytes,
        ...ascii.encode('ZZZZ'),
      ]);
      final header = _buildMobiRecord0(
        _MobiSpec(
          codepage: 1251,
          textLength: htmlBytes.length,
          textRecordCount: 1,
          title: 'Русская книга',
          exth: <(int, List<int>)>[
            _exthStr(100, 'Иван Петров', codepage: 1251),
          ],
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, recordWithGarbage]),
      );
      expect(book.title, 'Русская книга');
      expect(book.authors, <String>['Иван Петров']);
      expect(book.language, 'ru');
      expect(book.chapters.single.text, 'Привет, мир!');
      expect(book.toPlainText(), isNot(contains('ZZZZ')));
    });

    test('заголовок из PDB/sourceName, глава без заголовков', () {
      const html = '<p>Просто текст без заголовков.</p>';
      final htmlBytes = _utf8Bytes(html);
      final header = _buildMobiRecord0(
        _MobiSpec(textLength: htmlBytes.length, textRecordCount: 1),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, htmlBytes], name: 'Base Name'),
      );
      expect(book.title, 'Base Name');
      expect(book.chapters, hasLength(1));
      expect(book.chapters.single.title, 'Base Name');
      expect(book.chapters.single.text, 'Просто текст без заголовков.');

      final bookFromSource = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, htmlBytes], name: ''),
        sourceName: 'dir/book.azw',
      );
      expect(bookFromSource.title, 'book');
      expect(bookFromSource.chapters.single.title, 'book');
    });

    test('mbp:pagebreak делит главы, заголовок из EXTH', () {
      const html = '<p>Первая часть.</p><mbp:pagebreak/><p>Вторая часть.</p>';
      final htmlBytes = _utf8Bytes(html);
      final header = _buildMobiRecord0(
        _MobiSpec(
          textLength: htmlBytes.length,
          textRecordCount: 1,
          exth: <(int, List<int>)>[_exthStr(503, 'Разделы')],
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, htmlBytes]),
      );
      expect(book.chapters, hasLength(2));
      expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
        'Разделы',
        'Текст',
      ]);
      expect(book.chapters[0].text, 'Первая часть.');
      expect(book.chapters[1].text, 'Вторая часть.');
    });

    test('HUFF/CDIC: таблицы HUFF/CDIC и рекурсивный словарь', () {
      const phrase = '<h1>HUFF</h1><p>Сжатый текст.</p>';
      final phraseBytes = _utf8Bytes(phrase);
      final huff = _buildHuffRecord();
      final cdic = _buildCdicRecord(phraseBytes);
      final header = _buildMobiRecord0(
        _MobiSpec(
          compression: 17480,
          textLength: phraseBytes.length,
          textRecordCount: 1,
          huffOffset: 2,
          huffCount: 2,
          title: 'HUFF книга',
        ),
      );
      final textRecord = Uint8List.fromList(<int>[0x41]);
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, textRecord, huff, cdic]),
      );
      expect(book.title, 'HUFF книга');
      expect(book.chapters.single.title, 'HUFF');
      expect(book.chapters.single.text, contains('Сжатый текст.'));
    });

    test('HUFF/CDIC: отсутствие таблиц и повреждённый HUFF отклоняются', () {
      final noTablesHeader = _buildMobiRecord0(
        _MobiSpec(
          compression: 17480,
          textLength: 4,
          textRecordCount: 1,
          title: 'No Huff',
        ),
      );
      expect(
        () => MobiReader.readBytes(
          _buildPdb(<Uint8List>[
            noTablesHeader,
            Uint8List.fromList(<int>[0x41]),
          ]),
        ),
        throwsA(
          isA<BookFormatException>().having(
            (error) => error.message,
            'message',
            contains('HUFF/CDIC'),
          ),
        ),
      );

      final badTablesHeader = _buildMobiRecord0(
        _MobiSpec(
          compression: 17480,
          textLength: 4,
          textRecordCount: 1,
          huffOffset: 2,
          huffCount: 2,
          title: 'Bad Huff',
        ),
      );
      final bad = Uint8List.fromList(ascii.encode('BAD!'));
      expect(
        () => MobiReader.readBytes(
          _buildPdb(<Uint8List>[
            badTablesHeader,
            Uint8List.fromList(<int>[0x41]),
            bad,
            bad,
          ]),
        ),
        throwsA(isA<BookFormatException>()),
      );
    });

    test('PalmDOC (TEXtREAd): чтение без MOBI-заголовка', () {
      const html = '<p>Старый PalmDOC текст.</p>';
      final htmlBytes = _utf8Bytes(html);
      final record0 = Uint8List(16);
      _putU16(record0, 0, 1);
      _putU32(record0, 4, htmlBytes.length);
      _putU16(record0, 8, 1);
      _putU16(record0, 10, 4096);
      final book = MobiReader.readBytes(
        _buildPdb(
          <Uint8List>[record0, htmlBytes],
          name: 'PalmDoc Book',
          typeCreator: 'TEXtREAd',
        ),
      );
      expect(book.sourceFormat, 'palmdoc');
      expect(book.title, 'PalmDoc Book');
      expect(book.chapters.single.text, 'Старый PalmDOC текст.');
    });

    test(
      'ошибки: пустой файл, сигнатура, DRM, сжатие, битый PalmDOC, обрезка',
      () {
        expect(
          () => MobiReader.readBytes(Uint8List(0)),
          throwsA(
            isA<BookFormatException>().having(
              (error) => error.message,
              'message',
              contains('пуст'),
            ),
          ),
        );
        expect(
          () => MobiReader.readBytes(
            Uint8List.fromList(List<int>.filled(100, 0)),
          ),
          throwsA(isA<BookFormatException>()),
        );
        expect(
          () => MobiReader.readBytes(
            _buildPdb(<Uint8List>[Uint8List(16)], typeCreator: 'TPZ0TPZ0'),
          ),
          throwsA(
            isA<BookFormatException>().having(
              (error) => error.message,
              'message',
              contains('Topaz'),
            ),
          ),
        );

        final htmlBytes = _utf8Bytes('<p>Текст</p>');
        final drmHeader = _buildMobiRecord0(
          _MobiSpec(
            textLength: htmlBytes.length,
            textRecordCount: 1,
            encryption: 2,
          ),
        );
        expect(
          () => MobiReader.readBytes(
            _buildPdb(<Uint8List>[drmHeader, htmlBytes]),
          ),
          throwsA(
            isA<BookFormatException>().having(
              (error) => error.message,
              'message',
              contains('DRM'),
            ),
          ),
        );

        final badCompressionHeader = _buildMobiRecord0(
          _MobiSpec(
            compression: 99,
            textLength: htmlBytes.length,
            textRecordCount: 1,
          ),
        );
        expect(
          () => MobiReader.readBytes(
            _buildPdb(<Uint8List>[badCompressionHeader, htmlBytes]),
          ),
          throwsA(
            isA<BookFormatException>().having(
              (error) => error.message,
              'message',
              contains('сжат'),
            ),
          ),
        );

        final brokenPalmHeader = _buildMobiRecord0(
          _MobiSpec(compression: 2, textLength: 4, textRecordCount: 1),
        );
        expect(
          () => MobiReader.readBytes(
            _buildPdb(<Uint8List>[
              brokenPalmHeader,
              Uint8List.fromList(<int>[0x80, 0x00]),
            ]),
          ),
          throwsA(isA<BookFormatException>()),
        );

        final validHeader = _buildMobiRecord0(
          _MobiSpec(
            textLength: htmlBytes.length,
            textRecordCount: 1,
            title: 'Книга',
          ),
        );
        final valid = _buildPdb(<Uint8List>[validHeader, htmlBytes]);
        for (var cut = 0; cut < valid.length; cut++) {
          try {
            MobiReader.readBytes(Uint8List.sublistView(valid, 0, cut));
          } on BookFormatException {
            // Ожидаемая ошибка формата на обрезанном файле.
          } catch (error) {
            fail('Обрезка до $cut байт бросила ${error.runtimeType}: $error');
          }
        }
      },
    );

    test('MobiReader.read: чтение файла и ошибка отсутствия', () async {
      final sandbox = await Directory.systemTemp.createTemp(
        'omniforge_mobi_test_',
      );
      try {
        final missing = File(p.join(sandbox.path, 'missing.mobi'));
        await expectLater(
          MobiReader.read(missing),
          throwsA(
            isA<BookFormatException>().having(
              (error) => error.message,
              'message',
              contains('не найден'),
            ),
          ),
        );
        const html = '<h1>Файл</h1><p>Текст из файла.</p>';
        final htmlBytes = _utf8Bytes(html);
        final header = _buildMobiRecord0(
          _MobiSpec(
            textLength: htmlBytes.length,
            textRecordCount: 1,
            title: 'Книга из файла',
          ),
        );
        final file = File(p.join(sandbox.path, 'book.mobi'));
        await file.writeAsBytes(
          _buildPdb(<Uint8List>[header, htmlBytes]),
          flush: true,
        );
        final book = await MobiReader.read(file);
        expect(book.title, 'Книга из файла');
        expect(book.chapters.single.title, 'Файл');
        expect(book.chapters.single.text, contains('Текст из файла.'));
      } finally {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      }
    });
  });

  group('KF8 / AZW3', () {
    test('чистый KF8: FDST, SKEL/FRAG, главы, картинка и обложка', () {
      const skeleton0Text =
          '<html><head><title>Часть 1</title></head><body>'
          '<h1>KF8 глава 1</h1><p></p></body></html>';
      final skeleton0 = _utf8Bytes(skeleton0Text);
      final fragment0 = _utf8Bytes('Фрагмент из индекса.');
      final insertByteIndex = _indexOfBytes(skeleton0, utf8.encode('</p>'));
      expect(insertByteIndex, greaterThan(0));
      const skeleton1Text =
          '<html><head><title>Часть 2</title></head><body>'
          '<h2>KF8 глава 2</h2><p>Вторая часть.</p></body></html>';
      final skeleton1 = _utf8Bytes(skeleton1Text);
      final skeleton1Start = skeleton0.length + fragment0.length;
      final flow0Builder = BytesBuilder(copy: false)
        ..add(skeleton0)
        ..add(fragment0)
        ..add(skeleton1);
      final flow0 = flow0Builder.takeBytes();
      final flow1 = _utf8Bytes(
        '<style type="text/css">p { color: red; }</style>',
      );
      final rawMl = Uint8List.fromList(<int>[...flow0, ...flow1]);

      final skelTags = <(int, int, int, int)>[(1, 1, 0x01, 0), (6, 2, 0x02, 0)];
      final skelMain = _buildIndxMain(indexCount: 1, nctoc: 0, tags: skelTags);
      final skelData = _buildIndxData(<Uint8List>[
        _indxEntry(
          text: 'part0000.xhtml',
          controlBytes: <int>[0x03],
          values: <int>[1, 0, skeleton0.length],
        ),
        _indxEntry(
          text: 'part0001.xhtml',
          controlBytes: <int>[0x03],
          values: <int>[0, skeleton1Start, skeleton1.length],
        ),
      ]);

      final fragTags = <(int, int, int, int)>[
        (2, 1, 0x01, 0),
        (3, 1, 0x02, 0),
        (4, 1, 0x04, 0),
        (6, 2, 0x08, 0),
      ];
      final fragMain = _buildIndxMain(indexCount: 1, nctoc: 1, tags: fragTags);
      final fragData = _buildIndxData(<Uint8List>[
        _indxEntry(
          text: '$insertByteIndex',
          controlBytes: <int>[0x0F],
          values: <int>[0, 0, 1, skeleton0.length, fragment0.length],
        ),
      ]);
      final ctocName = ascii.encode('0000000000000000');
      final ctocRecord = Uint8List.fromList(<int>[
        ..._varint(ctocName.length),
        ...ctocName,
        0,
      ]);

      final fdst = _buildFdstRecord(<int>[0, flow0.length]);
      final image = _pngBytes(9);
      final header = _buildMobiRecord0(
        _MobiSpec(
          version: 8,
          textLength: rawMl.length,
          textRecordCount: 1,
          title: 'KF8 книга',
          firstImage: 8,
          fdstOffset: 2,
          fdstFlowCount: 2,
          fragmentIndex: 5,
          skeletonIndex: 3,
          exth: <(int, List<int>)>[
            _exthStr(100, 'KF8 Автор'),
            _exthU32(201, 0),
            _exthStr(524, 'ru'),
          ],
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[
          header,
          rawMl,
          fdst,
          skelMain,
          skelData,
          fragMain,
          fragData,
          ctocRecord,
          image,
        ]),
      );

      expect(book.sourceFormat, 'azw3');
      expect(book.title, 'KF8 книга');
      expect(book.authors, <String>['KF8 Автор']);
      expect(book.language, 'ru');
      expect(book.chapters, hasLength(2));
      expect(book.chapters.map((chapter) => chapter.title).toList(), <String>[
        'KF8 глава 1',
        'KF8 глава 2',
      ]);
      expect(book.chapters[0].html, contains('<p>Фрагмент из индекса.</p>'));
      expect(book.chapters[0].text, contains('Фрагмент из индекса.'));
      expect(book.chapters[1].text, contains('Вторая часть.'));
      final fullText = book.toPlainText();
      expect(fullText, isNot(contains('color: red')));
      expect(fullText, isNot(contains('Часть 1')));
      expect(book.assets, hasLength(1));
      expect(book.coverAssetPath, 'images/cover00008.png');
      expect(book.coverAsset?.bytes, image);
      expect(book.coverAsset?.mediaType, 'image/png');
    });

    test('комбинированный MOBI6 + KF8: BOUNDARY, EXTH 121, KF8-секция', () {
      const mobi6Html =
          '<html><body><h1>MOBI6 глава</h1>'
          '<p>Старый текст.</p></body></html>';
      final mobi6Bytes = _utf8Bytes(mobi6Html);
      final mobi6Header = _buildMobiRecord0(
        _MobiSpec(
          textLength: mobi6Bytes.length,
          textRecordCount: 1,
          title: 'MOBI6 книга',
          exth: <(int, List<int>)>[_exthU32(121, 3)],
        ),
      );
      const kf8Html =
          '<html><body><h1>KF8 глава</h1><p>Новый текст.</p>'
          '<img src="kindle:embed:00001?mime=image/png" alt="KF8 рисунок"/>'
          '</body></html>';
      final kf8Bytes = _utf8Bytes(kf8Html);
      final kf8Header = _buildMobiRecord0(
        _MobiSpec(
          version: 8,
          textLength: kf8Bytes.length,
          textRecordCount: 1,
          title: 'KF8 книга',
          firstImage: 2,
          exth: <(int, List<int>)>[
            _exthStr(100, 'KF8 Автор'),
            _exthU32(201, 1),
            _exthStr(524, 'ru'),
          ],
        ),
      );
      final image = _pngBytes(5);
      final cover = _gifBytes(6);
      final boundary = Uint8List.fromList(ascii.encode('BOUNDARY'));
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[
          mobi6Header,
          mobi6Bytes,
          boundary,
          kf8Header,
          kf8Bytes,
          image,
          cover,
        ]),
        sourceName: 'combined.mobi',
      );

      expect(book.sourceFormat, 'azw3');
      expect(book.title, 'KF8 книга');
      expect(book.authors, <String>['KF8 Автор']);
      expect(book.chapters, hasLength(1));
      expect(book.chapters.single.title, 'KF8 глава');
      expect(book.chapters.single.text, contains('Новый текст.'));
      expect(book.chapters.single.text, isNot(contains('Старый текст.')));
      expect(
        book.chapters.single.html,
        contains('src="images/image00005.png"'),
      );
      expect(book.assets, hasLength(2));
      expect(
        book.assets.map((asset) => asset.path),
        containsAll(<String>['images/image00005.png', 'images/cover00006.gif']),
      );
      expect(book.coverAssetPath, 'images/cover00006.gif');
      expect(book.coverAsset?.bytes, cover);
    });

    test('комбинированный файл: битая KF8-секция → fallback на MOBI6', () {
      const mobi6Html =
          '<html><body><h1>MOBI6 глава</h1>'
          '<p>Старый текст.</p></body></html>';
      final mobi6Bytes = _utf8Bytes(mobi6Html);
      final mobi6Header = _buildMobiRecord0(
        _MobiSpec(
          textLength: mobi6Bytes.length,
          textRecordCount: 1,
          title: 'MOBI6 книга',
        ),
      );
      final kf8Header = _buildMobiRecord0(
        _MobiSpec(
          version: 8,
          compression: 99,
          textLength: 4,
          textRecordCount: 1,
          title: 'BROKEN KF8',
        ),
      );
      final boundary = Uint8List.fromList(ascii.encode('BOUNDARY'));
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[
          mobi6Header,
          mobi6Bytes,
          boundary,
          kf8Header,
          Uint8List.fromList(<int>[1, 2, 3, 4]),
        ]),
      );
      expect(book.sourceFormat, 'mobi');
      expect(book.title, 'MOBI6 книга');
      expect(book.chapters.single.title, 'MOBI6 глава');
      expect(book.chapters.single.text, contains('Старый текст.'));
    });

    test('чистый KF8 без индексов: FDST отделяет CSS-поток', () {
      const html =
          '<html><body><h1>Глава FDST</h1>'
          '<p>Основной поток.</p></body></html>';
      final flow0 = _utf8Bytes(html);
      final flow1 = _utf8Bytes(
        '<style type="text/css">p { color: blue; }</style>',
      );
      final rawMl = Uint8List.fromList(<int>[...flow0, ...flow1]);
      final fdst = _buildFdstRecord(<int>[0, flow0.length]);
      final header = _buildMobiRecord0(
        _MobiSpec(
          version: 8,
          textLength: rawMl.length,
          textRecordCount: 1,
          title: 'FDST книга',
          fdstOffset: 2,
          fdstFlowCount: 2,
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, rawMl, fdst]),
      );
      expect(book.chapters.single.title, 'Глава FDST');
      expect(book.chapters.single.text, contains('Основной поток.'));
      expect(book.toPlainText(), isNot(contains('color: blue')));
    });

    test('KF8: повреждённый INDX не роняет чтение (fallback на поток 0)', () {
      const html =
          '<html><body><h1>Глава без индекса</h1>'
          '<p>Текст остаётся доступным.</p></body></html>';
      final rawMl = _utf8Bytes(html);
      final brokenIndex = Uint8List.fromList(ascii.encode('NOT-AN-INDEX'));
      final header = _buildMobiRecord0(
        _MobiSpec(
          version: 8,
          textLength: rawMl.length,
          textRecordCount: 1,
          title: 'Битый индекс',
          skeletonIndex: 2,
          fragmentIndex: 3,
        ),
      );
      final book = MobiReader.readBytes(
        _buildPdb(<Uint8List>[header, rawMl, brokenIndex, brokenIndex]),
      );
      expect(book.chapters.single.title, 'Глава без индекса');
      expect(book.chapters.single.text, contains('Текст остаётся доступным.'));
    });
  });
}
