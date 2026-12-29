import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/mail_charset.dart';
import 'package:omniforge/core/mail/mail_rtf.dart';

void _writeU32(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >> 8) & 0xFF;
  data[offset + 2] = (value >> 16) & 0xFF;
  data[offset + 3] = (value >> 24) & 0xFF;
}

Uint8List _wrapCompressed(
  List<int> contents,
  int rawSize, {
  String type = 'LZFu',
  int? compressedSize,
}) {
  final out = Uint8List(16 + contents.length);
  _writeU32(out, 0, compressedSize ?? contents.length + 12);
  _writeU32(out, 4, rawSize);
  out.setRange(8, 12, ascii.encode(type));
  _writeU32(out, 12, 0);
  out.setRange(16, 16 + contents.length, contents);
  return out;
}

/// Строит валидный LZFu-поток только из литералов (control byte = 0 на
/// каждые 8 байт).
List<int> compressRtfLiterals(List<int> raw) {
  final contents = <int>[];
  for (var i = 0; i < raw.length; i += 8) {
    contents.add(0);
    final end = i + 8 > raw.length ? raw.length : i + 8;
    contents.addAll(raw.sublist(i, end));
  }
  return _wrapCompressed(contents, raw.length);
}

String cp1251RtfEscape(String text) {
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    if (rune < 0x80) {
      buffer.writeCharCode(rune);
    } else {
      final index = MailCharset.cp1251High.indexOf(rune);
      final byte = index >= 0 ? 0x80 + index : 0x3F;
      buffer
        ..write(r"\'")
        ..write(byte.toRadixString(16).padLeft(2, '0'));
    }
  }
  return buffer.toString();
}

