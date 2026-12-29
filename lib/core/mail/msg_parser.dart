import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cfb_reader.dart';
import 'email_message.dart';
import 'mail_charset.dart';
import 'mail_eml_writer.dart';
import 'mail_headers.dart';
import 'mail_rtf.dart';

export 'cfb_reader.dart' show CfbFormatException, CfbReader;

/// Ошибка разбора файла Outlook MSG (сообщение на русском).
class MsgParseException implements Exception {
  const MsgParseException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Разбирает Outlook MSG из байтов.
EmailMessage parseMsgBytes(List<int> bytes) => MsgParser.parseBytes(bytes);

/// Читает и разбирает файл Outlook MSG.
Future<EmailMessage> parseMsgFile(File file) => MsgParser.parseFile(file);

/// Разбор Outlook MSG (OLE Compound File Binary + MAPI-свойства).
///
/// Поддерживаемые свойства корня: Subject (0037), DisplayTo/DisplayCc/
/// DisplayBcc (0E04/0E03/0E02), SenderName (0C1A), SenderSmtpAddress (5D01)/
/// SenderEmailAddress (0C1F), MessageDeliveryTime (0E06, FILETIME), Body
/// (1000), Html (1013), InternetMessageId (1035), TransportMessageHeaders
/// (007D), InternetCodepage/MessageCodepage (3FDE/3FFD).
///
/// Вложения: подхранилища `__attach_version1.0_…`: AttachMethod (3705),
/// AttachLongFilename (3707), AttachFilename (3704), DisplayName (3001),
/// AttachMimeTag (370E), AttachDataBinary (3701), AttachContentId (3712),
/// LastModificationTime (3008).
///
/// Встроенные сообщения (`AttachMethod=5`, хранилище
/// `__substg1.0_3701000D`) разбираются рекурсивно в
/// [EmailMessage.embeddedMessages] (глубина до [maxEmbeddedMessageDepth]) и
/// дополнительно сохраняются как вложение `message/rfc822` с EML-сериализацией.
/// RTF-тело (`PR_RTF_COMPRESSED`, 0x1009) декомпрессируется (LZFu) и служит
/// запасным телом, если `textBody`/`htmlBody` пусты.
abstract final class MsgParser {
  static EmailMessage parseBytes(List<int> bytes) {
    try {
      final cfb = CfbReader.open(bytes);
      return _parseCfbInner(cfb);
    } on MsgParseException {
      rethrow;
    } on CfbFormatException catch (error) {
      throw MsgParseException(
        'Повреждённый файл MSG (OLE/CFB): ${error.message}',
        cause: error,
      );
    } catch (error) {
      throw MsgParseException(
        'Не удалось разобрать файл MSG: $error',
        cause: error,
      );
    }
  }

  /// Разбирает уже открытый CFB-контейнер.
  static EmailMessage parseCfb(CfbReader cfb) {
    try {
      return _parseCfbInner(cfb);
    } on MsgParseException {
      rethrow;
    } on CfbFormatException catch (error) {
      throw MsgParseException(
        'Повреждённый файл MSG (OLE/CFB): ${error.message}',
        cause: error,
      );
    } catch (error) {
      throw MsgParseException(
        'Не удалось разобрать файл MSG: $error',
        cause: error,
      );
    }
  }

  /// Читает и разбирает MSG-файл.
  static Future<EmailMessage> parseFile(File file) async {
    try {
      final bytes = await file.readAsBytes();
      return parseBytes(bytes);
    } on MsgParseException {
      rethrow;
    } on FileSystemException catch (error) {
      throw MsgParseException(
        'Не удалось прочитать файл MSG: ${file.path}.',
        cause: error,
      );
    } catch (error) {
      throw MsgParseException(
        'Не удалось разобрать файл MSG: $error',
        cause: error,
      );
    }
  }
}

EmailMessage _parseCfbInner(CfbReader cfb) {
  return _parseMessageStorage(cfb, '', 32, 0, _EmbeddedBudget());
}

const int _maxEmbeddedMessagesTotal = 100;

class _EmbeddedBudget {
  int remaining = _maxEmbeddedMessagesTotal;
  final Set<String> _visited = <String>{};

