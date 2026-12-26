import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/comm/vcf_ics.dart';
import 'package:omniforge/core/mail/mail_charset.dart';

List<int> cp1251Bytes(String text) {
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

const String vcfSample =
    'BEGIN:VCARD\r\n'
    'VERSION:3.0\r\n'
    'N:Иванов;Иван;Иванович;;\r\n'
    'FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D0=98=D0=B2=D0=B0=D0=BD=\r\n'
    '=D0=BE=D0=B2 =D0=98=D0=B2=D0=B0=D0=BD\r\n'
    'ORG:ООО "Ромашка";Отдел продаж\r\n'
    'TITLE:Директор\r\n'
    'TEL;TYPE=WORK,VOICE:+7 (999) 123-45-67\r\n'
    'TEL;TYPE=CELL:+7 999 765-43-21\r\n'
    'EMAIL;TYPE=INTERNET:ivan@example.ru\r\n'
    'EMAIL:ivan2@example.ru\r\n'
    'ADR;TYPE=WORK:;;ул. Ленина, 1;Москва;;101000;Россия\r\n'
    'BDAY:19850412\r\n'
    'NOTE:Заметка с запятой\\, и переносом\\nвторая строка\r\n'
    'URL:https://example.ru\r\n'
    'item1.TEL:+7 111\r\n'
    'END:VCARD\r\n'
    'BEGIN:VCARD\r\n'
    'VERSION:2.1\r\n'
    'FN;CHARSET=WINDOWS-1251;ENCODING=QUOTED-PRINTABLE:=CF=F0=E8=E2=E5=F2\r\n'
    'N:Петров;Пётр;;;\r\n'
    'TEL;WORK;VOICE:+7 222\r\n'
    'END:VCARD\r\n';

const String icsSample =
    'BEGIN:VCALENDAR\r\n'
    'VERSION:2.0\r\n'
    'PRODID:-//OmniForge//Test//RU\r\n'
    'BEGIN:VTIMEZONE\r\n'
    'TZID:Europe/Moscow\r\n'
    'BEGIN:STANDARD\r\n'
    'DTSTART:19700101T000000\r\n'
    'TZOFFSETFROM:+0300\r\n'
    'END:STANDARD\r\n'
    'END:VTIMEZONE\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:event-1@example.ru\r\n'
    'DTSTAMP:20261201T090000Z\r\n'
    'DTSTART;TZID=Europe/Moscow:20261231T100000\r\n'
    'DTEND;TZID=Europe/Moscow:20261231T110000\r\n'
    'SUMMARY:Новогодняя \r\n'
    ' встреча\r\n'
    'LOCATION:Офис\\, Москва\r\n'
    'DESCRIPTION:Первая строка\\nВторая строка с запятой\\, и точкой с запятой\\;\r\n'
    'ORGANIZER;CN=Иван Петров:mailto:ivan@example.ru\r\n'
    'ATTENDEE;CN=Мария Сидорова;ROLE=REQ-PARTICIPANT:mailto:maria@example.ru\r\n'
    'ATTENDEE;CN=Пётр:MAILTO:petr@example.ru\r\n'
    'RRULE:FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=31\r\n'
    'CATEGORIES:Работа,Праздники\r\n'
    'BEGIN:VALARM\r\n'
    'ACTION:DISPLAY\r\n'
    'DESCRIPTION:Напоминание за 15 минут\r\n'
    'TRIGGER:-PT15M\r\n'
    'END:VALARM\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:event-2@example.ru\r\n'
    'DTSTART;VALUE=DATE:20270101\r\n'
    'DTEND;VALUE=DATE:20270102\r\n'
    'SUMMARY:Короткое событие\r\n'
    'END:VEVENT\r\n'
    'END:VCALENDAR\r\n';

void main() {
  group('VCF', () {
    test('несколько карточек, QP/UTF-8, поля и склейка', () {
      final rows = VcfParser.parse(vcfSample);
      expect(rows.length, 2);
      final first = rows[0];
      expect(first['fn'], 'Иванов Иван');
      expect(first['last_name'], 'Иванов');
      expect(first['first_name'], 'Иван');
      expect(first['middle_name'], 'Иванович');
      expect(first['org'], 'ООО "Ромашка"; Отдел продаж');
      expect(first['title'], 'Директор');
      expect(first['tel'], '+7 (999) 123-45-67; +7 999 765-43-21; +7 111');
      expect(first['email'], 'ivan@example.ru; ivan2@example.ru');
      expect(first['adr'], 'ул. Ленина, 1, Москва, 101000, Россия');
      expect(first['bday'], '1985-04-12');
      expect(first['note'], 'Заметка с запятой, и переносом\nвторая строка');
      expect(first['url'], 'https://example.ru');

      final second = rows[1];
      expect(second['fn'], 'Привет');
      expect(second['last_name'], 'Петров');
      expect(second['first_name'], 'Пётр');
      expect(second['tel'], '+7 222');
      expect(second['email'], '');
      expect(second['adr'], '');
      for (final row in rows) {
        expect(row.keys.toList(), VcfParser.columns);
      }
    });

    test('bytes: UTF-8 BOM, cp1251 и parseFile', () async {
      final bom = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('BEGIN:VCARD\r\nFN:Ёлка\r\nEND:VCARD\r\n'),
      ];
      expect(VcfParser.parseBytes(bom).single['fn'], 'Ёлка');

      final rawCp = <int>[
        ...cp1251Bytes('BEGIN:VCARD\r\nFN:Привет\r\nEND:VCARD\r\n'),
      ];
      expect(VcfParser.parseBytes(rawCp).single['fn'], 'Привет');

      final dir = await Directory.systemTemp.createTemp('omniforge_vcf_test_');
      try {
        final file = File('${dir.path}/contacts.vcf');
        await file.writeAsBytes(utf8.encode(vcfSample));
        final rows = await VcfParser.parseFile(file);
        expect(rows.length, 2);
        await expectLater(
          VcfParser.parseFile(File('${dir.path}/missing.vcf')),
          throwsA(isA<VCardParseException>()),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('битые карточки: lenient пропускает, strict бросает', () {
      const withBroken =
          'BEGIN:VCARD\r\nFN:Норм\r\nEND:VCARD\r\n'
          'BEGIN:VCARD\r\nFN:Без конца\r\n';
      expect(VcfParser.parse(withBroken).length, 1);
      expect(
        () => VcfParser.parse(withBroken, strict: true),
        throwsA(isA<VCardParseException>()),
      );

      expect(VcfParser.parse('BEGIN:VCARD\r\nEND:VCARD\r\n'), isEmpty);
      expect(
        () => VcfParser.parse('BEGIN:VCARD\r\nEND:VCARD\r\n', strict: true),
        throwsA(isA<VCardParseException>()),
      );

      expect(VcfParser.parse('END:VCARD\r\n'), isEmpty);
      expect(
        () => VcfParser.parse('END:VCARD\r\n', strict: true),
        throwsA(isA<VCardParseException>()),
      );

      const malformedLine =
          'BEGIN:VCARD\r\nСТРОКА БЕЗ ДВОЕТОЧИЯ\r\nFN:Ок\r\nEND:VCARD\r\n';
      expect(VcfParser.parse(malformedLine).single['fn'], 'Ок');
      expect(
        () => VcfParser.parse(malformedLine, strict: true),
        throwsA(isA<VCardParseException>()),
      );

      expect(VcfParser.parse('мусор без карточек'), isEmpty);
    });

    test('toCsv и toXlsxBytes', () {
      final rows = VcfParser.parse(vcfSample);
      final csv = VcfParser.toCsv(rows);
      expect(csv.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final text = utf8.decode(csv.sublist(3));
      final lines = text.split('\r\n');
      expect(lines.first, VcfParser.csvHeaders.join(','));
      expect(text, contains('Иванов Иван'));
      expect(text, contains('"Заметка с запятой, и переносом\nвторая строка"'));
      expect(text.trimRight().split('\r\n').length, 3);

      final xlsx = VcfParser.toXlsxBytes(rows);
      expect(xlsx.sublist(0, 2), <int>[0x50, 0x4B]);
      final archive = ZipDecoder().decodeBytes(xlsx);
      final sheet = archive.findFile('xl/worksheets/sheet1.xml');
      expect(sheet, isNotNull);
      final sheetXml = utf8.decode(sheet!.readBytes()!);
      expect(sheetXml, contains('Иванов Иван'));
      expect(sheetXml, contains('ФИО'));
      final workbook = utf8.decode(
        archive.findFile('xl/workbook.xml')!.readBytes()!,
      );
      expect(workbook, contains('Контакты'));
    });
  });

  group('ICS', () {
    test('VEVENT: несколько событий, VTIMEZONE/VALARM игнорируются', () {
      final rows = IcsParser.parse(icsSample);
      expect(rows.length, 2);
      final first = rows[0];
      expect(first['summary'], 'Новогодняя встреча');
      expect(first['start'], '2026-12-31 10:00 (Europe/Moscow)');
      expect(first['end'], '2026-12-31 11:00 (Europe/Moscow)');
      expect(first['location'], 'Офис, Москва');
      expect(
        first['description'],
        'Первая строка\nВторая строка с запятой, и точкой с запятой;',
      );
      expect(first['organizer'], 'Иван Петров <ivan@example.ru>');
      expect(
        first['attendees'],
        'Мария Сидорова <maria@example.ru>; Пётр <petr@example.ru>',
      );
      expect(first['uid'], 'event-1@example.ru');
      expect(first['rrule'], 'FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=31');
      expect(first['categories'], 'Работа,Праздники');

      final second = rows[1];
      expect(second['summary'], 'Короткое событие');
      expect(second['start'], '2027-01-01');
      expect(second['end'], '2027-01-02');
      expect(second['attendees'], '');
      expect(second['description'], '');
      for (final row in rows) {
        expect(row.keys.toList(), IcsParser.columns);
      }
    });

    test('нормализация дат: Z, TZID, DATE, секунды, исходное', () {
      const ics =
          'BEGIN:VCALENDAR\r\n'
          'BEGIN:VEVENT\r\n'
          'SUMMARY:UTC\r\n'
          'DTSTART:20261231T100000Z\r\n'
          'DTEND:20261231T100030Z\r\n'
          'END:VEVENT\r\n'
          'BEGIN:VEVENT\r\n'
          'SUMMARY:Местное\r\n'
          'DTSTART;TZID=Asia/Yekaterinburg:20270101T090000\r\n'
          'END:VEVENT\r\n'
          'BEGIN:VEVENT\r\n'
          'SUMMARY:Дата\r\n'
          'DTSTART;VALUE=DATE:20270102\r\n'
          'END:VEVENT\r\n'
          'BEGIN:VEVENT\r\n'
          'SUMMARY:Странное\r\n'
          'DTSTART:завтра\r\n'
          'END:VEVENT\r\n'
          'END:VCALENDAR\r\n';
      final rows = IcsParser.parse(ics);
      expect(rows[0]['start'], '2026-12-31 10:00');
      expect(rows[0]['end'], '2026-12-31 10:00:30');
      expect(rows[1]['start'], '2027-01-01 09:00 (Asia/Yekaterinburg)');
      expect(rows[2]['start'], '2027-01-02');
      expect(rows[3]['start'], 'завтра');
    });

    test('bytes и parseFile', () async {
      final bom = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(icsSample)];
      expect(IcsParser.parseBytes(bom).length, 2);
      final cp = <int>[
        ...cp1251Bytes(
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Встреча\r\n'
          'DTSTART:20270101T120000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
        ),
      ];
      final rows = IcsParser.parseBytes(cp);
      expect(rows.single['summary'], 'Встреча');
      expect(rows.single['start'], '2027-01-01 12:00');

      final dir = await Directory.systemTemp.createTemp('omniforge_ics_test_');
      try {
        final file = File('${dir.path}/calendar.ics');
        await file.writeAsBytes(utf8.encode(icsSample));
        expect((await IcsParser.parseFile(file)).length, 2);
        await expectLater(
          IcsParser.parseFile(File('${dir.path}/missing.ics')),
          throwsA(isA<IcsParseException>()),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('битые события: lenient пропускает, strict бросает', () {
      const unclosed =
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Без конца\r\n';
      expect(IcsParser.parse(unclosed), isEmpty);
      expect(
        () => IcsParser.parse(unclosed, strict: true),
        throwsA(isA<IcsParseException>()),
      );

      const emptyEvent =
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
      expect(IcsParser.parse(emptyEvent), isEmpty);
      expect(
        () => IcsParser.parse(emptyEvent, strict: true),
        throwsA(isA<IcsParseException>()),
      );

      const malformed =
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nПЛОХАЯ СТРОКА\r\n'
          'SUMMARY:Ок\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
      expect(IcsParser.parse(malformed).single['summary'], 'Ок');
      expect(
        () => IcsParser.parse(malformed, strict: true),
        throwsA(isA<IcsParseException>()),
      );
    });

    test('toCsv и toXlsxBytes', () {
      final rows = IcsParser.parse(icsSample);
      final csv = IcsParser.toCsv(rows);
      expect(csv.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
      final text = utf8.decode(csv.sublist(3));
      expect(text.split('\r\n').first, IcsParser.csvHeaders.join(','));
      expect(text, contains('Новогодняя встреча'));
      expect(text, contains('2026-12-31 10:00 (Europe/Moscow)'));

      final xlsx = IcsParser.toXlsxBytes(rows);
      expect(xlsx.sublist(0, 2), <int>[0x50, 0x4B]);
      final archive = ZipDecoder().decodeBytes(xlsx);
      final sheet = archive.findFile('xl/worksheets/sheet1.xml');
      expect(sheet, isNotNull);
      final sheetXml = utf8.decode(sheet!.readBytes()!);
      expect(sheetXml, contains('Тема'));
      expect(sheetXml, contains('Новогодняя встреча'));
      final workbook = utf8.decode(
        archive.findFile('xl/workbook.xml')!.readBytes()!,
      );
      expect(workbook, contains('События'));
    });
  });
}
