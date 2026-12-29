import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/eml_parser.dart';
import 'package:omniforge/core/mail/mail_eml_writer.dart';

void main() {
  test('emailMessageToEml: шапка, alternative-тело, вложения, roundtrip', () {
    final message = EmailMessage(
      subject: 'Отчёт за декабрь — тест',
      from: const EmailAddress(name: 'Иван Петров', email: 'ivan@example.ru'),
      to: const <EmailAddress>[
        EmailAddress(name: 'Мария', email: 'maria@example.ru'),
      ],
      cc: const <EmailAddress>[EmailAddress(email: 'cc@example.ru')],
      date: DateTime.utc(2026, 12, 29, 10, 15, 30),
      messageId: '<msg@example.ru>',
      inReplyTo: '<parent@example.ru>',
      references: const <String>['<root@example.ru>', '<parent@example.ru>'],
      textBody: 'Привет!\nТекстовая версия.',
      htmlBody: '<p>Привет! <b>HTML</b> версия.</p>',
      attachments: <EmailAttachment>[
        EmailAttachment(
          filename: 'отчёт.pdf',
          contentType: 'application/pdf',
          bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
          size: 4,
          isInline: true,
          contentId: 'cid-1',
        ),
      ],
    );
    final eml = emailMessageToEml(message);
    expect(utf8.decode(eml), contains('MIME-Version: 1.0'));

    final parsed = parseEmlBytes(eml);
    expect(parsed.subject, 'Отчёт за декабрь — тест');
    expect(parsed.from!.name, 'Иван Петров');
    expect(parsed.from!.email, 'ivan@example.ru');
    expect(parsed.to.single.name, 'Мария');
    expect(parsed.to.single.email, 'maria@example.ru');
    expect(parsed.cc.single.email, 'cc@example.ru');
    expect(parsed.date, DateTime.utc(2026, 12, 29, 10, 15, 30));
    expect(parsed.messageId, '<msg@example.ru>');
    expect(parsed.inReplyTo, '<parent@example.ru>');
    expect(parsed.references, <String>[
      '<root@example.ru>',
      '<parent@example.ru>',
    ]);
    expect(parsed.textBody, 'Привет!\nТекстовая версия.');
    expect(parsed.htmlBody, '<p>Привет! <b>HTML</b> версия.</p>');
    expect(parsed.attachments.length, 1);
    final attachment = parsed.attachments.single;
    expect(attachment.filename, 'отчёт.pdf');
    expect(attachment.contentType, 'application/pdf');
    expect(attachment.bytes, <int>[1, 2, 3, 4]);
    expect(attachment.size, 4);
    expect(attachment.isInline, isTrue);
    expect(attachment.contentId, 'cid-1');
  });
}