  bool take(String storagePrefix) {
    if (remaining <= 0) return false;
    if (!_visited.add(storagePrefix)) return false;
    remaining--;
    return true;
  }
}

EmailMessage _parseMessageStorage(
  CfbReader cfb,
  String prefix,
  int headerSize,
  int depth,
  _EmbeddedBudget budget,
) {
  final root = _MsgStorage(cfb, prefix, headerSize);
  root.charset = _resolveCodepage(root);

  final headersRaw = root.readStringProperty(0x007D);
  final headers = (headersRaw != null && headersRaw.trim().isNotEmpty)
      ? parseHeaderBlock(headersRaw, decodeRawBytes: false)
      : <String, List<String>>{};

  var subject = (root.readStringProperty(0x0037) ?? '').trim();
  final headerSubject = _headerFirst(headers, 'subject')?.trim();
  if (subject.isEmpty && headerSubject != null && headerSubject.isNotEmpty) {
    subject = headerSubject;
  }

  final senderName = root.readStringProperty(0x0C1A);
  final senderSmtp = root.readStringProperty(0x5D01);
  final senderEmail = root.readStringProperty(0x0C1F);
  var from = _buildFrom(senderName, senderSmtp, senderEmail);
  final headerFrom = _headerFirst(headers, 'from');
  if (headerFrom != null) {
    final parsed = parseSingleAddress(headerFrom);
    if (parsed != null) {
      if (from == null) {
        from = parsed;
      } else if (from.name == null && parsed.name != null) {
        from = EmailAddress(name: parsed.name, email: from.email);
      }
    }
  }

  final to = <EmailAddress>[];
  final cc = <EmailAddress>[];
  final bcc = <EmailAddress>[];
  for (final storageName in _findStorages(cfb, prefix, '__recip_version1.0_')) {
    final recipient = _MsgStorage(cfb, storageName, 8)..charset = root.charset;
    final display = recipient.readStringProperty(0x3001);
    final smtp = recipient.readStringProperty(0x39FE);
    final email = recipient.readStringProperty(0x3003);
    final parsed = _buildRecipient(display, smtp, email);
    if (parsed == null) continue;
    final type = recipient.getFixedLong(0x0C15) ?? 1;
    switch (type) {
      case 2:
        cc.add(parsed);
      case 3:
        bcc.add(parsed);
      default:
        to.add(parsed);
    }
  }
  if (to.isEmpty) {
    to.addAll(_parseDisplayList(root.readStringProperty(0x0E04)));
  }
  if (cc.isEmpty) {
    cc.addAll(_parseDisplayList(root.readStringProperty(0x0E03)));
  }
  if (bcc.isEmpty) {
    bcc.addAll(_parseDisplayList(root.readStringProperty(0x0E02)));
  }
  if (to.isEmpty) to.addAll(_parseHeaderAddresses(headers, 'to'));
  if (cc.isEmpty) cc.addAll(_parseHeaderAddresses(headers, 'cc'));
  if (bcc.isEmpty) bcc.addAll(_parseHeaderAddresses(headers, 'bcc'));
  final replyTo = _parseHeaderAddresses(headers, 'reply-to');

  final dateRawHeader = _headerFirst(headers, 'date')?.trim();
  final date =
      root.getFileTime(0x0E06) ??
      parseEmailDate(
        (dateRawHeader == null || dateRawHeader.isEmpty) ? null : dateRawHeader,
      );

  var messageId = root.readStringProperty(0x1035)?.trim();
  if (messageId == null || messageId.isEmpty) {
    messageId = _headerFirst(headers, 'message-id')?.trim();
  }
  final inReplyTo = _headerFirst(headers, 'in-reply-to')?.trim();
  final references = <String>[];
  for (final value in headers['references'] ?? const <String>[]) {
    references.addAll(parseMessageIdList(value));
  }

  var textBody = root.readBodyText();
  var htmlBody = root.readHtmlBody();
  var bodyFromRtf = false;
  final rtf = root.readRtfBody();
  if (rtf != null) {
    if ((textBody == null || textBody.trim().isEmpty) &&
        rtf.plainText.trim().isNotEmpty) {
      textBody = rtf.plainText;
      bodyFromRtf = true;
    }
    if ((htmlBody == null || htmlBody.trim().isEmpty) &&
        rtf.html.trim().isNotEmpty) {
      htmlBody = rtf.html;
      bodyFromRtf = true;
    }
  }

  final attachments = <EmailAttachment>[];
  final embeddedMessages = <EmailMessage>[];
  var attachIndex = 0;
  for (final storageName in _findStorages(
    cfb,
    prefix,
    '__attach_version1.0_',
  )) {
    attachIndex++;
    final attachment = _MsgStorage(cfb, storageName, 8)..charset = root.charset;
    final attachMethod = attachment.getFixedLong(0x3705);
    final data = attachment.readSubstg(0x3701, 0x0102);
    final embeddedPrefix = _findChildStorage(
      cfb,
      storageName,
      '__substg1.0_3701000d',
    );
    final isEmbedded =
        embeddedPrefix != null &&
        (attachMethod == 5 || (attachMethod == null && data == null));
    if (isEmbedded) {
      EmailMessage? embedded;
      if (depth < maxEmbeddedMessageDepth && budget.take(embeddedPrefix)) {
        try {
          embedded = _parseMessageStorage(
            cfb,
            embeddedPrefix,
            24,
            depth + 1,
            budget,
          );
        } on MsgParseException {
          embedded = null;
        } on CfbFormatException {
          embedded = null;
        }
      }
      if (embedded != null) {
        embeddedMessages.add(embedded);
        final longName = attachment.readStringProperty(0x3707);
        final shortName = attachment.readStringProperty(0x3704);
        final displayName = attachment.readStringProperty(0x3001);
        final mimeRaw = attachment.readStringProperty(0x370E);
        final normalizedMime = (mimeRaw ?? '').trim().toLowerCase();
        final embeddedContentType = normalizedMime.startsWith('message/')
            ? normalizedMime
            : 'message/rfc822';
        final contentIdRaw = attachment.readStringProperty(0x3712);
        final contentId = contentIdRaw == null
            ? null
            : stripAngleBrackets(contentIdRaw);
        final attachDate =
            attachment.getFileTime(0x3008) ?? attachment.getFileTime(0x3007);
        final rawName = _firstNonEmpty(<String?>[
          longName,
          shortName,
          displayName,
        ]);
        final filename = _embeddedAttachmentFilename(
          rawName,
          embedded.subject,
          attachIndex,
        );
        final emlBytes = emailMessageToEml(embedded);
        attachments.add(
          EmailAttachment(
            filename: filename,
            contentType: embeddedContentType,
            bytes: emlBytes,
            size: emlBytes.length,
            isInline: contentId != null && contentId.isNotEmpty,
            contentId: (contentId == null || contentId.isEmpty)
                ? null
                : contentId,
            date: attachDate,
            isEmbeddedMessage: true,
          ),
        );
        continue;
      }
      if (data == null) {
        // Встроенное сообщение глубже лимита или повреждено — пропускаем.
        continue;
      }
    }
    if (data == null) {
      // Вложение без бинарных данных — пропускаем.
      continue;
    }
    final longName = attachment.readStringProperty(0x3707);
    final shortName = attachment.readStringProperty(0x3704);
    final displayName = attachment.readStringProperty(0x3001);
    final filename =
        _firstNonEmpty(<String?>[longName, shortName, displayName]) ??
        'attachment_$attachIndex.bin';
    final mimeRaw = attachment.readStringProperty(0x370E);
    var contentType = (mimeRaw ?? '').trim();
    if (contentType.isEmpty) contentType = _guessMimeType(filename);
    final contentIdRaw = attachment.readStringProperty(0x3712);
    final contentId = contentIdRaw == null
        ? null
        : stripAngleBrackets(contentIdRaw);
    final attachDate =
        attachment.getFileTime(0x3008) ?? attachment.getFileTime(0x3007);
    attachments.add(
      EmailAttachment(
        filename: filename,
        contentType: contentType.toLowerCase(),
        bytes: Uint8List.fromList(data),
        size: data.length,
        isInline: contentId != null && contentId.isNotEmpty,
        contentId: (contentId == null || contentId.isEmpty) ? null : contentId,
        date: attachDate,
      ),
    );
  }

  return EmailMessage(
    subject: subject,
    from: from,
    to: List<EmailAddress>.unmodifiable(to),
    cc: List<EmailAddress>.unmodifiable(cc),
    bcc: List<EmailAddress>.unmodifiable(bcc),
    replyTo: List<EmailAddress>.unmodifiable(replyTo),
    date: date,
    dateRaw: (dateRawHeader == null || dateRawHeader.isEmpty)
        ? null
        : dateRawHeader,
    messageId: (messageId == null || messageId.isEmpty) ? null : messageId,
    inReplyTo: (inReplyTo == null || inReplyTo.isEmpty) ? null : inReplyTo,
    references: List<String>.unmodifiable(references),
    textBody: textBody,
    htmlBody: htmlBody,
    attachments: List<EmailAttachment>.unmodifiable(attachments),
    embeddedMessages: List<EmailMessage>.unmodifiable(embeddedMessages),
    bodyFromRtf: bodyFromRtf,
    headers: Map<String, List<String>>.unmodifiable(
      headers.map(
        (key, value) => MapEntry(key, List<String>.unmodifiable(value)),
      ),
    ),
  );
}

String _embeddedAttachmentFilename(
  String? baseName,
  String subject,
  int index,
) {
  var name = (baseName ?? '').trim();
  if (name.isEmpty) name = subject.trim();
  if (name.isEmpty) return 'embedded_message_$index.eml';
  final lower = name.toLowerCase();
  if (lower.endsWith('.eml')) return name;
  if (lower.endsWith('.msg')) {
    return '${name.substring(0, name.length - 4)}.eml';
  }
  return '$name.eml';
}

EmailAddress? _buildFrom(
  String? senderName,
  String? senderSmtp,
  String? senderEmail,
) {
  final email = _firstNonEmpty(<String?>[senderSmtp, senderEmail]);
  if (email == null) return null;
  final name = _firstNonEmpty(<String?>[senderName]);
  return EmailAddress(name: name, email: _stripMailto(email));
}

EmailAddress? _buildRecipient(String? display, String? smtp, String? email) {
  final address = _firstNonEmpty(<String?>[smtp, email]);
  final displayTrimmed = (display ?? '').trim();
  if (address != null) {
    String? name;
    if (displayTrimmed.isNotEmpty && !displayTrimmed.contains('@')) {
      name = displayTrimmed;
    }
    return EmailAddress(name: name, email: _stripMailto(address));
  }
  if (displayTrimmed.isNotEmpty) {
    return parseSingleAddress(displayTrimmed);
  }
  return null;
}

List<EmailAddress> _parseDisplayList(String? display) {
  if (display == null || display.trim().isEmpty) return const <EmailAddress>[];
  return parseAddressList(display);
}

List<EmailAddress> _parseHeaderAddresses(
  Map<String, List<String>> headers,
  String name,
) {
  final result = <EmailAddress>[];
  for (final value in headers[name] ?? const <String>[]) {
    result.addAll(parseAddressList(value));
  }
  return result;
}

String? _headerFirst(Map<String, List<String>> headers, String name) {
  final values = headers[name];
  if (values == null || values.isEmpty) return null;
  return values.first;
}

String? _firstNonEmpty(Iterable<String?> values) {
  for (final value in values) {
    if (value != null) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
  }
  return null;
}

String _stripMailto(String value) {
  final trimmed = value.trim();
  if (trimmed.toLowerCase().startsWith('mailto:')) {
    return trimmed.substring(7).trim();
  }
  return trimmed;
}

String _resolveCodepage(_MsgStorage root) {
  final codepage = root.getFixedLong(0x3FDE) ?? root.getFixedLong(0x3FFD);
  switch (codepage) {
    case 65001:
      return MailCharset.utf8Name;
    case 1251:
      return MailCharset.cp1251Name;
    case 1252:
      return MailCharset.cp1252Name;
    case 28591:
      return MailCharset.iso88591Name;
    case 28595:
      return MailCharset.iso88595Name;
    case 20866:
      return MailCharset.koi8rName;
    default:
      return MailCharset.cp1251Name;
  }
}

List<String> _findStorages(CfbReader cfb, String parentPrefix, String prefix) {
  final found = <String>{};
  final parentSlash = parentPrefix.isEmpty ? null : '$parentPrefix/';
  for (final path in cfb.listStreams()) {
    String relative;
    if (parentSlash == null) {
      relative = path;
    } else {
      if (!path.startsWith(parentSlash)) continue;
      relative = path.substring(parentSlash.length);
    }
    final slash = relative.indexOf('/');
    if (slash <= 0) continue;
    final head = relative.substring(0, slash);
    if (!head.startsWith(prefix)) continue;
    found.add(parentPrefix.isEmpty ? head : '$parentPrefix/$head');
  }
  final list = found.toList(growable: false);
  list.sort((a, b) {
    final ia = _storageIndex(a, prefix);
    final ib = _storageIndex(b, prefix);
    if (ia != ib) return ia.compareTo(ib);
    return a.compareTo(b);
  });
  return list;
}

int _storageIndex(String storagePath, String prefix) {
  final slash = storagePath.lastIndexOf('/');
  final name = slash < 0 ? storagePath : storagePath.substring(slash + 1);
  if (!name.startsWith(prefix)) return 0;
  var suffix = name.substring(prefix.length);
  if (suffix.startsWith('#')) suffix = suffix.substring(1);
  return int.tryParse(suffix, radix: 16) ?? 0;
}

String? _findChildStorage(
  CfbReader cfb,
  String parentPrefix,
  String childNameLower,
) {
  final parentSlash = '$parentPrefix/';
  for (final path in cfb.listStreams()) {
    if (!path.startsWith(parentSlash)) continue;
    final rest = path.substring(parentSlash.length);
    final slash = rest.indexOf('/');
    if (slash <= 0) continue;
    final head = rest.substring(0, slash);
    if (head.toLowerCase() == childNameLower) {
      return '$parentPrefix/$head';
    }
  }
  return null;
}

const Map<String, String> _mimeByExtension = <String, String>{
  'pdf': 'application/pdf',
  'zip': 'application/zip',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'txt': 'text/plain',
  'html': 'text/html',
  'htm': 'text/html',
  'csv': 'text/csv',
  'ics': 'text/calendar',
  'vcf': 'text/vcard',
  'eml': 'message/rfc822',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'tif': 'image/tiff',
  'tiff': 'image/tiff',
  'svg': 'image/svg+xml',
  'rtf': 'application/rtf',
  'json': 'application/json',
  'xml': 'application/xml',
};

String _guessMimeType(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot < 0 || dot == filename.length - 1) return 'application/octet-stream';
  final ext = filename.substring(dot + 1).toLowerCase();
  return _mimeByExtension[ext] ?? 'application/octet-stream';
}

