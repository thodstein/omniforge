import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/email_html.dart';
import 'package:omniforge/core/mail/email_message.dart';
import 'package:omniforge/core/mail/email_pdf_builder.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';

bool looksLikePdf(List<int> bytes) {
  if (bytes.length < 200) return false;
  final head = String.fromCharCodes(bytes.sublist(0, 5));
  final tail = latin1.decode(bytes.sublist(bytes.length - 32));
  return head == '%PDF-' && tail.contains('%%EOF');
}

int pdfPageCount(List<int> bytes) {
  final text = latin1.decode(bytes);
  final matches = RegExp(r'/Count\s+(\d+)').allMatches(text);
  var max = 0;
  for (final match in matches) {
    final value = int.tryParse(match.group(1)!) ?? 0;
    if (value > max) max = value;
  }
  return max;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    PdfFonts.loader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    PdfFonts.resetCache();
  });

  test('EmailHtmlParser: базовое форматирование, сущности, безопасность', () {
    const html =
        '<html><head><title>T</title><style>body{color:red}</style></head>'
        '<body>'
        '<h1>Заголовок</h1>'
        '<p>Привет <b>жирный</b> и <i>курсив</i>, '
        '<a href="https://example.ru">ссылка</a> &laquo;кавычки&raquo; '
        '&amp; сущности &#8212; тире<!-- комментарий --></p>'
        '<ul><li>Пункт 1</li><li>Пункт 2</li></ul>'
        '<ol><li>Первый</li><li>Второй</li></ol>'
        '<table><tr><th>Имя</th><th>Сумма</th></tr>'
        '<tr><td>Иван</td><td>100</td></tr></table>'
        '<script>alert("x")</script>'
        '<img src="x.png" alt="pic">'
        '<p>Строка 1<br>Строка 2</p>'
        '</body></html>';
    final blocks = EmailHtmlParser.parse(html);
    final kinds = blocks.map((b) => b.kind).toList();
    expect(kinds.first, EmailHtmlBlockKind.heading);
    expect(blocks.first.headingLevel, 1);
    expect(blocks.first.text, 'Заголовок');

    final allText = blocks.map((b) => '${b.prefix}${b.text}').join('\n');
    expect(allText, contains('Привет жирный и курсив'));
    expect(allText, contains('ссылка'));
    expect(allText, contains('https://example.ru'));
    expect(allText, contains('«кавычки» & сущности — тире'));
    expect(allText, isNot(contains('alert')));
    expect(allText, isNot(contains('color:red')));
    expect(allText, isNot(contains('комментарий')));
    expect(allText, contains('• Пункт 1'));
    expect(allText, contains('1. Первый'));
    expect(allText, contains('2. Второй'));
    expect(allText, contains('Имя | Сумма'));
    expect(allText, contains('Иван | 100'));
    expect(allText, contains('Строка 1\nСтрока 2'));

    final paragraph = blocks.firstWhere(
      (b) => b.kind == EmailHtmlBlockKind.paragraph,
    );
    expect(
      paragraph.runs.any((r) => r.bold && r.text.contains('жирный')),
      isTrue,
    );
    expect(
      paragraph.runs.any((r) => r.italic && r.text.contains('курсив')),
      isTrue,
    );
    expect(
      paragraph.runs.any((r) => r.isLink && r.text.contains('ссылка')),
      isTrue,
    );

    final plain = EmailHtmlParser.toPlainText(html);
    expect(plain, contains('Привет жирный и курсив'));
    expect(plain, contains('«кавычки» & сущности — тире'));
    expect(plain, isNot(contains('alert')));
    expect(
      EmailHtmlParser.decodeEntities('&nbsp;&#171;x&#xBB;&unknown;'),
      ' «x»&unknown;',
    );
  });

  test(
    'PDF: шапка, текст, вложения, кириллица, эмодзи и длинные строки',
    () async {
      final message = EmailMessage(
        subject: 'Отчёт за декабрь',
        from: const EmailAddress(name: 'Иван Петров', email: 'ivan@example.ru'),
        to: const <EmailAddress>[
          EmailAddress(name: 'Мария Сидорова', email: 'maria@example.ru'),
        ],
        cc: const <EmailAddress>[EmailAddress(email: 'cc@example.ru')],
        replyTo: const <EmailAddress>[EmailAddress(email: 'reply@example.ru')],
        date: DateTime.utc(2026, 12, 27, 7, 15),
        dateRaw: 'Sun, 27 Dec 2026 10:15:00 +0300',
        textBody:
            'Здравствуйте!\n'
            '${'Очень длинная строка текста письма ' * 20}\n'
            '😀👍 эмодзи и длинноеслово${'x' * 250} конец.\n'
            'Табуляция:\tколонка',
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'Отчёт.pdf',
            contentType: 'application/pdf',
            bytes: Uint8List(1536),
            size: 1536,
          ),
          EmailAttachment(
            filename: 'картинка.png',
            contentType: 'image/png',
            bytes: Uint8List(12),
            size: 12,
            isInline: true,
            contentId: 'cid-1',
          ),
        ],
      );
      final pdf = await buildEmailPdf(message);
      expect(looksLikePdf(pdf), isTrue);
      expect(pdf.length, greaterThan(1024));
      expect(pdfPageCount(pdf), greaterThanOrEqualTo(1));
    },
  );

  test('PDF: длинное тело даёт несколько страниц', () async {
    final body = List<String>.generate(
      180,
      (i) => 'Строка ${i + 1}: проверка многостраничной вёрстки письма.',
    ).join('\n');
    final message = EmailMessage(
      subject: 'Длинное письмо',
      from: const EmailAddress(email: 'a@b.ru'),
      to: const <EmailAddress>[EmailAddress(email: 'c@d.ru')],
      textBody: body,
    );
    final pdf = await buildEmailPdf(message);
    expect(looksLikePdf(pdf), isTrue);
    expect(pdfPageCount(pdf), greaterThan(1));
    expect(pdf.length, greaterThan(5000));
  });

  test('PDF: HTML-тело с форматированием и длинными переносами', () async {
    final html = StringBuffer()
      ..write('<html><body>')
      ..write('<h1>Заголовок письма</h1>')
      ..write('<p>Привет, <b>Иван</b>! <i>Курсив</i> и ')
      ..write('<a href="https://example.ru/docs">ссылка на документ</a>.')
      ..write(' &laquo;Кавычки&raquo; &amp; &lt;сущности&gt;.</p>')
      ..write('<ul><li>Пункт списка 1</li><li>Пункт списка 2</li></ul>')
      ..write('<style>.x{display:none}</style><script>alert(1)</script>')
      ..write('<table><tr><td>Ячейка A</td><td>Ячейка B</td></tr></table>')
      ..write('<p>${'длинноеслово' * 60}</p>')
      ..write(List<String>.filled(120, '<p>Абзац текста письма.</p>').join())
      ..write('</body></html>');
    final message = EmailMessage(
      subject: 'HTML письмо',
      from: const EmailAddress(name: 'Отправитель', email: 'from@example.ru'),
      to: const <EmailAddress>[
        EmailAddress(name: 'Получатель', email: 'to@example.ru'),
      ],
      htmlBody: html.toString(),
    );
    final pdf = await buildEmailPdf(message);
    expect(looksLikePdf(pdf), isTrue);
    expect(pdfPageCount(pdf), greaterThan(1));
  });

  test(
    'PDF: пустое тело, HTML без видимого текста, title и вложения',
    () async {
      const empty = EmailMessage(subject: 'Пустое');
      final pdfEmpty = await buildEmailPdf(empty);
      expect(looksLikePdf(pdfEmpty), isTrue);
      expect(pdfPageCount(pdfEmpty), 1);

      const widgetsOnly = EmailMessage(
        subject: 'Только HTML-обёртка',
        htmlBody: '<html><body><img src="x.png"></body></html>',
        textBody: 'Запасной текст',
      );
      final pdfFallback = await buildEmailPdf(widgetsOnly);
      expect(looksLikePdf(pdfFallback), isTrue);

      final noList = await buildEmailPdf(
        EmailMessage(
          subject: 'Вложения скрыты',
          textBody: 'Текст',
          attachments: <EmailAttachment>[
            EmailAttachment(
              filename: 'a.bin',
              contentType: 'application/octet-stream',
              bytes: Uint8List(0),
              size: 0,
            ),
          ],
        ),
        title: 'Пользовательский заголовок',
        includeAttachmentsList: false,
      );
      expect(looksLikePdf(noList), isTrue);
    },
  );

  test(
    'EmailHtmlBuilder: шапка, тело, вложения и вложенные письма без дублей',
    () {
      final deep = const EmailMessage(
        subject: 'Глубокое письмо',
        from: EmailAddress(email: 'deep@example.ru'),
        to: <EmailAddress>[EmailAddress(email: 'to-deep@example.ru')],
        textBody: 'Глубокий текст',
      );
      final inner = EmailMessage(
        subject: 'Вложенное <письмо>',
        from: const EmailAddress(name: 'Внутренний', email: 'inner@example.ru'),
        to: const <EmailAddress>[EmailAddress(email: 'to@example.ru')],
        date: DateTime.utc(2026, 12, 28, 9, 30),
        textBody: 'Текст вложенного письма',
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'inner.pdf',
            contentType: 'application/pdf',
            bytes: Uint8List(10),
            size: 10,
          ),
        ],
        embeddedMessages: <EmailMessage>[deep],
      );
      final outer = EmailMessage(
        subject: 'Внешнее <script>',
        from: const EmailAddress(name: 'Внешний', email: 'outer@example.ru'),
        to: const <EmailAddress>[EmailAddress(email: 'dest@example.ru')],
        textBody: 'Внешний текст <b>',
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'file.txt',
            contentType: 'text/plain',
            bytes: Uint8List(3),
            size: 3,
          ),
          EmailAttachment(
            filename: 'inner.eml',
            contentType: 'message/rfc822',
            bytes: Uint8List(20),
            size: 20,
            isEmbeddedMessage: true,
          ),
        ],
        embeddedMessages: <EmailMessage>[inner],
      );

      final html = EmailHtmlBuilder.build(outer);
      expect(html, startsWith('<!DOCTYPE html>'));
      expect(html, contains('<h1>Внешнее &lt;script&gt;</h1>'));
      expect(html, contains('Внешний текст &lt;b&gt;'));
      expect(html, contains('Вложения (1)'));
      expect(html, contains('file.txt'));
      expect(html, isNot(contains('inner.eml')));
      expect(html, contains('Вложенное письмо: Вложенное &lt;письмо&gt;'));
      expect(html, contains('Текст вложенного письма'));
      expect(html, contains('inner.pdf'));
      expect(html, contains('Вложенное письмо: Глубокое письмо'));
      expect(html, contains('Глубокий текст'));
      expect(RegExp('Вложенное письмо:').allMatches(html).length, 2);
      expect(RegExp(r'Вложения \(1\)').allMatches(html).length, 2);

      final sanitized = EmailHtmlBuilder.build(
        const EmailMessage(
          subject: 'HTML',
          htmlBody:
              '<p>Привет <b>жирный</b>'
              '<script>alert(1)</script></p>',
        ),
      );
      expect(sanitized, contains('Привет'));
      expect(sanitized, contains('<strong>'));
      expect(sanitized, contains('жирный</strong>'));
      expect(sanitized, isNot(contains('alert')));
      expect(sanitized, isNot(contains('<script')));
    },
  );

  test('EmailHtmlBuilder: лимит отображаемых вложенных писем', () {
    final many = EmailMessage(
      subject: 'Лимит',
      embeddedMessages: <EmailMessage>[
        for (var i = 0; i < 25; i++)
          EmailMessage(subject: 'Письмо $i', textBody: 'Текст $i'),
      ],
    );
    final html = EmailHtmlBuilder.build(many);
    expect(html, contains('Часть вложенных писем не показана'));
    expect(RegExp('Вложенное письмо:').allMatches(html).length, 20);
  });

  test(
    'PDF: вложенные письма рендерятся рекурсивно и добавляют страницы',
    () async {
      final longBody = List<String>.generate(
        120,
        (i) => 'Строка вложенного письма ${i + 1}: проверка вёрстки.',
      ).join('\n');
      final inner = EmailMessage(
        subject: 'Вложенное письмо',
        from: const EmailAddress(name: 'Внутренний', email: 'inner@example.ru'),
        to: const <EmailAddress>[EmailAddress(email: 'to@example.ru')],
        date: DateTime.utc(2026, 12, 28, 9, 30),
        textBody: longBody,
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'inner.pdf',
            contentType: 'application/pdf',
            bytes: Uint8List(12),
            size: 12,
          ),
        ],
      );
      final outer = EmailMessage(
        subject: 'Внешнее письмо',
        from: const EmailAddress(email: 'outer@example.ru'),
        to: const <EmailAddress>[EmailAddress(email: 'dest@example.ru')],
        textBody: 'Короткий внешний текст',
        attachments: <EmailAttachment>[
          EmailAttachment(
            filename: 'inner.eml',
            contentType: 'message/rfc822',
            bytes: Uint8List(10),
            size: 10,
            isEmbeddedMessage: true,
          ),
        ],
        embeddedMessages: <EmailMessage>[inner],
      );
      final outerOnly = EmailMessage(
        subject: outer.subject,
        from: outer.from,
        to: outer.to,
        textBody: outer.textBody,
        attachments: outer.attachments,
      );
      final pdfWithoutEmbedded = await buildEmailPdf(outerOnly);
      expect(pdfPageCount(pdfWithoutEmbedded), 1);

      final pdf = await buildEmailPdf(outer);
      expect(looksLikePdf(pdf), isTrue);
      expect(pdfPageCount(pdf), greaterThan(1));
      expect(pdfPageCount(pdf), greaterThan(pdfPageCount(pdfWithoutEmbedded)));
      expect(pdf.length, greaterThan(5000));
    },
  );
}
