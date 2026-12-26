import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/text_encoding.dart';

List<int> _hex(String bytes) {
  final parts = bytes.trim().split(RegExp(r'\s+'));
  return parts.map((part) => int.parse(part, radix: 16)).toList();
}

void main() {
  const greeting = 'Привет, мир! Ёжик №1';
  const russianText = 'Русский текст';
  const longSentence =
      'Съешь же ещё этих мягких французских булок, да выпей чаю!';

  test('TextEncodingKind: алиасы имён и id', () {
    expect(TextEncodingKind.tryParse('UTF-8'), TextEncodingKind.utf8);
    expect(TextEncodingKind.tryParse('utf8'), TextEncodingKind.utf8);
    expect(TextEncodingKind.tryParse('utf-8-bom'), TextEncodingKind.utf8Bom);
    expect(TextEncodingKind.tryParse('cp1251'), TextEncodingKind.windows1251);
    expect(
      TextEncodingKind.tryParse('windows-1251'),
      TextEncodingKind.windows1251,
    );
    expect(TextEncodingKind.tryParse('CP866'), TextEncodingKind.cp866);
    expect(TextEncodingKind.tryParse('KOI8-R'), TextEncodingKind.koi8r);
    expect(TextEncodingKind.tryParse('iso_8859_5'), TextEncodingKind.iso88595);
    expect(TextEncodingKind.tryParse('utf-16le'), TextEncodingKind.utf16Le);
    expect(TextEncodingKind.tryParse('utf-16-be'), TextEncodingKind.utf16Be);
    expect(TextEncodingKind.tryParse('cp1252'), isNull);
    expect(
      () => TextEncodingKind.parse('неизвестная'),
      throwsA(isA<TextEncodingException>()),
    );
    for (final kind in TextEncodingKind.values) {
      expect(TextEncodingKind.tryParse(kind.id), kind);
      expect(TextEncodingKind.tryParse(kind.displayName), kind);
    }
  });

  test('Однобайтовые таблицы: взаимно-однозначные 256 байт', () {
    for (final kind in <TextEncodingKind>[
      TextEncodingKind.windows1251,
      TextEncodingKind.cp866,
      TextEncodingKind.koi8r,
      TextEncodingKind.iso88595,
    ]) {
      final seen = <int>{};
      for (var byte = 0; byte < 256; byte++) {
        final text = decodeBytes(<int>[byte], encoding: kind).text;
        expect(text.runes.length, 1, reason: '$kind байт $byte');
        final rune = text.runes.first;
        expect(rune, isNot(0xFFFD), reason: '$kind байт $byte');
        expect(seen.add(rune), isTrue, reason: '$kind байт $byte дубликат');
        expect(encodeText(text, kind), <int>[
          byte,
        ], reason: 'Обратимость $kind байта $byte');
      }
      // ASCII-часть совпадает у всех кодовых страниц.
      expect(
        decodeBytes(ascii.encode('Hello, 123!'), encoding: kind).text,
        'Hello, 123!',
      );
    }
  });

  test('CP1251: конкретные байты и round-trip', () {
    final expected = _hex(
      'CF F0 E8 E2 E5 F2 2C 20 EC E8 F0 21 20 A7 E6 E8 EA 20 B9 31',
    );
    expect(encodeText(greeting, TextEncodingKind.windows1251), expected);
    expect(
      decodeBytes(expected, encoding: TextEncodingKind.windows1251).text,
      greeting,
    );
    expect(detectEncoding(expected), TextEncodingKind.windows1251);

    final russian = _hex('D0 F3 F1 F1 EA E8 E9 20 F2 E5 EA F1 F2');
    expect(encodeText(russianText, TextEncodingKind.windows1251), russian);
    expect(detectEncoding(russian), TextEncodingKind.windows1251);
  });

  test('CP866: конкретные байты и round-trip', () {
    final expected = _hex(
      '8F E0 A8 A2 A5 E2 2C 20 AC A8 E0 21 20 F0 A6 A8 AA 20 FC 31',
    );
    expect(encodeText(greeting, TextEncodingKind.cp866), expected);
    expect(
      decodeBytes(expected, encoding: TextEncodingKind.cp866).text,
      greeting,
    );
    expect(detectEncoding(expected), TextEncodingKind.cp866);

    final russian = _hex('90 E3 E1 E1 AA A8 A9 20 E2 A5 AA E1 E2');
    expect(encodeText(russianText, TextEncodingKind.cp866), russian);
    expect(detectEncoding(russian), TextEncodingKind.cp866);
  });

  test('KOI8-R: конкретные байты, № → ? и round-trip', () {
    final expected = _hex(
      'F0 D2 C9 D7 C5 D4 2C 20 CD C9 D2 21 20 B3 D6 C9 CB 20 3F 31',
    );
    expect(encodeText(greeting, TextEncodingKind.koi8r), expected);
    expect(
      decodeBytes(expected, encoding: TextEncodingKind.koi8r).text,
      'Привет, мир! Ёжик ?1',
    );
    expect(detectEncoding(expected), TextEncodingKind.koi8r);
    expect(
      () => encodeText(greeting, TextEncodingKind.koi8r, strict: true),
      throwsA(isA<TextEncodingException>()),
    );

    final russian = _hex('F2 D5 D3 D3 CB C9 CA 20 D4 C5 CB D3 D4');
    expect(encodeText(russianText, TextEncodingKind.koi8r), russian);
    expect(detectEncoding(russian), TextEncodingKind.koi8r);
  });

  test('ISO-8859-5: конкретные байты и round-trip', () {
    final expected = _hex(
      'BF E0 D8 D2 D5 E2 2C 20 DC D8 E0 21 20 A1 D6 D8 DA 20 F0 31',
    );
    expect(encodeText(greeting, TextEncodingKind.iso88595), expected);
    expect(
      decodeBytes(expected, encoding: TextEncodingKind.iso88595).text,
      greeting,
    );
    expect(detectEncoding(expected), TextEncodingKind.iso88595);

    final russian = _hex('C0 E3 E1 E1 DA D8 D9 20 E2 D5 DA E1 E2');
    expect(encodeText(russianText, TextEncodingKind.iso88595), russian);
    expect(detectEncoding(russian), TextEncodingKind.iso88595);
  });

  test('Детекция длинного русского текста во всех кодировках', () {
    for (final kind in <TextEncodingKind>[
      TextEncodingKind.windows1251,
      TextEncodingKind.cp866,
      TextEncodingKind.koi8r,
      TextEncodingKind.iso88595,
    ]) {
      final bytes = encodeText(longSentence, kind);
      expect(detectEncoding(bytes), kind, reason: 'Детекция $kind');
      expect(decodeBytes(bytes).text, longSentence, reason: 'Декод $kind');
    }
    final utf8Bytes = encodeText(longSentence, TextEncodingKind.utf8);
    expect(detectEncoding(utf8Bytes), TextEncodingKind.utf8);
  });

  test('Детекция осмысленных русских фраз в каждой однобайтовой кодировке', () {
    const phrases = <String>[
      'Привет, мир!',
      'Проверка кодировки текста',
      'Документ от 27 декабря 2026 года',
      'Файл отчёта: итоги квартала',
      'Очень длинная строка с русским текстом для проверки кодировки',
      'Съешь же ещё этих мягких французских булок, да выпей чаю',
      'Русский текст',
      'Привет, мир! Ёжик 1',
    ];
    for (final kind in <TextEncodingKind>[
      TextEncodingKind.windows1251,
      TextEncodingKind.cp866,
      TextEncodingKind.koi8r,
      TextEncodingKind.iso88595,
    ]) {
      for (final phrase in phrases) {
        final bytes = encodeText(phrase, kind);
        expect(detectEncoding(bytes), kind, reason: 'Фраза «$phrase» в $kind');
        expect(decodeBytes(bytes).text, phrase);
      }
    }
  });

  test('UTF-8/UTF-16, BOM и ошибки некорректных данных', () {
    expect(detectEncoding(<int>[]), TextEncodingKind.utf8);
    expect(decodeBytes(<int>[]), (text: '', encoding: TextEncodingKind.utf8));
    final asciiBytes = ascii.encode('Plain ASCII text');
    expect(detectEncoding(asciiBytes), TextEncodingKind.utf8);
    expect(decodeBytes(asciiBytes).encoding, TextEncodingKind.utf8);

    final utf8Plain = encodeText('Привет, ёж!', TextEncodingKind.utf8);
    expect(detectEncoding(utf8Plain), TextEncodingKind.utf8);
    expect(
      decodeBytes(utf8Plain, encoding: TextEncodingKind.utf8).text,
      'Привет, ёж!',
    );

    final utf8Bom = encodeText('Привет, ёж!', TextEncodingKind.utf8Bom);
    expect(utf8Bom.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    expect(detectEncoding(utf8Bom), TextEncodingKind.utf8Bom);
    final decodedUtf8Bom = decodeBytes(utf8Bom);
    expect(decodedUtf8Bom.text, 'Привет, ёж!');
    expect(decodedUtf8Bom.encoding, TextEncodingKind.utf8Bom);

    final emojiText = 'Привет 😀 мир';
    for (final kind in <TextEncodingKind>[
      TextEncodingKind.utf16Le,
      TextEncodingKind.utf16Be,
    ]) {
      final bytes = encodeText(emojiText, kind);
      final isLe = kind == TextEncodingKind.utf16Le;
      expect(bytes.sublist(0, 2), isLe ? <int>[0xFF, 0xFE] : <int>[0xFE, 0xFF]);
      expect(detectEncoding(bytes), kind);
      final decoded = decodeBytes(bytes, encoding: kind);
      expect(decoded.text, emojiText);
      expect(decoded.encoding, kind);
    }

    // Явное декодирование битого UTF-8 — понятная ошибка.
    expect(
      () => decodeBytes(<int>[0xD0, 0x20], encoding: TextEncodingKind.utf8),
      throwsA(isA<TextEncodingException>()),
    );
    expect(
      () => decodeBytes(<int>[
        0xFF,
        0xFE,
        0x41,
      ], encoding: TextEncodingKind.utf16Le),
      throwsA(isA<TextEncodingException>()),
    );
    // Автодетекция на битом входе не падает.
    expect(() => detectEncoding(<int>[0xD0, 0x20]), returnsNormally);
    expect(detectEncoding(<int>[0xC0]), isA<TextEncodingKind>());
  });

  test('convertBytes: перекодирование туда-обратно', () {
    final original = 'Съешь же ещё этих мягких булок №5';
    final cp = encodeText(original, TextEncodingKind.windows1251);
    final utf8Bytes = convertBytes(
      cp,
      from: TextEncodingKind.windows1251,
      to: TextEncodingKind.utf8,
    );
    expect(utf8.decode(utf8Bytes), original);
    final back = convertBytes(
      utf8Bytes,
      from: TextEncodingKind.utf8,
      to: TextEncodingKind.windows1251,
    );
    expect(back, cp);
    final auto = convertBytes(cp, to: TextEncodingKind.cp866);
    expect(decodeBytes(auto).text, original);
    expect(detectEncoding(auto), TextEncodingKind.cp866);
  });

  test('normalizeLineEndings: LF/CRLF, одиночные CR и финальный перевод', () {
    expect(
      normalizeLineEndings('a\r\nb\nc\rd', ending: LineEnding.lf),
      'a\nb\nc\nd',
    );
    expect(
      normalizeLineEndings('a\r\nb\nc\rd', ending: LineEnding.crlf),
      'a\r\nb\r\nc\r\nd',
    );
    expect(normalizeLineEndings('', ending: LineEnding.lf), '');
    expect(
      normalizeLineEndings('одна строка', ending: LineEnding.crlf),
      'одна строка',
    );
    expect(normalizeLineEndings('a\n', ending: LineEnding.lf), 'a\n');
    expect(normalizeLineEndings('a\r\n', ending: LineEnding.crlf), 'a\r\n');
    expect(normalizeLineEndings('a\r\n', ending: LineEnding.lf), 'a\n');
    expect(normalizeLineEndings('a\n', ending: LineEnding.crlf), 'a\r\n');
    expect(normalizeLineEndings('a\n\n', ending: LineEnding.crlf), 'a\r\n\r\n');
    expect(normalizeLineEndings('a\r\n\r\n', ending: LineEnding.lf), 'a\n\n');
  });

  test('convertLineEndingsBytes: сохраняет кодировку и BOM', () {
    final crlfCp = encodeText(
      'Строка 1\r\nСтрока 2\r\n',
      TextEncodingKind.windows1251,
    );
    final lfCp = convertLineEndingsBytes(crlfCp, ending: LineEnding.lf);
    expect(
      lfCp,
      encodeText('Строка 1\nСтрока 2\n', TextEncodingKind.windows1251),
    );
    expect(detectEncoding(lfCp), TextEncodingKind.windows1251);

    final utf8BomCrlf = encodeText('А\r\nБ', TextEncodingKind.utf8Bom);
    final utf8Lf = convertLineEndingsBytes(utf8BomCrlf, ending: LineEnding.lf);
    expect(utf8Lf.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    expect(utf8Lf.sublist(3), utf8.encode('А\nБ'));
    expect(utf8Lf, encodeText('А\nБ', TextEncodingKind.utf8Bom));

    final utf16 = encodeText('А\nБ', TextEncodingKind.utf16Le);
    final crlf16 = convertLineEndingsBytes(
      utf16,
      ending: LineEnding.crlf,
      from: TextEncodingKind.utf16Le,
      to: TextEncodingKind.utf16Le,
    );
    expect(decodeBytes(crlf16).text, 'А\r\nБ');
    expect(detectEncoding(crlf16), TextEncodingKind.utf16Le);
  });
}