class _FixedProp {
  const _FixedProp(this.type, this.value);

  final int type;
  final Uint8List value;
}

class _MsgStorage {
  _MsgStorage(this.cfb, this.prefix, this.headerSize) {
    _indexStreams();
    _parseFixedProperties();
  }

  final CfbReader cfb;
  final String prefix;
  final int headerSize;
  String charset = MailCharset.cp1251Name;

  final Map<String, String> _paths = <String, String>{};
  final Map<int, _FixedProp> _fixed = <int, _FixedProp>{};

  void _indexStreams() {
    for (final path in cfb.listStreams()) {
      if (prefix.isEmpty) {
        if (path.contains('/')) continue;
        _paths[path.toLowerCase()] = path;
      } else {
        final storagePrefix = '$prefix/';
        if (!path.startsWith(storagePrefix)) continue;
        final rest = path.substring(storagePrefix.length);
        if (rest.contains('/')) continue;
        _paths[rest.toLowerCase()] = path;
      }
    }
  }

  void _parseFixedProperties() {
    final path = _paths['__properties_version1.0'];
    if (path == null) return;
    final bytes = cfb.tryReadStream(path);
    if (bytes == null) return;
    var offset = headerSize;
    while (offset + 16 <= bytes.length) {
      final tag = _le32(bytes, offset);
      final id = tag & 0xFFFF;
      final type = (tag >> 16) & 0xFFFF;
      if (id != 0) {
        _fixed[id] = _FixedProp(
          type,
          Uint8List.fromList(bytes.sublist(offset + 8, offset + 16)),
        );
      }
      offset += 16;
    }
  }

