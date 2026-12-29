import 'dart:convert';
import 'dart:typed_data';

import 'email_message.dart';

/// Сериализует разобранное письмо в байты RFC 822 (EML, UTF-8).
///
/// Используется для сохранения встроенных MSG-писем (`AttachMethod=5`) как
/// вложений `.eml`: заголовки с не-ASCII кодируются в encoded-words
/// (RFC 2047), тела и вложения — в base64. Вложенные письма, уже лежащие в
/// [EmailMessage.attachments] как `message/rfc822`, сохраняются обычными
/// MIME-частями без повторной рекурсии.
Uint8List emailMessageToEml(EmailMessage message) {
  final headers = StringBuffer();
  final from = message.from;
  if (from != null && from.email.trim().isNotEmpty) {
    headers.write('From: ${_formatAddress(from)}\r\n');
  }
  if (message.to.isNotEmpty) {
    headers.write('To: ${message.to.map(_formatAddress).join(', ')}\r\n');
  }
  if (message.cc.isNotEmpty) {
    headers.write('Cc: ${message.cc.map(_formatAddress).join(', ')}\r\n');
  }
  if (message.bcc.isNotEmpty) {
    headers.write('Bcc: ${message.bcc.map(_formatAddress).join(', ')}\r\n');
  }
  if (message.replyTo.isNotEmpty) {
    headers.write(
      'Reply-To: ${message.replyTo.map(_formatAddress).join(', ')}\r\n',
    );
  }
  final subject = _sanitizeHeaderValue(message.subject);
  if (subject.isNotEmpty) {
    headers.write('Subject: ${_encodeHeaderValue(subject)}\r\n');
  }
  final dateRaw = message.dateRaw?.trim();
  final date =
      (dateRaw != null && dateRaw.isNotEmpty && _isAsciiPrintable(dateRaw))
      ? dateRaw
      : (message.date == null ? null : _formatRfc5322Date(message.date!));
  if (date != null) {
    headers.write('Date: ${_sanitizeHeaderValue(date)}\r\n');
  }
  final messageId = message.messageId?.trim();
  if (messageId != null && messageId.isNotEmpty) {
    headers.write('Message-ID: ${_sanitizeHeaderValue(messageId)}\r\n');
  }
  final inReplyTo = message.inReplyTo?.trim();
  if (inReplyTo != null && inReplyTo.isNotEmpty) {
    headers.write('In-Reply-To: ${_sanitizeHeaderValue(inReplyTo)}\r\n');
  }
  if (message.references.isNotEmpty) {
    final refs = message.references
        .map(_sanitizeHeaderValue)
        .where((value) => value.isNotEmpty)
        .join(' ');
    if (refs.isNotEmpty) headers.write('References: $refs\r\n');
  }
  headers.write('MIME-Version: 1.0\r\n');

  final body = _buildBody(message);
  final String bodyText;
  if (message.attachments.isEmpty) {
    headers.write(body.topHeaders);
    bodyText = body.body;
  } else {
    const boundary = '----=_OmniForge_Mix';
    headers.write('Content-Type: multipart/mixed; boundary="$boundary"\r\n');
    final mixed = StringBuffer();
    final bodyPart = '${body.topHeaders}\r\n${body.body}';
    mixed.write('--$boundary\r\n$bodyPart');
    if (!bodyPart.endsWith('\r\n')) mixed.write('\r\n');
    for (final attachment in message.attachments) {
      final part = _attachmentPart(attachment);
      mixed
        ..write('--$boundary\r\n')
        ..write(part);
      if (!part.endsWith('\r\n')) mixed.write('\r\n');
    }
    mixed.write('--$boundary--\r\n');
    bodyText = mixed.toString();
  }

  final out = StringBuffer()
    ..write(headers)
    ..write('\r\n')
    ..write(bodyText);
  return Uint8List.fromList(utf8.encode(out.toString()));
}

class _EmlBody {
  const _EmlBody({required this.topHeaders, required this.body});

  final String topHeaders;
  final String body;
}

