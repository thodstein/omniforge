import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/mail_charset.dart';
import 'package:omniforge/core/mail/mail_headers.dart';

void main() {
  group('MailCharset', () {
    test('cp1251 / koi8-r / iso-8859-5 / iso-8859-1', () {
      // "Привет" в windows-1251: CF F0 E8 E2 E5 F2
      expect(
        MailCharset.decode(<int>[
          0xCF,
          0xF0,
          0xE8,
          0xE2,
          0xE5,
          0xF2,
        ], 'windows-1251'),
        'Привет',
      );
      expect(
        MailCharset.decode(<int>[0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2], 'CP1251'),
        'Привет',
      );
      // "Почта" в KOI8-R: F0 CF DE D4 C1 (П=0xF0, о=0xCF, ч=0xDE, т=0xD4, а=0xC1)
      expect(
        MailCharset.decode(<int>[0xF0, 0xCF, 0xDE, 0xD4, 0xC1], 'koi8-r'),
        'Почта',
      );
      // "Данные" в ISO-8859-5: Д=0xB4, а=0xD0, н=0xDD, н=0xDD, ы=0xEB, е=0xD5
      expect(
        MailCharset.decode(<int>[
          0xB4,
          0xD0,
          0xDD,
          0xDD,
          0xEB,
          0xD5,
        ], 'iso-8859-5'),
        'Данные',
      );
      expect(MailCharset.decode(<int>[0x41, 0xE9], 'ISO-8859-1'), 'Aé');
    });

    test('utf-8 BOM, utf-16le/be BOM, ascii, unknown и auto', () {
      expect(
        MailCharset.decode(<int>[
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('Привет'),
        ], 'utf-8'),
        'Привет',
      );
      final utf16Le = MailCharset.encodeUtf16Le('Привет', withBom: true);
      expect(MailCharset.decode(utf16Le, 'utf-16le'), 'Привет');
      expect(MailCharset.decode(utf16Le, 'UTF-16'), 'Привет');
      final be = <int>[0xFE, 0xFF, 0x04, 0x1F];
      expect(MailCharset.decode(be, 'utf-16be'), 'П');
      expect(
        MailCharset.decode(<int>[0x41, 0x42, 0x80], 'us-ascii'),
        'AB\uFFFD',
      );
      // Неизвестная кодировка — utf-8 с заменой, без исключения.
      final unknown = MailCharset.decode(<int>[
        0xD0,
        0x9F,
        ...utf8.encode('ривет'),
        0xFF,
      ], 'x-unknown-777');
      expect(unknown, startsWith('Привет'));
      expect(unknown, contains('\uFFFD'));
      // Без charset: валидный UTF-8 остаётся UTF-8, cp1251 — fallback.
      expect(MailCharset.decodeAuto(utf8.encode('Ёлка')), 'Ёлка');
      expect(
        MailCharset.decodeAuto(<int>[0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]),
        'Привет',
      );
    });

    test('windows-1252 и нормализация имён', () {
      expect(
        MailCharset.decode(<int>[0x93, 0x41, 0x94, 0x97], 'cp1252'),
        '“A”—',
      );
      expect(MailCharset.normalizeName(' "utf-8*ru" '), 'utf-8');
      expect(MailCharset.normalizeName('KOI8R'), 'koi8-r');
      expect(MailCharset.normalizeName(null), '');
    });
  });

  group('Transfer-кодеки', () {
    test('base64 терпимый: мусор, переносы, без padding, url-safe', () {
      final text = base64.encode(utf8.encode('Привет, мир!'));
      final withNoise = ' \r\n${text.replaceAll('=', '')}\r\n!!!***### \n';
      expect(
        utf8.decode(decodeBase64Lenient(withNoise.codeUnits)),
        'Привет, мир!',
      );
      final urlSafe = base64
          .encode(<int>[0xFB, 0xFF, 0xFE])
          .replaceAll('+', '-')
          .replaceAll('/', '_');
      expect(decodeBase64Lenient(urlSafe.codeUnits), <int>[0xFB, 0xFF, 0xFE]);
      expect(decodeBase64Lenient(''.codeUnits), isEmpty);
    });

    test('quoted-printable: мягкие переносы, hex, неверные =', () {
      final decoded = decodeQuotedPrintable(
        utf8.encode('=D0=9F=D1=80=D0=B8=\r\n=D0=B2=D0=B5=D1=82=20=X=ZZ='),
      );
      expect(utf8.decode(decoded, allowMalformed: true), 'Привет =X=ZZ');
      final lower = decodeQuotedPrintable('=d0=9f'.codeUnits);
      expect(utf8.decode(lower), 'П');
      // Q-кодирование заголовков: '_' -> пробел.
      expect(
        utf8.decode(
          decodeQuotedPrintable(
            '=D0=BC=D0=B8=D1=80_x'.codeUnits,
            headerQ: true,
          ),
        ),
        'мир x',
      );
    });

    test('decodeQuotedPrintableText с charset', () {
      final text = decodeQuotedPrintableText(
        '=CF=F0=E8=E2=E5=F2=20=EC=E8=F0',
        charset: 'windows-1251',
      );
      expect(text, 'Привет мир');
    });
  });

  group('Encoded-words RFC 2047', () {
    test('B и Q, несколько слов, смежные пробелы', () {
      expect(
        decodeEncodedWords(
          '=?UTF-8?B?0J/RgNC40LLQtdGC?= =?UTF-8?Q?_=D0=BC=D0=B8=D1=80?=',
        ),
        'Привет мир',
      );
      final koi8Base64 = base64.encode(<int>[
        0xF0,
        0xD2,
        0xC9,
        0xD7,
        0xC5,
        0xD4,
      ]);
      expect(
        decodeEncodedWords(
          '=?koi8-r?B?$koi8Base64?= / =?windows-1251?Q?=CF=F0=E8=E2=E5=F2?=',
        ),
        'Привет / Привет',
      );
      expect(
        decodeEncodedWords('Обычная тема без кодирования'),
        'Обычная тема без кодирования',
      );
      // Языковой суффикс charset*lang.
      expect(decodeEncodedWords('=?utf-8*ru?B?0J/RgNC40LLQtdGC?='), 'Привет');
      // Разрезанный между словами многобайтовый символ склеивается на байтах.
      final p = utf8.encode('Привет');
      final first = base64.encode(p.sublist(0, 2));
      final second = base64.encode(p.sublist(2));
      expect(
        decodeEncodedWords('=?utf-8?B?$first?= =?utf-8?B?$second?='),
        'Привет',
      );
    });

    test('сырые байты заголовка (UTF-8 / cp1251) при decodeRawBytes', () {
      final latin = latin1.decode(utf8.encode('Отчёт'));
      expect(decodeEncodedWords(latin, decodeRawBytes: true), 'Отчёт');
      final cp1251Latin = latin1.decode(<int>[0xCE, 0xF2, 0xE2, 0xE5, 0xF2]);
      expect(decodeEncodedWords(cp1251Latin, decodeRawBytes: true), 'Ответ');
    });
  });

  group('Заголовки, параметры и адреса', () {
    test('развёртка folded-заголовков и несколько значений', () {
      const block =
          'Subject: =?UTF-8?B?0J/RgNC40LLQtdGC?=\r\n'
          ' continued\r\n'
          'Received: from a\r\n'
          ' by b\r\n'
          'To: A <a@b.c>\r\n'
          'To: B <b@b.c>\r\n';
      final headers = parseHeaderBlockBytes(latin1.encode(block));
      expect(headers['subject']!.single, 'Привет continued');
      expect(headers['received']!.single, 'from a by b');
      expect(headers['to']!.length, 2);
    });

    test('Content-Type / Content-Disposition и RFC 2231', () {
      final mime = parseContentType(
        'multipart/mixed; boundary="part_1;x"; charset=UTF-8',
      );
      expect(mime.mimeType, 'multipart/mixed');
      expect(mime.param('boundary'), 'part_1;x');
      expect(mime.param('charset'), 'UTF-8');
      final def = parseContentType(null);
      expect(def.mimeType, 'text/plain');

      final rfc2231 = parseContentDisposition(
        "attachment; filename*=UTF-8''%D0%9E%D1%82%D1%87%D1%91%D1%82.pdf",
      );
      expect(rfc2231.type, 'attachment');
      expect(rfc2231.param('filename'), 'Отчёт.pdf');

      final continuation = parseContentDisposition(
        "attachment; filename*0*=utf-8''%D0%9E%D1%82; "
        "filename*1*=%D1%87%D1%91%D1%82; filename*2=.pdf",
      );
      expect(continuation.param('filename'), 'Отчёт.pdf');

      final quoted = parseContentType(
        'application/pdf; name="=?UTF-8?B?0J7RgtGH0ZHRgi5wZGY=?="',
      );
      expect(quoted.param('name'), 'Отчёт.pdf');
    });

    test('адреса: кавычки, запятые, группы, комментарии, encoded-words', () {
      final list = parseAddressList(
        '"Иванов, Иван" <ivan@example.ru>, '
        'Пётр <petr@example.ru> (Работа), '
        'Группа: maria@example.ru, =?UTF-8?B?0KHQuNC00L7RgNC+0LI=?= <sid@example.ru>;, '
        'без_собаки, bare@example.ru',
      );
      expect(list.map((a) => a.email).toList(), <String>[
        'ivan@example.ru',
        'petr@example.ru',
        'maria@example.ru',
        'sid@example.ru',
        'bare@example.ru',
      ]);
      expect(list[0].name, 'Иванов, Иван');
      expect(list[1].name, 'Пётр');
      expect(list[2].name, isNull);
      expect(list[3].name, 'Сидоров');
      expect(list[0].display, 'Иванов, Иван <ivan@example.ru>');
      expect(parseSingleAddress('a@b.ru')!.display, 'a@b.ru');
      expect(parseSingleAddress('нет адреса'), isNull);
    });

    test('даты RFC 5322: зоны, комментарии, 2-значный год', () {
      expect(
        parseEmailDate('Mon, 27 Dec 2026 10:15:00 +0300'),
        DateTime.utc(2026, 12, 27, 7, 15),
      );
      expect(
        parseEmailDate('27 Dec 2026 10:15:30 -0500 (EST)'),
        DateTime.utc(2026, 12, 27, 15, 15, 30),
      );
      expect(
        parseEmailDate('Tue, 5 Jan 99 00:00 GMT'),
        DateTime.utc(1999, 1, 5),
      );
      expect(
        parseEmailDate('Wed, 31 Dec 2026 23:59:00 +0000'),
        DateTime.utc(2026, 12, 31, 23, 59),
      );
      expect(parseEmailDate('не дата'), isNull);
      expect(parseEmailDate(null), isNull);
    });

    test('Message-ID список и снятие угловых скобок', () {
      expect(parseMessageIdList('<a@b> <c@d>'), <String>['<a@b>', '<c@d>']);
      expect(stripAngleBrackets(' <cid@x> '), 'cid@x');
    });
  });
}
