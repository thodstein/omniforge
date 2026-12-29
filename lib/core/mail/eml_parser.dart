import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'email_message.dart';
import 'mail_charset.dart';
import 'mail_headers.dart';

export 'email_message.dart';

/// Ошибка разбора письма EML (сообщение на русском, пригодно для показа).
class EmailParseException implements Exception {
  const EmailParseException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Максимальная глубина вложенности multipart-частей.
const int maxMimeDepth = 20;

/// Максимальный размер вложенного письма (`message/rfc822`), разбираемого
/// рекурсивно; более крупное сохраняется только сырым вложением.
const int maxEmbeddedMessageBytes = 8 * 1024 * 1024;

/// Максимальное число вложенных писем в одном письме.
const int maxEmbeddedMessagesPerMessage = 50;

/// Разбирает EML-письмо из байтов.
///
/// Устойчив к битым письмам: отсутствие заголовков или разделителя
/// заголовков/тела, пустое тело, незакрытые границы multipart, неверный
/// base64/quoted-printable, отсутствие charset. Единственное исключение на
/// непригодных данных — [EmailParseException].
EmailMessage parseEmlBytes(List<int> bytes) => EmlParser.parseBytes(bytes);

/// Читает и разбирает EML-файл.
Future<EmailMessage> parseEmlFile(File file) => EmlParser.parseFile(file);

abstract final class EmlParser {
  static EmailMessage parseBytes(List<int> bytes) {
    if (bytes.isEmpty) {
      throw const EmailParseException(
        'Письмо EML пустое: нет данных для разбора.',
      );
    }
    try {
      final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
      if (_isWhitespaceOnly(data)) {
        throw const EmailParseException(
          'Письмо EML не содержит данных (только пробелы).',
        );
      }
      return _parseMessageBytes(data, embeddedDepth: 0);
    } on EmailParseException {
      rethrow;
    } catch (error) {
      throw EmailParseException(
        'Не удалось разобрать письмо EML: $error',
        cause: error,
      );
    }
  }

