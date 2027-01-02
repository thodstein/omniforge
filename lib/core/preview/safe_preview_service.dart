import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

import '../../engines/pdf/pdf_engine.dart';
import '../../engines/pdf/windows_pdf_engine.dart';
import '../../engines/sidecar/sidecar_paths.dart';
import '../archive/zip_preflight.dart';
import '../books/book_document.dart';
import '../books/epub_reader.dart';
import '../error/app_exception.dart';
import '../logging/app_logger.dart';
import '../mail/email_html.dart';
import '../mail/eml_parser.dart';
import '../mail/msg_parser.dart';
import '../markdown/markdown_converter.dart';
import '../markdown/markdown_tables.dart';
import '../markdown/odf_reader.dart';
import '../markdown/rtf_reader.dart';
import '../process/cancellation.dart';

/// Поддерживаемые форматы безопасного просмотра.
enum SafePreviewKind { pdf, docx, xlsx, pptx, odf, rtf, epub, eml, msg }

/// Результат безопасного просмотра: только извлечённый текст и растровые
/// превью страниц, без исполнения макросов, скриптов и загрузки внешних ссылок.
class SafePreviewDocument {
  const SafePreviewDocument({
    required this.kind,
    required this.sourceName,
    this.title,
    this.text,
    this.pageImages = const <Uint8List>[],
    this.attachments = const <String>[],
    this.attachmentSizes = const <int>[],
    this.warnings = const <String>[],
    this.pageCount,
    this.renderedPages,
  });

  final SafePreviewKind kind;

  /// Имя исходного файла (без пути).
  final String sourceName;

  /// Тема письма или имя документа.
  final String? title;

  /// Извлечённый безопасный текст (DOCX/EML/MSG); для PDF — `null`.
  final String? text;

  /// Растровые превью страниц PDF (PNG/JPEG байты).
  final List<Uint8List> pageImages;

  /// Имена вложений писем (без содержимого; вложения не сохраняются).
  final List<String> attachments;

  /// Размеры вложений в байтах (параллельно [attachments]).
  final List<int> attachmentSizes;

  /// Предупреждения для пользователя (на русском).
  final List<String> warnings;

  /// Число страниц PDF (если известно).
  final int? pageCount;

  /// Сколько страниц PDF реально отрисовано.
  final int? renderedPages;
}

/// Ошибка безопасного просмотра (сообщение на русском).
class SafePreviewException implements Exception {
  const SafePreviewException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Безопасный изолированный просмотр входящих PDF, DOCX, XLSX, PPTX, ODF,
/// RTF, EPUB, EML и MSG.
///
/// PDF принудительно рендерится в растровые страницы через [PdfEngine],
/// DOCX читается только как OOXML-текст из `word/document.xml` (без макросов,
/// внешних связей и вложенных объектов), XLSX/PPTX переводятся в текст из
/// OOXML-частей, ODF — из `content.xml`, RTF разбирается в простой текст,
/// EPUB — в главы без скриптов, EML/MSG разбираются без запуска скриптов, а
/// HTML-тело переводится в обычный текст. Сеть не используется.
abstract final class SafePreviewService {
  static const String _logTag = 'SafePreview';
  static const int maxDocxEntries = 512;
  static const int maxDocxXmlBytes = 20 * 1024 * 1024;
  static const int maxDocxRelsBytes = 1024 * 1024;
  static const int maxDocxRelsTotalBytes = 4 * 1024 * 1024;
  static const int maxDocxUncompressedBytes = 64 * 1024 * 1024;
  static const int maxPreviewZipEntries = 512;
  static const int maxPreviewUncompressedBytes = 64 * 1024 * 1024;

  static const Set<String> _docxSkippedElements = <String>{
    'pPr',
    'rPr',
    'tblPr',
    'trPr',
    'tcPr',
    'tblGrid',
    'sectPr',
    'del',
    'moveFrom',
  };

