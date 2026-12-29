import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/email_html.dart';
import 'package:omniforge/core/mail/eml_parser.dart';
import 'package:omniforge/core/mail/mail_charset.dart';
import 'package:path/path.dart' as p;

List<int> cp1251(String text) {
  final out = <int>[];
  for (final rune in text.runes) {
    if (rune < 0x80) {
      out.add(rune);
    } else {
      final index = MailCharset.cp1251High.indexOf(rune);
      out.add(index >= 0 ? 0x80 + index : 0x3F);
    }
  }
  return out;
}

String b64(List<int> bytes) => base64.encode(bytes);

/// Строит письмо уровня [level] (0 — внешнее), вложенное в message/rfc822
/// вплоть до [maxLevel]. На самом глубоком уровне — обычное вложение.
String buildNestedEml(int level, int maxLevel) {
  final buffer = StringBuffer()
    ..write('From: Отправитель $level <from$level@example.ru>\r\n')
    ..write('To: Получатель $level <to$level@example.ru>\r\n')
    ..write('Subject: ${level == 0 ? 'Внешнее' : 'Вложенное $level'}\r\n')
    ..write('Date: Mon, 28 Dec 2026 10:00:00 +0000\r\n')
    ..write('Content-Type: multipart/mixed; boundary="mix$level"\r\n')
    ..write('\r\n')
    ..write('--mix$level\r\n')
    ..write('Content-Type: text/plain; charset=utf-8\r\n')
    ..write('\r\n')
    ..write('${level == 0 ? 'Внешний текст' : 'Текст вложенного $level'}\r\n');
  if (level >= maxLevel) {
    buffer
      ..write('--mix$level\r\n')
      ..write('Content-Type: text/plain; name="inner$level.txt"\r\n')
      ..write('Content-Disposition: attachment; filename="inner$level.txt"\r\n')
      ..write('Content-Transfer-Encoding: base64\r\n')
      ..write('\r\n')
      ..write(base64.encode(utf8.encode('Вложение $level')))
      ..write('\r\n');
  } else {
    buffer
      ..write('--mix$level\r\n')
      ..write('Content-Type: message/rfc822\r\n')
      ..write(
        'Content-Disposition: attachment; '
        'filename="nested_${level + 1}.eml"\r\n',
      )
      ..write('\r\n')
      ..write(buildNestedEml(level + 1, maxLevel));
  }
  buffer.write('--mix$level--\r\n');
  return buffer.toString();
}