  static Future<EmailMessage> parseFile(File file) async {
    try {
      final bytes = await file.readAsBytes();
      return parseBytes(bytes);
    } on EmailParseException {
      rethrow;
    } on FileSystemException catch (error) {
      throw EmailParseException(
        'Не удалось прочитать файл EML: ${file.path}.',
        cause: error,
      );
    } catch (error) {
      throw EmailParseException(
        'Не удалось разобрать письмо EML: $error',
        cause: error,
      );
    }
  }
}

EmailMessage _parseMessageBytes(Uint8List data, {required int embeddedDepth}) {
  final split = _splitHeaderAndBody(data);
  final headers = split.hasHeaders
      ? parseHeaderBlockBytes(data.sublist(0, split.headerEnd))
      : <String, List<String>>{};
  final body = split.bodyStart < data.length
      ? Uint8List.sublistView(data, split.bodyStart)
      : Uint8List(0);
  final accumulator = _MimeAccumulator();
  _parseEntity(
    headers: headers,
    body: body,
    depth: 0,
    embeddedDepth: embeddedDepth,
    accumulator: accumulator,
  );

  final dateRaw = _firstHeader(headers, 'date')?.trim();
  final messageIdRaw = _firstHeader(headers, 'message-id')?.trim();
  final inReplyToRaw = _firstHeader(headers, 'in-reply-to')?.trim();
  final references = <String>[];
  for (final value in headers['references'] ?? const <String>[]) {
    references.addAll(parseMessageIdList(value));
  }
  final to = <EmailAddress>[];
  for (final value in headers['to'] ?? const <String>[]) {
    to.addAll(parseAddressList(value));
  }
  final cc = <EmailAddress>[];
  for (final value in headers['cc'] ?? const <String>[]) {
    cc.addAll(parseAddressList(value));
  }
  final bcc = <EmailAddress>[];
  for (final value in headers['bcc'] ?? const <String>[]) {
    bcc.addAll(parseAddressList(value));
  }
  final replyTo = <EmailAddress>[];
  for (final value in headers['reply-to'] ?? const <String>[]) {
    replyTo.addAll(parseAddressList(value));
  }
  final fromRaw = _firstHeader(headers, 'from');
  return EmailMessage(
    subject: (_firstHeader(headers, 'subject') ?? '').trim(),
    from: fromRaw == null ? null : parseSingleAddress(fromRaw),
    to: List<EmailAddress>.unmodifiable(to),
    cc: List<EmailAddress>.unmodifiable(cc),
    bcc: List<EmailAddress>.unmodifiable(bcc),
    replyTo: List<EmailAddress>.unmodifiable(replyTo),
    date: parseEmailDate(dateRaw),
    dateRaw: (dateRaw == null || dateRaw.isEmpty) ? null : dateRaw,
    messageId: (messageIdRaw == null || messageIdRaw.isEmpty)
        ? null
        : messageIdRaw,
    inReplyTo: (inReplyToRaw == null || inReplyToRaw.isEmpty)
        ? null
        : inReplyToRaw,
    references: List<String>.unmodifiable(references),
    textBody: accumulator.textBody,
    htmlBody: accumulator.htmlBody,
    attachments: List<EmailAttachment>.unmodifiable(accumulator.attachments),
    embeddedMessages: List<EmailMessage>.unmodifiable(
      accumulator.embeddedMessages,
    ),
    headers: Map<String, List<String>>.unmodifiable(
      headers.map(
        (key, value) => MapEntry(key, List<String>.unmodifiable(value)),
      ),
    ),
  );
}

bool _isWhitespaceOnly(Uint8List data) {
  for (final b in data) {
    final value = b & 0xFF;
    if (value != 0x20 && value != 0x09 && value != 0x0A && value != 0x0D) {
      return false;
    }
  }
  return true;
}

String? _firstHeader(Map<String, List<String>> headers, String name) {
  final values = headers[name];
  if (values == null || values.isEmpty) return null;
  return values.first;
}

class _HeaderBodySplit {
  const _HeaderBodySplit({
    required this.headerEnd,
    required this.bodyStart,
    required this.hasHeaders,
  });

  final int headerEnd;
  final int bodyStart;
  final bool hasHeaders;
}

class _ByteLine {
  const _ByteLine(this.start, this.contentEnd);