_EmlBody _buildBody(EmailMessage message) {
  final text = message.textBody ?? '';
  final html = message.htmlBody ?? '';
  final hasText = text.isNotEmpty;
  final hasHtml = html.isNotEmpty;
  if (hasText && hasHtml) {
    const boundary = '----=_OmniForge_Alt';
    final buffer = StringBuffer();
    for (final part in <String>[
      _textPart(text, 'plain'),
      _textPart(html, 'html'),
    ]) {
      buffer
        ..write('--$boundary\r\n')
        ..write(part);
      if (!part.endsWith('\r\n')) buffer.write('\r\n');
    }
    buffer.write('--$boundary--\r\n');
    return _EmlBody(
      topHeaders:
          'Content-Type: multipart/alternative; boundary="$boundary"\r\n',
      body: buffer.toString(),
    );
  }
  final subtype = hasHtml ? 'html' : 'plain';
  final content = hasHtml ? html : text;
  return _EmlBody(
    topHeaders:
        'Content-Type: text/$subtype; charset=utf-8\r\n'
        'Content-Transfer-Encoding: base64\r\n',
    body: _base64Lines(utf8.encode(content)),
  );
}

String _textPart(String content, String subtype) {
  return 'Content-Type: text/$subtype; charset=utf-8\r\n'
      'Content-Transfer-Encoding: base64\r\n'
      '\r\n'
      '${_base64Lines(utf8.encode(content))}';
}

String _attachmentPart(EmailAttachment attachment) {
  final rawName = attachment.filename.trim();
  final name = _sanitizeHeaderValue(
    rawName.isEmpty ? 'attachment.bin' : rawName,
  );
  final encodedName = _headerParamValue(name);
  final rawMime = attachment.contentType.trim();
  final mime = _sanitizeHeaderValue(
    rawMime.isEmpty ? 'application/octet-stream' : rawMime,
  );
  final buffer = StringBuffer()
    ..write('Content-Type: $mime; name="$encodedName"\r\n')
    ..write(
      'Content-Disposition: '
      '${attachment.isInline ? 'inline' : 'attachment'}; '
      'filename="$encodedName"\r\n',
    )
    ..write('Content-Transfer-Encoding: base64\r\n');
  final contentId = attachment.contentId?.trim();
  if (contentId != null && contentId.isNotEmpty) {
    final cleanId = contentId.replaceAll('<', '').replaceAll('>', '').trim();
    if (cleanId.isNotEmpty) {
      buffer.write('Content-ID: <${_sanitizeHeaderValue(cleanId)}>\r\n');
    }
  }
  buffer
    ..write('\r\n')
    ..write(_base64Lines(attachment.bytes));
  return buffer.toString();
}

String _base64Lines(List<int> bytes) {
  if (bytes.isEmpty) return '';
  final encoded = base64.encode(bytes);
  final out = StringBuffer();
  for (var i = 0; i < encoded.length; i += 76) {
    final end = i + 76 > encoded.length ? encoded.length : i + 76;
    out
      ..write(encoded.substring(i, end))
      ..write('\r\n');
  }
  return out.toString();
}

String _formatAddress(EmailAddress address) {
  final email = _sanitizeHeaderValue(address.email.trim());
  final name = _sanitizeHeaderValue(address.displayName);
  if (name.isEmpty) return email;
  if (_needsEncodedWord(name)) {
    return '${_encodeWord(name)} <$email>';
  }
  if (RegExp(r'[()<>@,;:\\".\[\]]').hasMatch(name)) {
    final escaped = name.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
    return '"$escaped" <$email>';
  }
  return '$name <$email>';
}

String _encodeHeaderValue(String value) {
  if (!_needsEncodedWord(value)) return value;
  return _encodeWord(value);
}

String _headerParamValue(String value) {
  if (_needsEncodedWord(value)) return _encodeWord(value);
  return value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
}

bool _needsEncodedWord(String value) {
  if (value.contains('=?')) return true;
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit > 0x7E) return true;
  }
  return false;
}

bool _isAsciiPrintable(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit > 0x7E) return false;
  }
  return true;
}

String _encodeWord(String value) {
  final encoded = base64.encode(utf8.encode(value));
  return '=?UTF-8?B?$encoded?=';
}

String _sanitizeHeaderValue(String value) {
  return value.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
}

const List<String> _weekdays = <String>[
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];

const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _formatRfc5322Date(DateTime date) {
  final u = date.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${_weekdays[u.weekday - 1]}, ${two(u.day)} '
      '${_months[u.month - 1]} ${u.year} '
      '${two(u.hour)}:${two(u.minute)}:${two(u.second)} +0000';
}
