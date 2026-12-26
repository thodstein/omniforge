import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/books/book_document.dart';
import 'package:omniforge/core/books/book_pdf_writer.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    PdfFonts.loader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    PdfFonts.resetCache();
  });

  String header(List<int> bytes) =>
      latin1.decode(bytes.sublist(0, 5), allowInvalid: true);
  String tail(List<int> bytes) =>
      latin1.decode(bytes.sublist(bytes.length - 16), allowInvalid: true);
  int pageObjects(List<int> bytes) {
    final text = latin1.decode(bytes, allowInvalid: true);
    return RegExp(r'/Type\s*/Page\b').allMatches(text).length;
  }

  test('BookPdfWriter.sanitizeText нормализует переводы строк и управляющие символы', () {
    expect(BookPdfWriter.sanitizeText('a\r\nb\tc\u0000d\u00A0e'), 'a\nb cd e');
  });

  test(
    'сборка PDF: %PDF-, %%EOF, ненулевой размер, кириллица/латиница',
    () async {
      final book = BookDocument(
        title: 'Тестовая книга (PDF)',
        authors: const <String>['Иван Автор'],
        language: 'ru',
        chapters: <BookChapter>[
          const BookChapter(
            title: 'Глава 1',
            text:
                'Привет, мир! Это проверка кириллицы и Latin text.\n\n'
                'Второй абзац со скобками (), обратным слэшем \\ и <углами>.',
          ),
          BookChapter.fromHtml(
            '<h2>Раздел</h2><p>Текст <strong>жирный</strong> и <em>курсив</em>.</p>',
            title: 'Глава 2',
          ),
        ],
      );
      final bytes = await const BookPdfWriter().build(book);
      expect(bytes.length, greaterThan(1000));
      expect(header(bytes), '%PDF-');
      expect(tail(bytes), contains('%%EOF'));
      expect(pageObjects(bytes), greaterThanOrEqualTo(1));

      final withTitle = await const BookPdfWriter().build(
        book,
        title: 'Другое название',
      );
      expect(header(withTitle), '%PDF-');
      expect(withTitle.length, greaterThan(1000));
      expect(tail(withTitle), contains('%%EOF'));
    },
  );

  test('длинная книга автоматически разбивается на несколько страниц', () async {
    const base =
        'Длинный текст для проверки переноса строк по ширине страницы '
        'и автоматической пагинации: кириллица, Latin letters, цифры 0123456789. ';
    final paragraphs = List<String>.generate(
      80,
      (index) => 'Абзац ${index + 1}. $base$base',
    );
    final book = BookDocument(
      title: 'Длинная книга',
      authors: const <String>['Автор'],
      chapters: <BookChapter>[
        BookChapter(title: 'Глава', text: paragraphs.join('\n\n')),
      ],
    );
    final bytes = await const BookPdfWriter().build(book);
    expect(header(bytes), '%PDF-');
    expect(tail(bytes), contains('%%EOF'));
    expect(bytes.length, greaterThan(15000));
    expect(pageObjects(bytes), greaterThan(3));
  });

  test('пустая книга и спецсимволы не ломают сборку', () async {
    final empty = await const BookPdfWriter().build(const BookDocument());
    expect(header(empty), '%PDF-');
    expect(tail(empty), contains('%%EOF'));
    expect(empty.length, greaterThan(500));

    final weird = await const BookPdfWriter().build(
      const BookDocument(
        title: 'Символы () \\ <> & "кавычки"',
        authors: <String>['A & B'],
        chapters: <BookChapter>[
          BookChapter(
            title: 'Глава ()',
            text: 'Строка с (скобками) и \\слэшем\\ и <тегами> & амперсандом.\u0007',
          ),
        ],
      ),
    );
    expect(header(weird), '%PDF-');
    expect(tail(weird), contains('%%EOF'));
  });
}