  final int start;
  final int contentEnd;
}

List<_ByteLine> _scanLines(Uint8List data) {
  final lines = <_ByteLine>[];
  var start = 0;
  for (var i = 0; i <= data.length; i++) {
    final atEnd = i == data.length;
    if (!atEnd && data[i] != 0x0A) continue;
    final rawEnd = atEnd ? data.length : i;
    var contentEnd = rawEnd;
    if (contentEnd > start && data[contentEnd - 1] == 0x0D) contentEnd--;
    lines.add(_ByteLine(start, contentEnd));
    if (atEnd) break;
    start = i + 1;
  }
  return lines;
}

_HeaderBodySplit _splitHeaderAndBody(Uint8List data) {
  final lines = _scanLines(data);
  var sawHeader = false;
  var lastHeaderEnd = 0;
  for (final line in lines) {
    final isEmpty = line.contentEnd == line.start;
    if (isEmpty) {
      if (sawHeader) {
        return _HeaderBodySplit(
          headerEnd: lastHeaderEnd,
          bodyStart: _nextLineStart(data, line.contentEnd),
          hasHeaders: true,
        );
      }
      // Пустая строка в самом начале — заголовков нет, тело после неё.
      return _HeaderBodySplit(
        headerEnd: 0,
        bodyStart: _nextLineStart(data, line.contentEnd),
        hasHeaders: false,
      );
    }
    if (_isHeaderLine(data, line)) {
      sawHeader = true;
      // headerEnd должен указывать на конец содержимого последней строки
      // заголовка (включая её перевод строки учитывается при разборе текста).
      lastHeaderEnd = _rawLineEnd(data, line);
      continue;
    }
    if (sawHeader && _isContinuationLine(data, line)) {
      lastHeaderEnd = _rawLineEnd(data, line);
      continue;
    }
    if (sawHeader) {
      return _HeaderBodySplit(
        headerEnd: lastHeaderEnd,
        bodyStart: line.start,
        hasHeaders: true,
      );
    }
    // Первая же строка не похожа на заголовок — всё тело без заголовков.
    return _HeaderBodySplit(headerEnd: 0, bodyStart: 0, hasHeaders: false);
  }
  if (sawHeader) {
    return _HeaderBodySplit(
      headerEnd: lastHeaderEnd,
      bodyStart: data.length,
      hasHeaders: true,
    );
  }
  return _HeaderBodySplit(headerEnd: 0, bodyStart: 0, hasHeaders: false);
}

int _rawLineEnd(Uint8List data, _ByteLine line) {
  var end = line.contentEnd;
  if (end < data.length && data[end] == 0x0D) end++;
  if (end < data.length && data[end] == 0x0A) end++;
  return end;
}

int _nextLineStart(Uint8List data, int contentEnd) {
  var pos = contentEnd;
  if (pos < data.length && data[pos] == 0x0D) pos++;
  if (pos < data.length && data[pos] == 0x0A) pos++;
  if (pos == contentEnd && pos < data.length) pos++;
  return pos;
}

bool _isHeaderLine(Uint8List data, _ByteLine line) {
  if (line.contentEnd <= line.start) return false;
  var colon = -1;
  for (var i = line.start; i < line.contentEnd; i++) {
    final b = data[i];
    if (b == 0x3A) {
      colon = i;
      break;
    }
    if (b < 33 || b > 126) return false;
  }
  if (colon <= line.start) return false;
  return true;
}

bool _isContinuationLine(Uint8List data, _ByteLine line) {
  if (line.contentEnd <= line.start) return false;
  final b = data[line.start];
  return b == 0x20 || b == 0x09;
}

class _MimeAccumulator {
  String? textBody;
  String? htmlBody;
  final List<EmailAttachment> attachments = <EmailAttachment>[];
  final List<EmailMessage> embeddedMessages = <EmailMessage>[];
  int attachmentCounter = 0;
}

void _parseEntity({
  required Map<String, List<String>> headers,
  required Uint8List body,
  required int depth,
  required int embeddedDepth,
  required _MimeAccumulator accumulator,
}) {
  if (depth > maxMimeDepth) {
    throw const EmailParseException(
      'Слишком большая вложенность MIME-частей (более 20 уровней).',
    );
  }
  final mime = parseContentType(_firstHeader(headers, 'content-type'));
  final disposition = parseContentDisposition(
    _firstHeader(headers, 'content-disposition'),
  );
  final transferEncoding =
      (_firstHeader(headers, 'content-transfer-encoding') ?? '')
          .trim()
          .toLowerCase();

  if (mime.type == 'multipart') {
    final boundary = mime.param('boundary');
    final parts = (boundary == null || boundary.isEmpty)
        ? const <Uint8List>[]
        : _splitMultipart(body, boundary);
    if (parts.isEmpty) {
      // Битый multipart без границ: пробуем прочитать тело как текст.
      final decoded = _decodeTransfer(body, transferEncoding);
      final text = _decodeTextBytes(decoded, mime, html: false);
      if (accumulator.textBody == null ||
          (accumulator.textBody!.trim().isEmpty && text.trim().isNotEmpty)) {
        accumulator.textBody = text;
      }
      return;
    }
    for (final partBytes in parts) {
      final partSplit = _splitHeaderAndBody(partBytes);
      final partHeaders = partSplit.hasHeaders
          ? parseHeaderBlockBytes(partBytes.sublist(0, partSplit.headerEnd))
          : <String, List<String>>{};
      final partBody = partSplit.bodyStart < partBytes.length
          ? Uint8List.sublistView(partBytes, partSplit.bodyStart)
          : Uint8List(0);
      _parseEntity(
        headers: partHeaders,
        body: partBody,
        depth: depth + 1,
        embeddedDepth: embeddedDepth,
        accumulator: accumulator,
      );
    }
    return;
  }

  final decoded = _decodeTransfer(body, transferEncoding);
  final filename = _extractFilename(disposition, mime);
  final isTextBody =
      mime.type == 'text' &&
      (mime.subtype == 'plain' || mime.subtype == 'html') &&
      disposition.type != 'attachment' &&
      filename == null;
  if (isTextBody) {
    final text = _decodeTextBytes(decoded, mime, html: mime.subtype == 'html');
    if (mime.subtype == 'plain') {
      if (accumulator.textBody == null ||
          (accumulator.textBody!.trim().isEmpty && text.trim().isNotEmpty)) {
        accumulator.textBody = text;
      }
    } else {
      if (accumulator.htmlBody == null ||
          (accumulator.htmlBody!.trim().isEmpty && text.trim().isNotEmpty)) {
        accumulator.htmlBody = text;
      }
    }
    return;
  }

  final contentIdRaw = _firstHeader(headers, 'content-id');
  final contentId = contentIdRaw == null
      ? null
      : stripAngleBrackets(contentIdRaw);
  final isInline =
      disposition.type == 'inline' ||
      (contentId != null && contentId.isNotEmpty);
  final counter = accumulator.attachmentCounter++;
  final resolvedName = filename ?? _defaultAttachmentName(mime, counter + 1);
  final dateRaw = _firstHeader(headers, 'date');

  EmailMessage? embedded;
  final isMessageAttachment =
      mime.type == 'message' &&
      (mime.subtype == 'rfc822' || mime.subtype == 'global');
  if (isMessageAttachment &&
      embeddedDepth < maxEmbeddedMessageDepth &&
      decoded.length <= maxEmbeddedMessageBytes &&
      accumulator.embeddedMessages.length < maxEmbeddedMessagesPerMessage &&
      !_isWhitespaceOnly(decoded)) {
    try {
      embedded = _parseMessageBytes(decoded, embeddedDepth: embeddedDepth + 1);
    } on EmailParseException {
      embedded = null;
    } on Object {
      // Повреждённое вложенное письмо не должно срывать разбор внешнего:
      // сохраняем его сырым вложением.
      embedded = null;
    }
  }
  if (embedded != null) accumulator.embeddedMessages.add(embedded);
  accumulator.attachments.add(
    EmailAttachment(
      filename: resolvedName,
      contentType: mime.mimeType,
      bytes: Uint8List.fromList(decoded),
      size: decoded.length,
      isInline: isInline,
      contentId: (contentId == null || contentId.isEmpty) ? null : contentId,
      date: parseEmailDate(dateRaw),
      isEmbeddedMessage: embedded != null,
    ),
  );
}

Uint8List _decodeTransfer(Uint8List body, String transferEncoding) {
  switch (transferEncoding) {
    case 'base64':
      return decodeBase64Lenient(body);
    case 'quoted-printable':
      return decodeQuotedPrintable(body);
    default:
      return body;
  }
}

String _decodeTextBytes(
  Uint8List bytes,
  MailContentType mime, {
  required bool html,
}) {
  var charset = mime.param('charset');
  if ((charset == null || charset.trim().isEmpty) && html) {
    final sniffed = _sniffHtmlCharset(bytes);
    if (sniffed != null) charset = sniffed;
  }
  if (charset == null || charset.trim().isEmpty) {
    return MailCharset.decodeAuto(bytes);
  }
  return MailCharset.decode(bytes, charset);
}

String? _sniffHtmlCharset(Uint8List bytes) {
  final length = bytes.length < 4096 ? bytes.length : 4096;
  final head = latin1.decode(bytes.sublist(0, length), allowInvalid: true);
  final match = RegExp(
    r'''charset\s*=\s*["']?([A-Za-z0-9_.\-]+)''',
    caseSensitive: false,
  ).firstMatch(head);
  return match?.group(1);
}

String? _extractFilename(MailContentType disposition, MailContentType mime) {
  var raw = disposition.param('filename') ?? mime.param('name');
  if (raw == null) return null;
  raw = decodeEncodedWords(raw).replaceAll('\u0000', '').trim();
  if (raw.isEmpty) return null;
  return raw;
}

const Map<String, String> _extensionByMime = <String, String>{
  'application/pdf': 'pdf',
  'application/zip': 'zip',
  'application/gzip': 'gz',
  'application/x-tar': 'tar',
  'application/msword': 'doc',
  'application/rtf': 'rtf',
  'application/json': 'json',
  'application/xml': 'xml',
  'application/vnd.ms-excel': 'xls',
  'application/vnd.ms-powerpoint': 'ppt',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      'docx',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation':
      'pptx',
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/gif': 'gif',
  'image/webp': 'webp',
  'image/bmp': 'bmp',
  'image/tiff': 'tiff',
  'image/svg+xml': 'svg',
  'text/plain': 'txt',
  'text/html': 'html',
  'text/csv': 'csv',
  'text/calendar': 'ics',
  'text/vcard': 'vcf',
  'text/x-vcard': 'vcf',
  'message/rfc822': 'eml',
  'message/global': 'eml',
  'application/pkcs7-signature': 'p7s',
  'application/x-pkcs7-signature': 'p7s',
};

String _defaultAttachmentName(MailContentType mime, int number) {
  final ext = _extensionByMime[mime.mimeType];
  if (ext != null) return 'attachment_$number.$ext';
  final subtype = mime.subtype.replaceAll(RegExp(r'[^a-z0-9]+'), '_');
  if (subtype.isNotEmpty && subtype != 'octet_stream') {
    return 'attachment_$number.$subtype';
  }
  return 'attachment_$number.bin';
}

List<Uint8List> _splitMultipart(Uint8List body, String boundary) {
  final hasNonLatin = boundary.codeUnits.any((c) => c > 0xFF || c < 0);
  if (hasNonLatin) return const <Uint8List>[];
  final prefixText = '--$boundary';
  final prefix = Uint8List.fromList(prefixText.codeUnits);
  final lines = _scanLines(body);
  if (lines.isEmpty) return const <Uint8List>[];

  bool startsWithPrefix(_ByteLine line) {
    final length = line.contentEnd - line.start;
    if (length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (body[line.start + i] != prefix[i]) return false;
    }
    return true;
  }

  int trimmedEnd(_ByteLine line) {
    var end = line.contentEnd;
    while (end > line.start &&
        (body[end - 1] == 0x20 || body[end - 1] == 0x09)) {
      end--;
    }
    return end;
  }

  bool isClosing(_ByteLine line) {
    final end = trimmedEnd(line);
    final length = end - line.start;
    return length >= prefix.length + 2 &&
        body[end - 2] == 0x2D &&
        body[end - 1] == 0x2D;
  }

  bool isExactDelimiter(_ByteLine line) {
    final end = trimmedEnd(line);
    final length = end - line.start;
    if (length == prefix.length) return true;
    if (length == prefix.length + 2 &&
        body[end - 2] == 0x2D &&
        body[end - 1] == 0x2D) {
      return true;
    }
    return false;
  }

  final parts = <Uint8List>[];
  int? partStartLine;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!startsWithPrefix(line) || !isExactDelimiter(line)) continue;
    final closing = isClosing(line);
    if (partStartLine != null) {
      final endLineIndex = i - 1;
      if (endLineIndex >= partStartLine) {
        final start = lines[partStartLine].start;
        final end = lines[endLineIndex].contentEnd;
        parts.add(
          end > start
              ? Uint8List.fromList(body.sublist(start, end))
              : Uint8List(0),
        );
      } else {
        parts.add(Uint8List(0));
      }
      partStartLine = null;
    }
    if (closing) {
      return parts;
    }
    partStartLine = i + 1;
  }
  // Незакрытая граница: последняя часть продолжается до конца тела.
  if (partStartLine != null) {
    if (partStartLine < lines.length) {
      final start = lines[partStartLine].start;
      final end = lines.last.contentEnd;
      parts.add(
        end > start
            ? Uint8List.fromList(body.sublist(start, end))
            : Uint8List(0),
      );
    } else {
      parts.add(Uint8List(0));
    }
  }
  return parts;
}