  /// Открывает файл для безопасного просмотра.
  ///
  /// [maxPdfPages] ограничивает число отрисованных страниц PDF, [dpi] задаёт
  /// разрешение рендера, [workDir] — каталог для временных PNG (по умолчанию
  /// системный temp). Временные файлы удаляются в `finally`.
  static Future<SafePreviewDocument> open(
    File file, {
    PdfEngine? pdfEngine,
    int maxPdfPages = 5,
    int dpi = 96,
    CancellationToken? cancel,
    Directory? workDir,
    int maxBytes = 100 * 1024 * 1024,
  }) async {
    cancel?.throwIfCancelled();
    final sourceName = p.basename(file.path);
    final type = await FileSystemEntity.type(file.path, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw SafePreviewException('Файл не найден: $sourceName');
    }
    if (type == FileSystemEntityType.directory) {
      throw SafePreviewException(
        'Безопасный просмотр поддерживает только файлы: $sourceName',
      );
    }
    if (type != FileSystemEntityType.file) {
      throw SafePreviewException('Файл недоступен: $sourceName');
    }
    final int size;
    try {
      size = await file.length();
    } on FileSystemException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать файл $sourceName: ${error.message}',
        cause: error,
      );
    }
    if (size <= 0) {
      throw SafePreviewException('Файл пуст: $sourceName');
    }
    if (size > maxBytes) {
      throw SafePreviewException(
        'Файл слишком большой для безопасного просмотра '
        '(лимит ${_formatLimit(maxBytes)}).',
      );
    }
    final extension = p.extension(file.path).toLowerCase();
    switch (extension) {
      case '.pdf':
        return _openPdf(
          file,
          sourceName: sourceName,
          pdfEngine: pdfEngine,
          maxPdfPages: maxPdfPages,
          dpi: dpi,
          cancel: cancel,
          workDir: workDir,
        );
      case '.docx':
        return _openDocx(file, sourceName: sourceName, cancel: cancel);
      case '.xlsx':
        return _openXlsx(file, sourceName: sourceName, cancel: cancel);
      case '.pptx':
        return _openPptx(file, sourceName: sourceName, cancel: cancel);
      case '.odt':
      case '.ods':
      case '.odp':
        return _openOdf(file, sourceName: sourceName, cancel: cancel);
      case '.rtf':
        return _openRtf(file, sourceName: sourceName, cancel: cancel);
      case '.epub':
        return _openEpub(file, sourceName: sourceName, cancel: cancel);
      case '.eml':
        return _openEml(file, sourceName: sourceName, cancel: cancel);
      case '.msg':
        return _openMsg(file, sourceName: sourceName, cancel: cancel);
      default:
        throw SafePreviewException(
          'Формат файла «$sourceName» не поддерживается безопасным просмотром '
          '(доступны PDF, DOCX, XLSX, PPTX, ODT/ODS/ODP, RTF, EPUB, EML, MSG).',
        );
    }
  }

  static Future<SafePreviewDocument> _openPdf(
    File file, {
    required String sourceName,
    PdfEngine? pdfEngine,
    required int maxPdfPages,
    required int dpi,
    CancellationToken? cancel,
    Directory? workDir,
  }) async {
    if (maxPdfPages < 1) {
      throw const SafePreviewException(
        'Лимит страниц для предпросмотра должен быть не меньше одной.',
      );
    }
    if (dpi < 1) {
      throw const SafePreviewException(
        'Разрешение предпросмотра должно быть положительным.',
      );
    }
    final engine = pdfEngine ?? WindowsPdfEngine(paths: SidecarPaths.locate());
    if (!engine.isInstalled) {
      throw const SafePreviewException(
        'PDF-движок не установлен: запустите scripts/fetch_engines.ps1.',
      );
    }
    cancel?.throwIfCancelled();

    final PdfInfo info;
    try {
      info = await engine.info(file, cancel: cancel);
    } on CancelledException {
      rethrow;
    } on AppException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать PDF «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать PDF «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();

    final pageCount = info.pageCount;
    if (pageCount <= 0) {
      return SafePreviewDocument(
        kind: SafePreviewKind.pdf,
        sourceName: sourceName,
        title: sourceName,
        pageImages: const <Uint8List>[],
        warnings: const <String>['В документе PDF нет страниц.'],
        pageCount: pageCount,
        renderedPages: 0,
      );
    }

    final Directory tempDir;
    try {
      if (workDir != null) {
        await workDir.create(recursive: true);
        tempDir = await workDir.createTemp('safe_preview_');
      } else {
        tempDir = await Directory.systemTemp.createTemp('omniforge_preview_');
      }
    } on FileSystemException catch (error) {
      throw SafePreviewException(
        'Не удалось создать временный каталог для предпросмотра: '
        '${error.message}',
        cause: error,
      );
    }

    final pageImages = <Uint8List>[];
    final totalToRender = pageCount < maxPdfPages ? pageCount : maxPdfPages;
    try {
      for (var pageIndex = 0; pageIndex < totalToRender; pageIndex++) {
        cancel?.throwIfCancelled();
        final target = File(p.join(tempDir.path, 'page_$pageIndex.png'));
        try {
          await engine.renderPage(
            file,
            pageIndex,
            target,
            dpi: dpi,
            cancel: cancel,
          );
        } on CancelledException {
          rethrow;
        } on AppException catch (error) {
          throw SafePreviewException(
            'Не удалось отобразить страницу ${pageIndex + 1} PDF '
            '«$sourceName»: ${error.message}',
            cause: error,
          );
        } on Object catch (error) {
          throw SafePreviewException(
            'Не удалось отобразить страницу ${pageIndex + 1} PDF '
            '«$sourceName»: $error',
            cause: error,
          );
        }
        final Uint8List bytes;
        try {
          if (!await target.exists()) {
            throw SafePreviewException(
              'PDF-движок не сформировал изображение страницы ${pageIndex + 1}.',
            );
          }
          bytes = await target.readAsBytes();
        } on SafePreviewException {
          rethrow;
        } on FileSystemException catch (error) {
          throw SafePreviewException(
            'Не удалось прочитать изображение страницы ${pageIndex + 1}: '
            '${error.message}',
            cause: error,
          );
        }
        if (bytes.isEmpty) {
          throw SafePreviewException(
            'PDF-движок сформировал пустое изображение страницы '
            '${pageIndex + 1}.',
          );
        }
        pageImages.add(bytes);
      }
    } finally {
      await _deleteTempDirectory(tempDir);
    }

    final warnings = <String>[];
    if (pageCount > pageImages.length) {
      warnings.add(
        'Показаны первые ${pageImages.length} из $pageCount страниц.',
      );
    }
    return SafePreviewDocument(
      kind: SafePreviewKind.pdf,
      sourceName: sourceName,
      title: sourceName,
      pageImages: List<Uint8List>.unmodifiable(pageImages),
      warnings: List<String>.unmodifiable(warnings),
      pageCount: pageCount,
      renderedPages: pageImages.length,
    );
  }

  static Future<SafePreviewDocument> _openDocx(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать DOCX «$sourceName»: ${error.message}',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    final ZipPreflightResult zip;
    try {
      zip = inspectZipBytes(
        bytes,
        maxEntries: maxDocxEntries,
        maxTotalUncompressedBytes: maxDocxUncompressedBytes,
      );
    } on ZipPreflightException catch (error) {
      throw SafePreviewException(
        'Недопустимый DOCX «$sourceName»: ${error.message}',
        cause: error,
      );
    }
    final files = <String, ZipEntryInfo>{};
    for (final entry in zip.entries) {
      if (entry.isDirectory) continue;
      files[entry.name.replaceAll('\\', '/').toLowerCase()] = entry;
    }
    final warnings = <String>[];
    if (files.keys.any((name) => name.endsWith('vbaproject.bin'))) {
      warnings.add('Документ содержит макросы — они не выполняются.');
    }
    if (await _docxHasExternalLinks(bytes, files, cancel)) {
      warnings.add('Документ содержит внешние ссылки — они не открываются.');
    }
    cancel?.throwIfCancelled();

    final documentEntry = files['word/document.xml'];
    if (documentEntry == null) {
      throw SafePreviewException(
        'В документе DOCX «$sourceName» отсутствует word/document.xml.',
      );
    }
    if (documentEntry.uncompressedSize > maxDocxXmlBytes) {
      throw SafePreviewException(
        'Часть word/document.xml слишком большая для безопасного просмотра '
        '(лимит ${maxDocxXmlBytes ~/ (1024 * 1024)} МБ).',
      );
    }
    final Uint8List rawXml;
    try {
      rawXml = await readZipEntryLimited(
        bytes,
        documentEntry,
        maxBytes: maxDocxXmlBytes,
      );
    } on ZipPreflightException catch (error) {
      throw SafePreviewException(
        'Не удалось безопасно распаковать word/document.xml: '
        '${error.message}',
        cause: error,
      );
    }
    if (rawXml.length > maxDocxXmlBytes) {
      throw SafePreviewException(
        'Часть word/document.xml слишком большая для безопасного просмотра '
        '(лимит ${maxDocxXmlBytes ~/ (1024 * 1024)} МБ).',
      );
    }
    final String xmlText;
    try {
      xmlText = utf8.decode(rawXml);
    } on FormatException catch (error) {
      throw SafePreviewException(
        'word/document.xml не является корректным UTF-8: ${error.message}',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    final xml.XmlDocument document;
    try {
      document = xml.XmlDocument.parse(xmlText);
    } on Object catch (error) {
      throw SafePreviewException(
        'Повреждённый XML в word/document.xml: $error',
        cause: error,
      );
    }
    final extracted = _extractDocxText(document);
    if (extracted.trim().isEmpty) {
      warnings.add('Текст не извлечён.');
    }
    return SafePreviewDocument(
      kind: SafePreviewKind.docx,
      sourceName: sourceName,
      title: sourceName,
      text: extracted,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  static Future<Uint8List> _readPreviewBytes(
    File file, {
    required String sourceName,
    required String label,
    int maxBytes = 100 * 1024 * 1024,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final int size;
    try {
      size = await file.length();
    } on FileSystemException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать $label «$sourceName»: ${error.message}',
        cause: error,
      );
    }
    if (size > maxBytes) {
      throw SafePreviewException(
        'Файл $label «$sourceName» слишком большой для безопасного просмотра '
        '(лимит ${_formatLimit(maxBytes)}).',
      );
    }
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать $label «$sourceName»: ${error.message}',
        cause: error,
      );
    }
    return bytes;
  }

  static void _preflightPreviewZip(
    Uint8List bytes, {
    required String sourceName,
    required String label,
  }) {
    try {
      inspectZipBytes(
        bytes,
        maxEntries: maxPreviewZipEntries,
        maxTotalUncompressedBytes: maxPreviewUncompressedBytes,
      );
    } on ZipPreflightException catch (error) {
      throw SafePreviewException(
        'Недопустимый $label «$sourceName»: ${error.message}',
        cause: error,
      );
    }
  }

  static SafePreviewDocument _textPreview({
    required SafePreviewKind kind,
    required String sourceName,
    required String text,
    String? title,
    List<String> warnings = const <String>[],
  }) {
    final trimmed = text.trim();
    final list = <String>[...warnings];
    if (trimmed.isEmpty) list.add('Текст не извлечён.');
    return SafePreviewDocument(
      kind: kind,
      sourceName: sourceName,
      title: title ?? sourceName,
      text: trimmed,
      warnings: List<String>.unmodifiable(list),
    );
  }

  static Future<SafePreviewDocument> _openXlsx(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    final bytes = await _readPreviewBytes(
      file,
      sourceName: sourceName,
      label: 'XLSX',
      cancel: cancel,
    );
    cancel?.throwIfCancelled();
    _preflightPreviewZip(bytes, sourceName: sourceName, label: 'XLSX');
    cancel?.throwIfCancelled();
    final String text;
    try {
      text = MarkdownConverter.fromXlsx(bytes);
    } on MarkdownException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать XLSX «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать XLSX «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _textPreview(
      kind: SafePreviewKind.xlsx,
      sourceName: sourceName,
      text: text,
    );
  }

  static Future<SafePreviewDocument> _openPptx(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    final bytes = await _readPreviewBytes(
      file,
      sourceName: sourceName,
      label: 'PPTX',
      cancel: cancel,
    );
    cancel?.throwIfCancelled();
    _preflightPreviewZip(bytes, sourceName: sourceName, label: 'PPTX');
    cancel?.throwIfCancelled();
    final String text;
    try {
      text = MarkdownConverter.fromPptx(bytes);
    } on MarkdownException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать PPTX «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать PPTX «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _textPreview(
      kind: SafePreviewKind.pptx,
      sourceName: sourceName,
      text: text,
    );
  }

  static Future<SafePreviewDocument> _openOdf(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    final bytes = await _readPreviewBytes(
      file,
      sourceName: sourceName,
      label: 'ODF',
      cancel: cancel,
    );
    cancel?.throwIfCancelled();
    final String text;
    try {
      text = await OdfToMarkdown.convert(bytes);
    } on OdfReadException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать ODF «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать ODF «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _textPreview(
      kind: SafePreviewKind.odf,
      sourceName: sourceName,
      text: text,
    );
  }

  static Future<SafePreviewDocument> _openRtf(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    final bytes = await _readPreviewBytes(
      file,
      sourceName: sourceName,
      label: 'RTF',
      maxBytes: RtfReader.maxBytes,
      cancel: cancel,
    );
    cancel?.throwIfCancelled();
    final String text;
    try {
      text = RtfReader.convert(bytes);
    } on RtfReadException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать RTF «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать RTF «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _textPreview(
      kind: SafePreviewKind.rtf,
      sourceName: sourceName,
      text: text,
    );
  }

  static Future<SafePreviewDocument> _openEpub(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    final bytes = await _readPreviewBytes(
      file,
      sourceName: sourceName,
      label: 'EPUB',
      cancel: cancel,
    );
    cancel?.throwIfCancelled();
    _preflightPreviewZip(bytes, sourceName: sourceName, label: 'EPUB');
    cancel?.throwIfCancelled();
    final BookDocument book;
    try {
      book = EpubReader.readBytes(bytes, sourceName: sourceName);
    } on BookFormatException catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать EPUB «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать EPUB «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    final title = book.title.trim();
    return _textPreview(
      kind: SafePreviewKind.epub,
      sourceName: sourceName,
      text: book.toPlainText(),
      title: title.isEmpty ? sourceName : title,
    );
  }

  static Future<bool> _docxHasExternalLinks(
    Uint8List zipBytes,
    Map<String, ZipEntryInfo> files,
    CancellationToken? cancel,
  ) async {
    final externalPattern = RegExp(
      r'''TargetMode\s*=\s*["']External["']''',
      caseSensitive: false,
    );
    var totalBytes = 0;
    for (final entry in files.entries) {
      if (!entry.key.endsWith('.rels')) continue;
      cancel?.throwIfCancelled();
      final archiveFile = entry.value;
      if (archiveFile.uncompressedSize > maxDocxRelsBytes) continue;
      totalBytes += archiveFile.uncompressedSize;
      if (totalBytes > maxDocxRelsTotalBytes) break;
      final Uint8List raw;
      try {
        raw = await readZipEntryLimited(
          zipBytes,
          archiveFile,
          maxBytes: maxDocxRelsBytes,
        );
      } on ZipPreflightException catch (error) {
        AppLogger.debug(
          _logTag,
          'Не удалось прочитать связи DOCX: ${error.runtimeType}',
        );
        continue;
      }
      if (externalPattern.hasMatch(utf8.decode(raw, allowMalformed: true))) {
        return true;
      }
    }
    return false;
  }

  static Future<SafePreviewDocument> _openEml(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final EmailMessage message;
    try {
      message = await parseEmlFile(file);
    } on EmailParseException catch (error) {
      throw SafePreviewException(
        'Не удалось разобрать письмо EML «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать письмо EML «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _emailPreview(
      message,
      kind: SafePreviewKind.eml,
      sourceName: sourceName,
    );
  }

  static Future<SafePreviewDocument> _openMsg(
    File file, {
    required String sourceName,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final EmailMessage message;
    try {
      message = await parseMsgFile(file);
    } on MsgParseException catch (error) {
      throw SafePreviewException(
        'Не удалось разобрать письмо MSG «$sourceName»: ${error.message}',
        cause: error,
      );
    } on Object catch (error) {
      throw SafePreviewException(
        'Не удалось прочитать письмо MSG «$sourceName»: $error',
        cause: error,
      );
    }
    cancel?.throwIfCancelled();
    return _emailPreview(
      message,
      kind: SafePreviewKind.msg,
      sourceName: sourceName,
    );
  }

  static SafePreviewDocument _emailPreview(
    EmailMessage message, {
    required SafePreviewKind kind,
    required String sourceName,
  }) {
    final warnings = <String>[];
    final subject = message.subject.trim();
    final headers = <String>[];
    final from = message.from;
    if (from != null && from.display.trim().isNotEmpty) {
      headers.add('От: ${from.display.trim()}');
    }
    final to = _formatAddresses(message.to);
    if (to.isNotEmpty) headers.add('Кому: $to');
    final cc = _formatAddresses(message.cc);
    if (cc.isNotEmpty) headers.add('Копия: $cc');
    final rawDate = (message.dateRaw ?? '').trim();
    final date = rawDate.isNotEmpty
        ? rawDate
        : message.date?.toUtc().toIso8601String();
    if (date != null && date.isNotEmpty) headers.add('Дата: $date');
    if (subject.isNotEmpty) headers.add('Тема: $subject');

    final plainBody = message.textBody?.trim() ?? '';
    final htmlBody = message.htmlBody?.trim() ?? '';
    final String body;
    if (plainBody.isNotEmpty) {
      body = _normalizeNewlines(plainBody);
    } else if (htmlBody.isNotEmpty) {
      body = _normalizeNewlines(EmailHtmlParser.toPlainText(htmlBody));
    } else {
      body = '';
    }
    if (htmlBody.isNotEmpty) {
      warnings.add('HTML показан как текст, скрипты не выполняются.');
    }
    if (body.isEmpty) {
      warnings.add('Текст письма не извлечён.');
    }

    final buffer = StringBuffer();
    if (headers.isNotEmpty) {
      buffer.writeln(headers.join('\n'));
    }
    if (body.isNotEmpty) {
      if (headers.isNotEmpty) buffer.writeln();
      buffer.write(body);
    }
    final text = buffer.toString().trim();

    final attachments = <String>[];
    final attachmentSizes = <int>[];
    for (final attachment in message.attachments) {
      final name = attachment.filename.trim().isEmpty
          ? 'attachment_${attachments.length + 1}.bin'
          : attachment.filename.trim();
      attachments.add(name);
      attachmentSizes.add(attachment.size);
    }
    return SafePreviewDocument(
      kind: kind,
      sourceName: sourceName,
      title: subject.isEmpty ? null : subject,
      text: text,
      attachments: List<String>.unmodifiable(attachments),
      attachmentSizes: List<int>.unmodifiable(attachmentSizes),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  static String _formatAddresses(List<EmailAddress> addresses) {
    return addresses
        .map((address) => address.display.trim())
        .where((value) => value.isNotEmpty)
        .join(', ');
  }

  static String _normalizeNewlines(String value) {
    return value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }

  static String _extractDocxText(xml.XmlDocument document) {
    final root = document.rootElement;
    final body = _firstDescendant(root, 'body') ?? root;
    final lines = <String>[];
    _collectDocxBlocks(body, lines);
    return lines.join('\n').trim();
  }

  static void _collectDocxBlocks(xml.XmlElement element, List<String> lines) {
    for (final node in element.children) {
      if (node is! xml.XmlElement) continue;
      final local = node.name.local;
      if (local == 'p') {
        final text = _docxParagraphText(node);
        if (text.trim().isNotEmpty) lines.add(text);
        continue;
      }
      if (local == 'tbl') {
        _collectDocxRows(node, lines);
        continue;
      }
      if (local == 'sectPr') continue;
      _collectDocxBlocks(node, lines);
    }
  }

  static void _collectDocxRows(xml.XmlElement container, List<String> lines) {
    for (final node in container.children) {
      if (node is! xml.XmlElement) continue;
      final local = node.name.local;
      if (local == 'tr') {
        final cells = <String>[];
        for (final cell in node.children) {
          if (cell is! xml.XmlElement || cell.name.local != 'tc') continue;
          final cellLines = <String>[];
          _collectDocxBlocks(cell, cellLines);
          final cellText = cellLines
              .map((line) => line.replaceAll('\n', ' ').trim())
              .where((line) => line.isNotEmpty)
              .join(' ');
          cells.add(cellText);
        }
        if (cells.any((cell) => cell.isNotEmpty)) {
          lines.add(cells.join(' | '));
        }
        continue;
      }
      if (local == 'tblPr' || local == 'tblGrid') continue;
      if (local == 'sdt' || local == 'sdtContent' || local == 'customXml') {
        _collectDocxRows(node, lines);
      }
    }
  }

  static String _docxParagraphText(xml.XmlElement paragraph) {
    final buffer = StringBuffer();
    _collectDocxRunText(paragraph, buffer);
    return buffer.toString().trimRight();
  }

  static void _collectDocxRunText(xml.XmlElement element, StringBuffer buffer) {
    for (final node in element.children) {
      if (node is! xml.XmlElement) continue;
      final local = node.name.local;
      if (_docxSkippedElements.contains(local)) continue;
      switch (local) {
        case 't':
          buffer.write(node.innerText);
        case 'tab':
          buffer.write('\t');
        case 'br':
        case 'cr':
          buffer.write('\n');
        case 'noBreakHyphen':
          buffer.write('-');
        default:
          _collectDocxRunText(node, buffer);
      }
    }
  }

  static xml.XmlElement? _firstDescendant(xml.XmlElement root, String local) {
    if (root.name.local == local) return root;
    for (final node in root.children) {
      if (node is xml.XmlElement) {
        final found = _firstDescendant(node, local);
        if (found != null) return found;
      }
    }
    return null;
  }

  static Future<void> _deleteTempDirectory(Directory dir) async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } on FileSystemException catch (error) {
      AppLogger.warn(
        _logTag,
        'Не удалось удалить временный каталог предпросмотра: ${error.message}',
      );
    }
  }

  static String _formatLimit(int bytes) {
    if (bytes >= 1024 * 1024) {
      final megabytes = bytes / (1024 * 1024);
      final text = megabytes == megabytes.roundToDouble()
          ? megabytes.toStringAsFixed(0)
          : megabytes.toStringAsFixed(1);
      return '$text МБ';
    }
    if (bytes >= 1024) {
      final kilobytes = bytes / 1024;
      final text = kilobytes == kilobytes.roundToDouble()
          ? kilobytes.toStringAsFixed(0)
          : kilobytes.toStringAsFixed(1);
      return '$text КБ';
    }
    return '$bytes Б';
  }
}
