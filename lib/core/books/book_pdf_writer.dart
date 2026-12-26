import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../pdf/pdf_overlay_builder.dart';
import 'book_document.dart';

/// Генератор читаемого PDF из [BookDocument] на `pdf 3.14` + Roboto.
///
/// A4, поля, заголовок/авторы, главы с переносами строк по ширине (кириллица и
/// латиница), автоматическая многостраничная пагинация и нумерация страниц.
class BookPdfWriter {
  const BookPdfWriter();

  static final RegExp _controlChars = RegExp(
    r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]',
  );
  static final RegExp _blankLines = RegExp(r'\n\s*\n');

  /// Убирает управляющие символы и нормализует пробелы/переводы строк.
  ///
  /// Символы `(`, `)`, `\` и другие спецсимволы PDF экранируются библиотекой
  /// `pdf` при записи содержимого потока.
  static String sanitizeText(String text) {
    return text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\t', ' ')
        .replaceAll('\u00A0', ' ')
        .replaceAll(_controlChars, '');
  }

  Future<Uint8List> build(BookDocument book, {String? title}) async {
    final regular = await PdfFonts.regular();
    final bold = await PdfFonts.bold();
    final document = pw.Document(compress: true);
    final headingTitle = sanitizeText((title ?? book.displayTitle).trim());
    final authorLine = sanitizeText(book.authorLine.trim());
    final bodyStyle = pw.TextStyle(font: regular, fontSize: 11, lineSpacing: 3);
    final widgets = <pw.Widget>[];

    if (headingTitle.isNotEmpty) {
      widgets.add(
        pw.Text(
          headingTitle,
          textAlign: pw.TextAlign.center,
          style: pw.TextStyle(font: bold, fontSize: 22, lineSpacing: 2),
        ),
      );
    }
    if (authorLine.isNotEmpty) {
      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 10),
          child: pw.Text(
            authorLine,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
              font: regular,
              fontSize: 12,
              color: PdfColors.grey800,
            ),
          ),
        ),
      );
    }
    if (widgets.isNotEmpty) {
      widgets.add(pw.SizedBox(height: 24));
    }

    for (final chapter in book.chapters) {
      final chapterTitle = sanitizeText(chapter.title.trim());
      if (chapterTitle.isNotEmpty) {
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 14, bottom: 8),
            child: pw.Text(
              chapterTitle,
              style: pw.TextStyle(font: bold, fontSize: 15, lineSpacing: 2),
            ),
          ),
        );
      }
      final body = sanitizeText(chapter.plainBody);
      for (final paragraph in _paragraphs(body)) {
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 8),
            child: pw.Text(
              paragraph,
              style: bodyStyle,
              textAlign: pw.TextAlign.justify,
              overflow: pw.TextOverflow.span,
            ),
          ),
        );
      }
    }
    if (widgets.isEmpty) {
      widgets.add(pw.SizedBox(height: 12));
    }

    final footerStyle = pw.TextStyle(
      font: regular,
      fontSize: 9,
      color: PdfColors.grey700,
    );
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(52, 56, 52, 56),
        maxPages: 2000,
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
        footer: (context) => pw.Container(
          alignment: pw.Alignment.centerRight,
          margin: const pw.EdgeInsets.only(top: 12),
          child: pw.Text(
            '${context.pageNumber} / ${context.pagesCount}',
            style: footerStyle,
          ),
        ),
        build: (_) => widgets,
      ),
    );
    return document.save();
  }

  List<String> _paragraphs(String text) {
    final normalized = text.trim();
    if (normalized.isEmpty) return const <String>[];
    return normalized
        .split(_blankLines)
        .map((paragraph) => paragraph.trim())
        .where((paragraph) => paragraph.isNotEmpty)
        .toList(growable: false);
  }
}