  Uint8List? readSubstg(int id, int type) {
    final name = '__substg1.0_${_hex4(id)}${_hex4(type)}'.toLowerCase();
    final path = _paths[name];
    if (path == null) return null;
    return cfb.tryReadStream(path);
  }

  String? readStringProperty(int id) {
    String? emptyFallback;
    for (final type in const <int>[0x001F, 0x001E, 0x0102]) {
      final bytes = readSubstg(id, type);
      if (bytes == null) continue;
      final decoded = _decodeStringBytes(bytes, type);
      if (decoded.trim().isNotEmpty) return decoded;
      emptyFallback ??= decoded;
    }
    return emptyFallback;
  }

  String? readBodyText() {
    for (final type in const <int>[0x001F, 0x001E, 0x0102]) {
      final bytes = readSubstg(0x1000, type);
      if (bytes == null) continue;
      if (type == 0x001F) return _decodeUtf16LeText(bytes);
      if (type == 0x001E) return _decodeAnsiText(bytes);
      return _decodeAutoText(bytes);
    }
    return null;
  }

  String? readHtmlBody() {
    for (final type in const <int>[0x0102, 0x001F, 0x001E]) {
      final bytes = readSubstg(0x1013, type);
      if (bytes == null) continue;
      if (type == 0x001F) return _decodeUtf16LeText(bytes);
      if (type == 0x001E) return _decodeAnsiText(bytes);
      return _decodeHtmlBytes(bytes);
    }
    return null;
  }

