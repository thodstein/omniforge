import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;

import '../data/structured_data.dart';
import '../mail/email_message.dart';
import 'html_to_markdown.dart';
import 'markdown_books.dart';
import 'markdown_docx.dart';
import 'markdown_dom.dart';
import 'markdown_pdf.dart';
import 'markdown_pptx.dart';
import 'markdown_readers.dart';
import 'markdown_tables.dart';

/// Единая точка конвертаций Markdown (в/из) на чистом Dart.
///
/// В Markdown: HTML, DOCX, PPTX, XLSX/CSV/TSV, JSON/YAML/XML, EML/MSG.
/// Из Markdown: HTML, TXT, PDF, DOCX, EPUB, FB2, XLSX, CSV, TSV.
/// Дополнительно (на Windows) доступны маршруты Pandoc/LibreOffice.
abstract final class MarkdownConverter {
  /// Markdown → HTML-фрагмент.
  static String toHtmlFragment(String markdown) =>
      MarkdownHtml.fragment(markdown);

  /// Markdown → автономный HTML5-документ.
  static String toHtmlDocument(String markdown, {String title = ''}) {
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : titleOf(markdown, fallback: 'Документ');
    return MarkdownHtml.document(
      effectiveTitle,
      MarkdownHtml.fragment(markdown),
    );
  }

  /// Markdown → простой текст (без разметки).
  static String toPlainText(String markdown) {
    final fragment = MarkdownHtml.fragment(markdown);
    if (fragment.isEmpty) return '';
    final text = HtmlToMarkdown.toPlainText(fragment).trim();
    return text.isEmpty ? '' : '$text\n';
  }

  /// Заголовок документа: первый `h1`, иначе [fallback].
  static String titleOf(String markdown, {String fallback = 'Документ'}) {
    for (final node in MarkdownHtml.nodesFromMarkdown(markdown)) {
      if (node is dom.Element && (node.localName ?? '').toLowerCase() == 'h1') {
        final text = node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (text.isNotEmpty) return text;
      }
    }
    return fallback;
  }

  static Future<Uint8List> toPdf(String markdown, {String title = ''}) {
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : titleOf(markdown);
    return const MarkdownPdfWriter().write(markdown, title: effectiveTitle);
  }

  static Uint8List toDocx(String markdown, {String title = ''}) {
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : titleOf(markdown);
    return MarkdownDocxWriter.write(markdown, title: effectiveTitle);
  }

  static Uint8List toPptx(String markdown, {String title = ''}) {
    final effectiveTitle = title.trim().isNotEmpty
        ? title.trim()
        : titleOf(markdown);
    return MarkdownPptxWriter.write(markdown, title: effectiveTitle);
  }

  static Uint8List toEpub(
    String markdown, {
    String title = '',
    String language = 'ru',
    List<String> authors = const <String>[],
  }) {
    return MarkdownEpubWriter.write(
      markdown,
      title: title,
      language: language,
      authors: authors,
    );
  }

  static Uint8List toFb2(
    String markdown, {
    String title = '',
    String language = 'ru',
    List<String> authors = const <String>[],
  }) {
    return MarkdownFb2Writer.write(
      markdown,
      title: title,
      language: language,
      authors: authors,
    );
  }

  /// Markdown → XLSX (каждая GFM-таблица — отдельный лист).
  static Uint8List toXlsx(String markdown) {
    final tables = MarkdownTables.extract(markdown);
    return MarkdownTables.rowsToXlsx(tables);
  }

  /// Markdown → CSV/TSV (GFM-таблицы).
  static Uint8List toDelimited(String markdown, {required bool tsv}) {
    final tables = MarkdownTables.extract(markdown);
    final text = MarkdownTables.tablesToDelimited(tables, tsv: tsv);
    return Uint8List.fromList(utf8.encode(text));
  }

  /// Обычный текст → Markdown (нормализация переводов строк и хвостовых
  /// пробелов; пустой результат — ошибка).
  static String fromPlainText(String text) {
    final normalized = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+$'), ''))
        .join('\n')
        .trim();
    if (normalized.isEmpty) {
      throw const MarkdownException('Текстовый документ пуст.');
    }
    return '$normalized\n';
  }

  /// HTML → Markdown.
  static String fromHtml(String html) {
    final markdown = HtmlToMarkdown.convert(html);
    if (markdown.trim().isEmpty) {
      throw const MarkdownException('Документ HTML пуст.');
    }
    return markdown;
  }

  /// DOCX → Markdown.
  static String fromDocx(List<int> bytes) {
    final markdown = DocxToMarkdown.convert(bytes);
    if (markdown.trim().isEmpty) {
      throw const MarkdownException('Документ DOCX не содержит текста.');
    }
    return markdown;
  }

  /// PPTX → Markdown.
  static String fromPptx(List<int> bytes) {
    final markdown = PptxToMarkdown.convert(bytes);
    if (markdown.trim().isEmpty) {
      throw const MarkdownException('Презентация PPTX не содержит текста.');
    }
    return markdown;
  }

  /// XLSX → Markdown (таблицы листов).
  static String fromXlsx(
    List<int> bytes, {
    String? sheetName,
    bool? includeSheetHeadings,
  }) {
    return MarkdownTables.fromXlsxBytes(
      bytes,
      sheetName: sheetName,
      includeSheetHeadings: includeSheetHeadings,
    );
  }

