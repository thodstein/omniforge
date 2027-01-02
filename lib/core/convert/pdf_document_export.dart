import 'dart:typed_data';

import '../markdown/markdown_converter.dart';
import '../markdown/markdown_tables.dart';
import '../ocr/xlsx_writer.dart';
import '../pdf/pdf_extraction.dart';

/// Ошибка экспорта текста PDF в документ или таблицу.
class PdfDocumentExportException implements Exception {
  const PdfDocumentExportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Экспорт текстового слоя PDF в DOCX, EPUB и XLSX (чистый Dart).
///
/// DOCX и EPUB строятся из Markdown-представления [PdfTextExport.toMarkdown]
/// (заголовок документа и разделители страниц → главы/разделы), XLSX — из
/// страниц текста: лист на страницу, строки текста — строки колонки A.
abstract final class PdfDocumentExport {
  /// PDF-текст → DOCX (OOXML).
  static Uint8List toDocx(String rawText, {required String title}) {
    final markdown = PdfTextExport.toMarkdown(rawText, title: title);
    try {
      return MarkdownConverter.toDocx(markdown, title: title);
    } on MarkdownException catch (error) {
      throw PdfDocumentExportException(error.message);
    }
  }

  /// PDF-текст → EPUB 3 (заголовок и разделы по страницам).
  static Uint8List toEpub(String rawText, {required String title}) {
    final markdown = PdfTextExport.toMarkdown(rawText, title: title);
    try {
      return MarkdownConverter.toEpub(markdown, title: title);
    } on MarkdownException catch (error) {
      throw PdfDocumentExportException(error.message);
    }
  }

  /// PDF-текст → XLSX: лист на каждую страницу, строки текста — строки
  /// таблицы (колонка A). Пустые страницы пропускаются.
  static Uint8List toXlsx(String rawText, {required String title}) {
    final pages = PdfTextExport.pagesOf(rawText);
    final sheets = <XlsxSheet>[];
    for (var index = 0; index < pages.length; index++) {
      final page = pages[index];
      if (page.trim().isEmpty) continue;
      final rows = <List<Object?>>[
        for (final line in page.split('\n')) <Object?>[line],
      ];
      sheets.add(XlsxSheet(name: 'Страница ${index + 1}', rows: rows));
    }
    if (sheets.isEmpty) {
      throw PdfDocumentExportException(
        'В PDF нет текста для таблицы «$title».',
      );
    }
    return XlsxWriter.write(sheets: sheets);
  }
}