  /// Читает и разбирает RTF-тело (`PR_RTF_COMPRESSED`, 0x1009).
  ///
  /// Поддерживаются compressed RTF (LZFu/MELA) в бинарном потоке 0102 и
  /// обычный RTF в строковых типах 001F/001E. При повреждённом RTF
  /// возвращает `null`, не срывая разбор письма.
  RtfDocument? readRtfBody() {
    final binary = readSubstg(0x1009, 0x0102);
    if (binary != null && binary.isNotEmpty) {
      try {
        return RtfParser.parseCompressed(binary);
      } on RtfDecodeException {
        return null;
      }
    }
    for (final type in const <int>[0x001F, 0x001E]) {
      final bytes = readSubstg(0x1009, type);
      if (bytes == null || bytes.isEmpty) continue;
      final text = _decodeStringBytes(bytes, type);
      if (text.trim().isEmpty) continue;
      try {
        return RtfParser.parseBytes(utf8.encode(text));
      } on RtfDecodeException {
        return null;
      }
    }
    return null;
  }

  int? getFixedLong(int id) {
    final prop = _fixed[id];
    if (prop != null && prop.type == 0x0003 && prop.value.length >= 4) {
      return _signed32(_le32(prop.value, 0));
    }
    final bytes = readSubstg(id, 0x0003);
    if (bytes != null && bytes.length >= 4) {
      return _signed32(_le32(bytes, 0));
    }
    return null;
  }