  /// CSV/TSV → Markdown.
  static String fromDelimited(List<int> bytes, StructuredFormat format) =>
      MarkdownTables.fromDelimitedBytes(bytes, format);

  /// JSON/YAML/XML → Markdown.
  static String fromStructured(List<int> bytes, StructuredFormat format) =>
      MarkdownTables.fromStructuredBytes(bytes, format);

  /// Письмо (EML/MSG) → Markdown: шапка, тело, вложения и вложенные письма
  /// (рекурсивно до [maxEmbeddedMessageDepth], не более 20 писем).
  static String fromEmail(EmailMessage message) {
    final buffer = StringBuffer();
    final budget = _EmailMarkdownBudget(20);
    _writeEmailMarkdown(buffer, message, 0, budget, isRoot: true);
    if (budget.truncated) {
      buffer.writeln();
      buffer.writeln(
        '_Часть вложенных писем не показана (лимит вложенности)._',
      );
    }
    final result = buffer.toString().trim();
    if (result.isEmpty) {
      throw const MarkdownException('Письмо не содержит данных.');
    }
    return '$result\n';
  }

  static void _writeEmailMarkdown(
    StringBuffer buffer,
    EmailMessage message,
    int depth,
    _EmailMarkdownBudget budget, {
    required bool isRoot,
  }) {
    final subject = message.subject.trim();
    if (isRoot) {
      buffer.writeln('# ${subject.isEmpty ? 'Письмо без темы' : subject}');
    } else {
      final heading = subject.isEmpty
          ? 'Вложенное письмо'
          : 'Вложенное письмо: $subject';
      final level = depth + 1 > 6 ? 6 : depth + 1;
      buffer.writeln('${'#' * level} $heading');
    }
    buffer.writeln();
    final from = message.from;
    if (from != null) buffer.writeln('- **От:** ${from.display}');
    if (message.to.isNotEmpty) {
      buffer.writeln(
        '- **Кому:** ${message.to.map((address) => address.display).join(', ')}',
      );
    }
    if (message.cc.isNotEmpty) {
      buffer.writeln(
        '- **Копия:** ${message.cc.map((address) => address.display).join(', ')}',
      );
    }
    if (message.bcc.isNotEmpty) {
      buffer.writeln(
        '- **Скрытая копия:** ${message.bcc.map((address) => address.display).join(', ')}',
      );
    }
    if (message.replyTo.isNotEmpty) {
      buffer.writeln(
        '- **Ответить:** ${message.replyTo.map((address) => address.display).join(', ')}',
      );
    }
    final date = message.date;
    if (date != null) {
      buffer.writeln('- **Дата:** ${date.toUtc().toIso8601String()}');
    } else if ((message.dateRaw ?? '').trim().isNotEmpty) {
      buffer.writeln('- **Дата:** ${message.dateRaw!.trim()}');
    }
    final attachments = message.displayAttachments;
    if (attachments.isNotEmpty) {
      buffer.writeln('- **Вложения:** ${attachments.length}');
    }
    if (message.embeddedMessages.isNotEmpty) {
      buffer.writeln(
        '- **Вложенные письма:** ${message.embeddedMessages.length}',
      );
    }
    buffer.writeln();
    if (isRoot) {
      buffer.writeln('---');
      buffer.writeln();
    }

    String? body;
    final html = message.htmlBody;
    if (html != null && html.trim().isNotEmpty) {
      final converted = HtmlToMarkdown.convert(html).trim();
      if (converted.isNotEmpty) body = converted;
    }
    if (body == null) {
      final text = message.textBody;
      if (text != null && text.trim().isNotEmpty) body = text.trim();
    }
    if (body != null && body.isNotEmpty) {
      buffer.writeln(body);
      buffer.writeln();
    }

    final bodyAttachments = attachments.where(
      (attachment) => !attachment.isInline,
    );
    if (bodyAttachments.isNotEmpty) {
      buffer.writeln('## Вложения');
      buffer.writeln();
      for (final attachment in bodyAttachments) {
        final name = attachment.filename.trim().isEmpty
            ? 'attachment.bin'
            : attachment.filename.trim();
        final type = attachment.contentType.trim();
        final sizeKb = (attachment.size / 1024).toStringAsFixed(1);
        // Экранируем квадратные скобки только в имени файла-ссылки.
        final safeName = name.replaceAll('[', r'\[').replaceAll(']', r'\]');
        buffer.writeln(
          '- $safeName${type.isEmpty ? '' : ' ($type)'}, $sizeKb КБ',
        );
      }
      buffer.writeln();
    }

    for (final embedded in message.embeddedMessages) {
      final childDepth = depth + 1;
      if (childDepth > maxEmbeddedMessageDepth || !budget.take()) {
        budget.truncated = true;
        continue;
      }
      buffer.writeln();
      buffer.writeln('---');
      buffer.writeln();
      _writeEmailMarkdown(buffer, embedded, childDepth, budget, isRoot: false);
    }
  }
}

class _EmailMarkdownBudget {
  _EmailMarkdownBudget(this.remaining);

  int remaining;
  bool truncated = false;

  bool take() {
    if (remaining <= 0) return false;
    remaining--;
    return true;
  }
}