void main() {
  group('CompressedRtfCodec', () {
    test('LZFu из литералов и MELA (несжатый)', () {
      final raw = utf8.encode(r'{\rtf1\ansi\pard test}');
      final compressed = compressRtfLiterals(raw);
      expect(CompressedRtfCodec.isRawRtf(compressed), isFalse);
      expect(CompressedRtfCodec.decompress(compressed), raw);

      final uncompressed = _wrapCompressed(raw, raw.length, type: 'MELA');
      expect(CompressedRtfCodec.decompress(uncompressed), raw);

      expect(
        CompressedRtfCodec.isRawRtf(utf8.encode(r'  {\rtf1\ansi}')),
        isTrue,
      );
      expect(
        CompressedRtfCodec.isRawRtf(<int>[
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('{\\rtf1'),
        ]),
        isTrue,
      );
    });

    test('LZFu: ссылка на начальный словарь и запись в словарь', () {
      // control 0x04: бит 0 — литерал 'A', бит 1 — литерал 'B',
      // бит 2 — ссылка token=0x0CF0 (offset 207, length 2) → 'AB'.
      final contents = <int>[0x04, 0x41, 0x42, 0x0C, 0xF0];
      final stream = _wrapCompressed(contents, 4);
      expect(utf8.decode(CompressedRtfCodec.decompress(stream)), 'ABAB');

      // Ссылка на начало начального словаря (offset 0, length 4): "{\rt".
      final refInit = _wrapCompressed(<int>[0x01, 0x00, 0x02], 4);
      expect(utf8.decode(CompressedRtfCodec.decompress(refInit)), r'{\rt');
    });

    test('ошибки: короткий поток, тип, обрезание, чрезмерный размер', () {
      expect(
        () => CompressedRtfCodec.decompress(const <int>[]),
        throwsA(isA<RtfDecodeException>()),
      );
      expect(
        () => CompressedRtfCodec.decompress(List<int>.filled(15, 0)),
        throwsA(isA<RtfDecodeException>()),
      );
      final badType = _wrapCompressed(<int>[0], 1, type: 'XXXX');
      expect(
        () => CompressedRtfCodec.decompress(badType),
        throwsA(isA<RtfDecodeException>()),
      );
      final truncated = _wrapCompressed(<int>[0, 0x41], 1, compressedSize: 100);
      expect(
        () => CompressedRtfCodec.decompress(truncated),
        throwsA(isA<RtfDecodeException>()),
      );
      final tooBig = Uint8List(16);
      _writeU32(tooBig, 0, 12);
      _writeU32(tooBig, 4, 0x7FFFFFFF);
      tooBig.setRange(8, 12, ascii.encode('LZFu'));
      expect(
        () => CompressedRtfCodec.decompress(tooBig),
        throwsA(isA<RtfDecodeException>()),
      );
      final badToken = _wrapCompressed(<int>[0x01, 0x0C], 4);
      expect(
        () => CompressedRtfCodec.decompress(badToken),
        throwsA(isA<RtfDecodeException>()),
      );
    });
  });

  group('RtfParser', () {
    test('compressed RTF и обычный RTF: текст и HTML', () {
      final rtf =
          r'{\rtf1\ansi\ansicpg1251\pard\plain\fs24 '
          '${cp1251RtfEscape('Привет')} \\b '
          '${cp1251RtfEscape('мир')}\\b0\\par}';
      final bytes = latin1.encode(rtf);
      final compressed = compressRtfLiterals(bytes);
      final doc = RtfParser.parseCompressed(compressed);
      expect(doc.plainText, 'Привет мир');
      expect(doc.html, contains('<p>'));
      expect(doc.html, contains('<strong>мир</strong>'));

      final rawDoc = RtfParser.parseCompressed(bytes);
      expect(rawDoc.plainText, doc.plainText);
      expect(rawDoc.html, doc.html);
      expect(RtfParser.toPlainText(bytes), doc.plainText);
      expect(RtfParser.toHtml(bytes), doc.html);
    });

    test(
      'параграфы, заголовки, жирный/курсив, \\par/\\line/\\tab, \\\'hh, \\uN, '
      'невидимые группы и экранирование',
      () {
        final rtf = StringBuffer()
          ..write(r'{\rtf1\ansi\ansicpg1251\deff0')
          ..write(r'{\fonttbl{\f0\fnil Arial;}}')
          ..write(r'{\colortbl;\red255\green0\blue0;}')
          ..write(r'{\stylesheet{\s0 Normal;}{\s1 Heading 1;}}')
          ..write(r'{\info{\title ')
          ..write(cp1251RtfEscape('Скрытый заголовок'))
          ..write(r'}}')
          ..write(r'{\*\generator OmniTest;}')
          ..write(r'\pard\plain\f0\fs24 ')
          ..write(cp1251RtfEscape('Привет'))
          ..write(r' \b ')
          ..write(cp1251RtfEscape('жирный'))
          ..write(r'\b0  ')
          ..write(cp1251RtfEscape('и'))
          ..write(r' {\i ')
          ..write(cp1251RtfEscape('курсив'))
          ..write(r'}.\par')
          ..write(r'\pard\plain\fs32\b ')
          ..write(cp1251RtfEscape('Заголовок'))
          ..write(r'\par')
          ..write(
            r'\pard\plain\fs24 \u1055?\u1088?\u1080?\u1074?\u1077?\u1090?',
          )
          ..write(cp1251RtfEscape(' и '))
          ..write(r'\u-64511?\par')
          ..write(r'\pard\plain\fs24 ')
          ..write(cp1251RtfEscape('Строка 1'))
          ..write(r'\line ')
          ..write(cp1251RtfEscape('Строка 2'))
          ..write(r'\tab ')
          ..write(cp1251RtfEscape('Таб'))
          ..write(r'\par')
          ..write(r'\pard\plain\fs24 a < b & c\par')
          ..write(r'{\field{\*\fldinst{HYPERLINK "https://example.ru"}}')
          ..write(r'{\fldrslt ')
          ..write(cp1251RtfEscape('ссылка'))
          ..write(r'}}\par')
          ..write(r'{\pict\bin4 ')
          ..writeCharCode(0x7D)
          ..writeCharCode(0x00)
          ..write('xy')
          ..write('}')
          ..write(cp1251RtfEscape('После картинки'))
          ..write(r'\par}');
        final bytes = latin1.encode(rtf.toString());
        final doc = RtfParser.parseBytes(bytes);

        expect(doc.plainText, contains('Привет жирный и курсив.'));
        expect(doc.plainText, contains('Заголовок'));
        expect(doc.plainText, contains('Привет и Ё'));
        expect(doc.plainText, contains('Строка 1\nСтрока 2\tТаб'));
        expect(doc.plainText, contains('a < b & c'));
        expect(doc.plainText, contains('ссылка'));
        expect(doc.plainText, contains('После картинки'));
        for (final hidden in <String>[
          'Arial',
          'Скрытый заголовок',
          'OmniTest',
          'HYPERLINK',
          'https://example.ru',
          'xy',
        ]) {
          expect(doc.plainText, isNot(contains(hidden)), reason: hidden);
          expect(doc.html, isNot(contains(hidden)), reason: hidden);
        }

        expect(doc.html, contains('<p>'));
        expect(doc.html, contains('<strong>жирный</strong>'));
        expect(doc.html, contains('<em>курсив</em>'));
        expect(doc.html, contains('<h2>Заголовок</h2>'));
        expect(doc.html, contains('Строка 1<br>Строка 2&#9;Таб'));
        expect(doc.html, contains('a &lt; b &amp; c'));
        expect(doc.html, contains('ссылка'));
        expect(doc.html, contains('После картинки'));
      },
    );

    test('группы, вложенные стили, \\ucN, скрытый текст и fallback', () {
      final rtf = StringBuffer()
        ..write(r'{\rtf1\ansi\uc2\u1055??\u1080?? visible ')
        ..write(r'{\b ')
        ..write(cp1251RtfEscape('жирный'))
        ..write(r' {\i ')
        ..write(cp1251RtfEscape('курсив'))
        ..write(r'} ')
        ..write(cp1251RtfEscape('снова'))
        ..write(r'} {\v ')
        ..write(cp1251RtfEscape('скрыто'))
        ..write(r'}\v0 ')
        ..write(cp1251RtfEscape('конец'))
        ..write('}');
      final doc = RtfParser.parseBytes(latin1.encode(rtf.toString()));
      expect(doc.plainText, contains('Пи visible'));
      expect(doc.plainText, contains('жирный курсив снова'));
      expect(doc.plainText, contains('конец'));
      expect(doc.plainText, isNot(contains('скрыто')));
      expect(doc.html, contains('<em>курсив</em>'));
      expect(doc.html, contains('<strong>'));

      final noFallback = RtfParser.parseBytes(
        latin1.encode(r'{\rtf1\ansi\uc0\u1040x}'),
      );
      expect(noFallback.plainText, 'Аx');

      final escapes = RtfParser.parseBytes(
        latin1.encode(r'{\rtf1\ansi a \{ b \} c \\ d \~ e \_ f}'),
      );
      expect(escapes.plainText, contains(r'a { b } c \ d'));
      expect(escapes.plainText, contains('\u00A0'));
      expect(escapes.plainText, contains('e - f'));

      final encapsulated = RtfParser.parseBytes(
        latin1.encode(r'{\rtf1\ansi plain \htmlrtf <b>html</b>\htmlrtf0 tail}'),
      );
      expect(encapsulated.plainText, 'plain tail');
      expect(encapsulated.plainText, isNot(contains('<b>')));
    });

    test('устойчивость к пустому и битому RTF', () {
      expect(RtfParser.parseBytes(const <int>[]).plainText, '');
      expect(RtfParser.parseBytes(const <int>[]).html, '');
      final brokenRtf =
          '{\\rtf1\\ansi ${cp1251RtfEscape('незакрытая')} '
          '{${cp1251RtfEscape('группа')} \\b ${cp1251RtfEscape('текст')} \\';
      final broken = RtfParser.parseBytes(latin1.encode(brokenRtf));
      expect(broken.plainText, contains('незакрытая'));
      expect(broken.plainText, contains('текст'));
      expect(
        () => RtfParser.parseCompressed(utf8.encode('не rtf')),
        throwsA(isA<RtfDecodeException>()),
      );
    });
  });
}