  DateTime? getFileTime(int id) {
    final prop = _fixed[id];
    if (prop != null && prop.type == 0x0040 && prop.value.length >= 8) {
      return _fileTimeToDate(prop.value, 0);
    }
    final bytes = readSubstg(id, 0x0040);
    if (bytes != null && bytes.length >= 8) {
      return _fileTimeToDate(bytes, 0);
    }
    return null;
  }

  String _decodeStringBytes(Uint8List bytes, int type) {
    switch (type) {
      case 0x001F:
        return _decodeUtf16LeText(bytes);
      case 0x001E:
        return _decodeAnsiText(bytes);
      default:
        return _decodeAutoText(bytes);
    }
  }

  String _decodeUtf16LeText(Uint8List bytes) {
    var end = bytes.length;
    if (end >= 2 && ((bytes[0] & 0xFF) == 0xFF && (bytes[1] & 0xFF) == 0xFE)) {
      return MailCharset.decodeUtf16(bytes, littleEndian: true);
    }
    while (end >= 2 && bytes[end - 1] == 0 && bytes[end - 2] == 0) {
      end -= 2;
    }
    if (end != bytes.length) {
      return MailCharset.decodeUtf16(
        Uint8List.sublistView(bytes, 0, end),
        littleEndian: true,
      );
    }
    return MailCharset.decodeUtf16(bytes, littleEndian: true);
  }