void main() {
  group('EML: простое письмо', () {
    test('заголовки, encoded-words, адреса, дата, body base64', () {
      final subjectB = b64(utf8.encode('Отчёт'));
      final toNameB = b64(utf8.encode('Петров Пётр'));
      final bodyB = base64.encode(utf8.encode('Привет!\r\nВторая строка\r\n'));
      final raw =
          'From: "Иванов, Иван" <ivan@example.ru>\r\n'
          'To: =?UTF-8?B?$toNameB?= <petr@example.ru>, "Мария" <maria@example.ru>\r\n'
          'Cc: cc@example.ru (Копия)\r\n'
          'Reply-To: reply@example.ru\r\n'
          'Subject: =?UTF-8?B?$subjectB?= =?UTF-8?Q?_=D1=82=D0=B5=D0=BC=D0=B0?=\r\n'
          'Date: Mon, 27 Dec 2026 10:15:00 +0300\r\n'
          'Message-ID: <id-1@example.ru>\r\n'
          'In-Reply-To: <parent@example.ru>\r\n'
          'References: <root@example.ru> <parent@example.ru>\r\n'
          'X-Custom: value1\r\n'
          'Content-Type: text/plain; charset=UTF-8\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          '$bodyB\r\n';
      final msg = parseEmlBytes(utf8.encode(raw));
      expect(msg.subject, 'Отчёт тема');
      expect(msg.from!.name, 'Иванов, Иван');
      expect(msg.from!.email, 'ivan@example.ru');
      expect(msg.to.map((a) => a.email).toList(), <String>[
        'petr@example.ru',
        'maria@example.ru',
      ]);
      expect(msg.to[0].name, 'Петров Пётр');
      expect(msg.to[1].name, 'Мария');
      expect(msg.cc.single.email, 'cc@example.ru');
      expect(msg.cc.single.name, 'Копия');
      expect(msg.replyTo.single.email, 'reply@example.ru');
      expect(msg.date, DateTime.utc(2026, 12, 27, 7, 15));
      expect(msg.dateRaw, 'Mon, 27 Dec 2026 10:15:00 +0300');
      expect(msg.messageId, '<id-1@example.ru>');
      expect(msg.inReplyTo, '<parent@example.ru>');
      expect(msg.references, <String>[
        '<root@example.ru>',
        '<parent@example.ru>',
      ]);
      expect(msg.textBody, 'Привет!\r\nВторая строка\r\n');
      expect(msg.htmlBody, isNull);
      expect(msg.attachments, isEmpty);
      expect(msg.headers['x-custom'], <String>['value1']);
    });

    test('folded-заголовки и LF-переводы строк', () {
      final raw =
          'Subject: Очень длинная\n'
          ' тема письма\n'
          'From: Ivan <ivan@example.ru>\n'
          'To: Petr <petr@example.ru>\n'
          '\n'
          'Тело письма\n';
      final msg = parseEmlBytes(utf8.encode(raw));
      expect(msg.subject, 'Очень длинная тема письма');
      expect(msg.from!.email, 'ivan@example.ru');
      expect(msg.textBody, 'Тело письма\n');
    });
  });

  group('EML: multipart и вложения', () {
    test('mixed + alternative + related/inline + filename RFC2231', () {
      final html = '<html><body><p>Привет <b>мир</b></p></body></html>';
      final pdfBytes = utf8.encode('%PDF-1.4 тестовый pdf');
      final pngBytes = <int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4];
      final imageNameB = b64(utf8.encode('картинка'));
      final pdfB64 = base64.encode(pdfBytes);
      final pngB64 = base64.encode(pngBytes);
      final htmlB64 = base64.encode(utf8.encode(html));
      final raw =
          'From: Иван <ivan@example.ru>\r\n'
          'To: Мария <maria@example.ru>\r\n'
          'Subject: multipart\r\n'
          'Content-Type: multipart/mixed; boundary="==MIX=="\r\n'
          '\r\n'
          'Preamble — игнорируется\r\n'
          '--==MIX==\r\n'
          'Content-Type: multipart/alternative; boundary="ALT"\r\n'
          '\r\n'
          '--ALT\r\n'
          'Content-Type: text/plain; charset=windows-1251\r\n'
          'Content-Transfer-Encoding: quoted-printable\r\n'
          '\r\n'
          '=CF=F0=E8=E2=E5=F2=20=EC=E8=\r\n=F0\r\n'
          '--ALT\r\n'
          'Content-Type: text/html; charset=utf-8\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          '$htmlB64\r\n'
          '--ALT--\r\n'
          '--==MIX==\r\n'
          'Content-Type: application/pdf; name="ignored.pdf"\r\n'
          "Content-Disposition: attachment; filename*=UTF-8''%D0%9E%D1%82%D1%87%D1%91%D1%82.pdf\r\n"
          'Content-Transfer-Encoding: base64\r\n'
          'Date: Tue, 28 Dec 2026 09:00:00 +0000\r\n'
          '\r\n'
          '${pdfB64.substring(0, 10)}\r\n'
          '${pdfB64.substring(10)}\r\n'
          '--==MIX==\r\n'
          'Content-Type: image/png; name="=?UTF-8?B?$imageNameB?=.png"\r\n'
          'Content-Disposition: inline\r\n'
          'Content-ID: <img-1@example.ru>\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          '$pngB64\r\n'
          '--==MIX==\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          'Content-Disposition: attachment; filename="notes.txt"\r\n'
          '\r\n'
          'Приложенная заметка\r\n'
          '--==MIX==--\r\n'
          'Epilogue ignored\r\n';
      final msg = parseEmlBytes(utf8.encode(raw));
      expect(msg.textBody, 'Привет мир');
      expect(msg.htmlBody!.trim(), html);
      expect(msg.attachments.length, 3);

      final pdf = msg.attachments[0];
      expect(pdf.filename, 'Отчёт.pdf');
      expect(pdf.contentType, 'application/pdf');
      expect(pdf.bytes, pdfBytes);
      expect(pdf.size, pdfBytes.length);
      expect(pdf.isInline, isFalse);
      expect(pdf.date, DateTime.utc(2026, 12, 28, 9));

      final image = msg.attachments[1];
      expect(image.filename, 'картинка.png');
      expect(image.contentType, 'image/png');
      expect(image.bytes, pngBytes);
      expect(image.isInline, isTrue);
      expect(image.contentId, 'img-1@example.ru');

      final notes = msg.attachments[2];
      expect(notes.filename, 'notes.txt');
      expect(notes.contentType, 'text/plain');
      expect(utf8.decode(notes.bytes), 'Приложенная заметка');
      expect(notes.isInline, isFalse);
      expect(notes.date, isNull);
    });

    test('вложение без имени получает сгенерированное имя', () {
      final raw =
          'Subject: no name\r\n'
          'Content-Type: multipart/mixed; boundary=b\r\n'
          '\r\n'
          '--b\r\n'
          'Content-Type: application/octet-stream\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          'AQID\r\n'
          '--b\r\n'
          'Content-Type: image/png\r\n'
          '\r\n'
          '\x89PNG\r\n'
          '--b--\r\n';
      final msg = parseEmlBytes(latin1.encode(raw));
      expect(msg.attachments.length, 2);
      expect(msg.attachments[0].filename, 'attachment_1.bin');
      expect(msg.attachments[0].bytes, <int>[1, 2, 3]);
      expect(msg.attachments[1].filename, 'attachment_2.png');
      expect(msg.textBody, isNull);
    });

    test('вложенный message/rfc822 и unclosed boundary', () {
      final raw =
          'Subject: nested\r\n'
          'Content-Type: multipart/mixed; boundary="outer"\r\n'
          '\r\n'
          '--outer\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          '\r\n'
          'Тело без закрывающей границы\r\n'
          '--outer\r\n'
          'Content-Type: message/rfc822\r\n'
          'Content-Disposition: attachment; filename="forwarded.eml"\r\n'
          '\r\n'
          'From: a@b.ru\r\n'
          'Subject: inner\r\n'
          '\r\n'
          'inner body\r\n';
      final msg = parseEmlBytes(utf8.encode(raw));
      expect(msg.textBody, 'Тело без закрывающей границы');
      expect(msg.attachments.length, 1);
      expect(msg.attachments.single.filename, 'forwarded.eml');
      expect(msg.attachments.single.contentType, 'message/rfc822');
      expect(
        utf8.decode(msg.attachments.single.bytes),
        contains('Subject: inner'),
      );
      expect(msg.embeddedMessages.length, 1);
      expect(msg.embeddedMessages.single.subject, 'inner');
      expect(msg.embeddedMessages.single.from!.email, 'a@b.ru');
      expect(msg.embeddedMessages.single.textBody, 'inner body\r\n');
      expect(msg.attachments.single.isEmbeddedMessage, isTrue);
    });

    test(
      'вложенное message/rfc822 со своим вложением: разбор и HTML',
      () async {
        final raw = buildNestedEml(0, 1);
        final msg = parseEmlBytes(utf8.encode(raw));
        expect(msg.subject, 'Внешнее');
        expect(msg.textBody, 'Внешний текст');
        expect(msg.attachments.length, 1);

        final rawAttachment = msg.attachments.single;
        expect(rawAttachment.filename, 'nested_1.eml');
        expect(rawAttachment.contentType, 'message/rfc822');
        expect(rawAttachment.isEmbeddedMessage, isTrue);
        expect(
          utf8.decode(rawAttachment.bytes),
          contains('Subject: Вложенное 1'),
        );
        expect(msg.displayAttachments, isEmpty);

        expect(msg.embeddedMessages.length, 1);
        final inner = msg.embeddedMessages.single;
        expect(inner.subject, 'Вложенное 1');
        expect(inner.from!.name, 'Отправитель 1');
        expect(inner.from!.email, 'from1@example.ru');
        expect(inner.to.single.name, 'Получатель 1');
        expect(inner.to.single.email, 'to1@example.ru');
        expect(inner.date, DateTime.utc(2026, 12, 28, 10));
        expect(inner.textBody, 'Текст вложенного 1');
        expect(inner.embeddedMessages, isEmpty);
        expect(inner.attachments.length, 1);
        expect(inner.attachments.single.filename, 'inner1.txt');
        expect(inner.attachments.single.contentType, 'text/plain');
        expect(inner.attachments.single.isEmbeddedMessage, isFalse);
        expect(utf8.decode(inner.attachments.single.bytes), 'Вложение 1');

        final html = EmailHtmlBuilder.build(msg);
        expect(html, contains('<h1>Внешнее</h1>'));
        expect(html, contains('Вложенное письмо: Вложенное 1'));
        expect(html, contains('Текст вложенного 1'));
        expect(html, contains('Вложения (1)'));
        expect(html, contains('inner1.txt'));
        expect(RegExp('Вложенное письмо:').allMatches(html).length, 1);
        expect(html, isNot(contains('nested_1.eml')));

        final dir = await Directory.systemTemp.createTemp(
          'omniforge_eml_nest_',
        );
        try {
          final files = await msg.saveAttachments(dir);
          expect(files.length, 1);
          expect(files.single.uri.pathSegments.last, 'nested_1.eml');
          expect(
            utf8.decode(files.single.readAsBytesSync()),
            contains('Subject: Вложенное 1'),
          );
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );

    test('битое/пустое вложенное message/rfc822 остаётся вложением', () {
      final raw =
          'Subject: broken nested\r\n'
          'Content-Type: multipart/mixed; boundary="b"\r\n'
          '\r\n'
          '--b\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          '\r\n'
          'body\r\n'
          '--b\r\n'
          'Content-Type: message/rfc822\r\n'
          'Content-Disposition: attachment; filename="empty.eml"\r\n'
          '\r\n'
          '   \r\n'
          '--b--\r\n';
      final msg = parseEmlBytes(utf8.encode(raw));
      expect(msg.textBody, 'body');
      expect(msg.embeddedMessages, isEmpty);
      expect(msg.attachments.length, 1);
      expect(msg.attachments.single.filename, 'empty.eml');
      expect(msg.attachments.single.contentType, 'message/rfc822');
      expect(msg.attachments.single.isEmbeddedMessage, isFalse);
    });

    test('лимит глубины вложенных message/rfc822 (5 уровней)', () {
      final msg = parseEmlBytes(utf8.encode(buildNestedEml(0, 7)));
      var current = msg;
      var depth = 0;
      while (current.embeddedMessages.isNotEmpty) {
        depth++;
        expect(current.embeddedMessages.length, 1);
        current = current.embeddedMessages.single;
        expect(current.subject, 'Вложенное $depth');
        expect(current.textBody, 'Текст вложенного $depth');
      }
      expect(depth, 5);
      expect(current.subject, 'Вложенное 5');
      expect(current.attachments.length, 1);
      expect(current.attachments.single.filename, 'nested_6.eml');
      expect(current.attachments.single.contentType, 'message/rfc822');
      expect(current.attachments.single.isEmbeddedMessage, isFalse);
    });
  });

  group('EML: кодировки', () {
    EmailMessage parseWithBody(String contentType, List<int> body) {
      final head = 'Subject: charset\r\nContent-Type: $contentType\r\n\r\n';
      return parseEmlBytes(<int>[...ascii.encode(head), ...body]);
    }

    test('KOI8-R', () {
      // "Привет" в KOI8-R: F0 D2 C9 D7 C5 D4
      final msg = parseWithBody('text/plain; charset=koi8-r', <int>[
        0xF0,
        0xD2,
        0xC9,
        0xD7,
        0xC5,
        0xD4,
      ]);
      expect(msg.textBody, 'Привет');
    });

    test('ISO-8859-5', () {
      // "Данные" в ISO-8859-5
      final msg = parseWithBody('text/plain; charset="iso-8859-5"', <int>[
        0xB4,
        0xD0,
        0xDD,
        0xDD,
        0xEB,
        0xD5,
      ]);
      expect(msg.textBody, 'Данные');
    });

    test('UTF-16LE с BOM и base64', () {
      final encoded = base64.encode(
        MailCharset.encodeUtf16Le('Привет UTF-16', withBom: true),
      );
      final raw =
          'Content-Type: text/plain; charset=utf-16le\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          '$encoded\r\n';
      final msg = parseEmlBytes(ascii.encode(raw));
      expect(msg.textBody, 'Привет UTF-16');
    });

    test('US-ASCII, неизвестная кодировка и отсутствие charset', () {
      final asciiMsg = parseWithBody('text/plain; charset=us-ascii', <int>[
        0x41,
        0x42,
        0x80,
      ]);
      expect(asciiMsg.textBody, 'AB\uFFFD');

      final unknown = parseWithBody('text/plain; charset=x-mystery', <int>[
        ...utf8.encode('Привет'),
        0xFF,
      ]);
      expect(unknown.textBody, startsWith('Привет'));
      expect(unknown.textBody, contains('\uFFFD'));

      // Без charset: валидный UTF-8.
      final noCharset = parseWithBody('text/plain', utf8.encode('Ёжик'));
      expect(noCharset.textBody, 'Ёжик');

      // Без charset и без Content-Type: cp1251.
      final rawCp = <int>[
        ...ascii.encode('Subject: x\r\n\r\n'),
        ...cp1251('Привет'),
      ];
      expect(parseEmlBytes(rawCp).textBody, 'Привет');
    });
  });

  group('EML: устойчивость к битым письмам', () {
    test('без заголовков, пустое тело, только заголовки', () {
      final plain = parseEmlBytes(utf8.encode('Просто текст письма\nстрока 2'));
      expect(plain.subject, '');
      expect(plain.from, isNull);
      expect(plain.to, isEmpty);
      expect(plain.headers, isEmpty);
      expect(plain.textBody, 'Просто текст письма\nстрока 2');

      final onlyHeaders = parseEmlBytes(
        utf8.encode('Subject: Без тела\r\nFrom: a@b.ru\r\n\r\n'),
      );
      expect(onlyHeaders.subject, 'Без тела');
      expect(onlyHeaders.from!.email, 'a@b.ru');
      expect(onlyHeaders.textBody, '');

      final emptyBody = parseEmlBytes(
        utf8.encode('Subject: Пусто\r\nContent-Type: text/plain\r\n\r\n'),
      );
      expect(emptyBody.textBody, '');
    });

    test('пустой ввод и пробелы -> EmailParseException', () {
      expect(
        () => parseEmlBytes(const <int>[]),
        throwsA(isA<EmailParseException>()),
      );
      expect(
        () => parseEmlBytes(utf8.encode('   \r\n\t  ')),
        throwsA(isA<EmailParseException>()),
      );
    });

    test('multipart без boundary и неверный base64 не роняют парсер', () {
      final noBoundary = parseEmlBytes(
        utf8.encode(
          'Subject: broken\r\n'
          'Content-Type: multipart/mixed\r\n'
          '\r\n'
          'Текст вместо частей',
        ),
      );
      expect(noBoundary.textBody, contains('Текст вместо частей'));

      final badBase64 = parseEmlBytes(
        utf8.encode(
          'Subject: bad b64\r\n'
          'Content-Type: text/plain; charset=utf-8\r\n'
          'Content-Transfer-Encoding: base64\r\n'
          '\r\n'
          '%%%!!!!\r\n',
        ),
      );
      expect(badBase64.textBody, '');

      // Двоичный мусор без заголовков: не исключение, текст с заменой.
      final binary = parseEmlBytes(<int>[0x00, 0xFF, 0xFE, 0x80, 0x41, 0x0A]);
      expect(binary.textBody, isNotNull);
      expect(binary.from, isNull);
    });

    test('вложенность multipart > 20 -> EmailParseException', () {
      var body = 'Content-Type: text/plain; charset=utf-8\r\n\r\nГлубоко';
      for (var i = 0; i < 24; i++) {
        body =
            'Content-Type: multipart/mixed; boundary="b$i"\r\n\r\n'
            '--b$i\r\n'
            '$body\r\n'
            '--b$i--\r\n';
      }
      expect(
        () => parseEmlBytes(utf8.encode(body)),
        throwsA(isA<EmailParseException>()),
      );
    });

    test('parseEmlFile читает файл и сообщает об отсутствии файла', () async {
      final dir = await Directory.systemTemp.createTemp('omniforge_eml_test_');
      try {
        final file = File('${dir.path}/mail.eml');
        await file.writeAsBytes(
          utf8.encode('Subject: Файл\r\nFrom: a@b.ru\r\n\r\nТело из файла\r\n'),
        );
        final msg = await parseEmlFile(file);
        expect(msg.subject, 'Файл');
        expect(msg.textBody, 'Тело из файла\r\n');

        final missing = File('${dir.path}/missing.eml');
        await expectLater(
          parseEmlFile(missing),
          throwsA(isA<EmailParseException>()),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('EML: saveAttachments', () {
    test('безопасные имена, уникализация, путь и дата', () async {
      final dir = await Directory.systemTemp.createTemp('omniforge_att_test_');
      try {
        final outDir = Directory('${dir.path}/out');
        final date = DateTime.utc(2025, 1, 2, 3, 4, 5);
        final message = EmailMessage(
          subject: 'attachments',
          attachments: <EmailAttachment>[
            EmailAttachment(
              filename: '../../evil.txt',
              contentType: 'text/plain',
              bytes: Uint8List.fromList(<int>[1, 2, 3]),
              size: 3,
              date: date,
            ),
            EmailAttachment(
              filename: 'a<b>c:d"e|f?g*.txt',
              contentType: 'text/plain',
              bytes: Uint8List.fromList(<int>[4]),
              size: 1,
            ),
            EmailAttachment(
              filename: 'dup.txt',
              contentType: 'text/plain',
              bytes: Uint8List.fromList(<int>[5]),
              size: 1,
            ),
            EmailAttachment(
              filename: 'dup.txt',
              contentType: 'text/plain',
              bytes: Uint8List.fromList(<int>[6]),
              size: 1,
            ),
            EmailAttachment(
              filename: 'CON.txt',
              contentType: 'text/plain',
              bytes: Uint8List.fromList(<int>[7]),
              size: 1,
            ),
          ],
        );
        final files = await saveAttachments(message, outDir);
        expect(files.length, 5);
        final names = files.map((f) => f.uri.pathSegments.last).toList();
        expect(names, <String>[
          'evil.txt',
          'a_b_c_d_e_f_g_.txt',
          'dup.txt',
          'dup_2.txt',
          '_CON.txt',
        ]);
        for (final file in files) {
          expect(file.existsSync(), isTrue);
          expect(
            p.isWithin(
              p.normalize(outDir.absolute.path),
              p.normalize(file.absolute.path),
            ),
            isTrue,
          );
        }
        expect(files[0].readAsBytesSync(), <int>[1, 2, 3]);
        expect(files[1].readAsBytesSync(), <int>[4]);
        expect(files[2].readAsBytesSync(), <int>[5]);
        expect(files[3].readAsBytesSync(), <int>[6]);
        expect(files[4].readAsBytesSync(), <int>[7]);
        expect(files[0].lastModifiedSync().toUtc(), date);
        expect(File('${dir.path}/evil.txt').existsSync(), isFalse);
        expect(File('${dir.path}/../evil.txt').existsSync(), isFalse);
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });
  });
}