  String _decodeAnsiText(Uint8List bytes) {
    var end = bytes.length;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    final data = end == bytes.length
        ? bytes
        : Uint8List.sublistView(bytes, 0, end);
    return MailCharset.decode(data, charset);
  }

  String _decodeAutoText(Uint8List bytes) {
    var end = bytes.length;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    final data = end == bytes.length
        ? bytes
        : Uint8List.sublistView(bytes, 0, end);
    return MailCharset.decodeAuto(data);
  }

  String _decodeHtmlBytes(Uint8List bytes) {
    if (bytes.length >= 2) {
      final b0 = bytes[0] & 0xFF;
      final b1 = bytes[1] & 0xFF;
      if (b0 == 0xFF && b1 == 0xFE) {
        return MailCharset.decodeUtf16(bytes, littleEndian: true);
      }
      if (b0 == 0xFE && b1 == 0xFF) {
        return MailCharset.decodeUtf16(bytes, littleEndian: false);
      }
    }
    final probeLength = bytes.length < 4096 ? bytes.length : 4096;
    final probe = latin1.decode(
      bytes.sublist(0, probeLength),
      allowInvalid: true,
    );
    final match = RegExp(
      r'''charset\s*=\s*["']?([A-Za-z0-9_.\-]+)''',
      caseSensitive: false,
    ).firstMatch(probe);
    if (match != null) {
      return MailCharset.decode(bytes, match.group(1));
    }
    return _decodeAutoText(bytes);
  }
}

String _hex4(int value) =>
    value.toRadixString(16).padLeft(4, '0').toUpperCase();

int _le32(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) {
    throw const CfbFormatException(
      'Повреждённые данные MSG: выход за границы.',
    );
  }
  final value =
      (data[offset] & 0xFF) |
      ((data[offset + 1] & 0xFF) << 8) |
      ((data[offset + 2] & 0xFF) << 16) |
      ((data[offset + 3] & 0xFF) << 24);
  return value;
}

int _signed32(int value) => value >= 0x80000000 ? value - 0x100000000 : value;

DateTime? _fileTimeToDate(Uint8List data, int offset) {
  final low = _le32(data, offset);
  final high = _le32(data, offset + 4);
  final fileTime = high * 0x100000000 + low;
  if (fileTime <= 0) return null;
  final micros = fileTime ~/ 10;
  // Верхняя граница ~9999 год; защищает от мусора в FILETIME.
  if (micros > 300000000000000000) return null;
  final epoch = DateTime.utc(1601, 1, 1);
  final result = epoch.add(Duration(microseconds: micros));
  return result;
}
