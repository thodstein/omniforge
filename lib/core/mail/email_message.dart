import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Почтовый адрес с необязательным отображаемым именем.
class EmailAddress {
  const EmailAddress({this.name, required this.email});

  final String? name;
  final String email;

  /// Отображаемое имя без кавычек/пробелов; пустая строка, если имени нет.
  String get displayName => (name ?? '').trim();

  /// Строковое представление: `Имя <a@b>` или `a@b`.
  String get display {
    final n = displayName;
    if (n.isEmpty) return email;
    return '$n <$email>';
  }

  @override
  String toString() => display;
}

/// Максимальная глубина рекурсивного разбора вложенных писем
/// (MSG `AttachMethod=5` и EML `message/rfc822`).
const int maxEmbeddedMessageDepth = 5;

/// Вложение письма (обычное или встроенное/related с Content-ID).
class EmailAttachment {
  const EmailAttachment({
    required this.filename,
    required this.contentType,
    required this.bytes,
    required this.size,
    this.isInline = false,
    this.contentId,
    this.date,
    this.isEmbeddedMessage = false,
  });

  final String filename;
  final String contentType;
  final Uint8List bytes;
  final int size;
  final bool isInline;
  final String? contentId;
  final DateTime? date;

  /// `true`, если вложение — сырая копия вложенного письма
  /// (`message/rfc822`), которое разобрано в [EmailMessage.embeddedMessages].
  ///
  /// Такие вложения сохраняются [EmailMessage.saveAttachments] (как `.eml`),
  /// но не дублируются в списке вложений при рендере PDF/HTML: вложенное
  /// письмо показывается отдельным блоком.
  final bool isEmbeddedMessage;

  @override
  String toString() =>
      'EmailAttachment($filename, $contentType, $size байт, inline: $isInline'
      '${isEmbeddedMessage ? ', embedded' : ''})';
}

/// Разобранное электронное письмо (EML или MSG).
class EmailMessage {
  const EmailMessage({
    this.subject = '',
    this.from,
    this.to = const <EmailAddress>[],
    this.cc = const <EmailAddress>[],
    this.bcc = const <EmailAddress>[],
    this.replyTo = const <EmailAddress>[],
    this.date,
    this.dateRaw,
    this.messageId,
    this.inReplyTo,
    this.references = const <String>[],
    this.textBody,
    this.htmlBody,
    this.attachments = const <EmailAttachment>[],
    this.embeddedMessages = const <EmailMessage>[],
    this.bodyFromRtf = false,
    this.headers = const <String, List<String>>{},
  });

  final String subject;
  final EmailAddress? from;
  final List<EmailAddress> to;
  final List<EmailAddress> cc;
  final List<EmailAddress> bcc;
  final List<EmailAddress> replyTo;

  /// Дата письма, приведённая к UTC (если её удалось разобрать).
  final DateTime? date;

  /// Исходная строка заголовка Date (как в письме).
  final String? dateRaw;

  final String? messageId;
  final String? inReplyTo;
  final List<String> references;

  final String? textBody;
  final String? htmlBody;
  final List<EmailAttachment> attachments;

  /// Вложенные письма (MSG `AttachMethod=5`, EML `message/rfc822`),
  /// разобранные рекурсивно с ограничением [maxEmbeddedMessageDepth].
  final List<EmailMessage> embeddedMessages;

  /// `true`, если [textBody] и/или [htmlBody] были заполнены из
  /// RTF-тела MSG (`PR_RTF_COMPRESSED`, 0x1009), когда обычных тел не было.
  final bool bodyFromRtf;

  /// Заголовки письма: ключ в нижнем регистре, значения развёрнуты и
  /// декодированы из encoded-words (RFC 2047).
  final Map<String, List<String>> headers;

  /// Вложения для списка в PDF/HTML: без сырых копий вложенных писем
  /// ([EmailAttachment.isEmbeddedMessage]), которые рендерятся отдельно.
  List<EmailAttachment> get displayAttachments =>
      List<EmailAttachment>.unmodifiable(
        attachments.where((attachment) => !attachment.isEmbeddedMessage),
      );

  /// Сохраняет все вложения в [outputDir] с безопасными уникальными именами.
  ///
  /// Имена очищаются от путей и запрещённых в Windows символов (path
  /// traversal исключён), коллизии получают суффикс `_2`, `_3`, ….
  /// Файлы записываются атомарно с точки зрения вызывающего кода: байты
  /// пишутся целиком через [File.writeAsBytes]; при наличии даты вложения
  /// выставляется `lastModified` (best-effort).
  ///
  /// Вложенные письма, разобранные из MSG (`AttachMethod=5`) и EML
  /// (`message/rfc822`), присутствуют в [attachments] как `message/rfc822`
  /// ([EmailAttachment.isEmbeddedMessage] = `true`) и сохраняются как `.eml`.
  Future<List<File>> saveAttachments(Directory outputDir) async {
    await outputDir.create(recursive: true);
    final root = p.normalize(outputDir.absolute.path);
    final used = <String>{};
    final result = <File>[];
    for (var i = 0; i < attachments.length; i++) {
      final attachment = attachments[i];
      final fallback = 'attachment_${i + 1}.bin';
      var safeName = sanitizeAttachmentFilename(
        attachment.filename,
        fallback: fallback,
      );
      var target = p.normalize(p.join(root, safeName));
      if (!p.isWithin(root, target)) {
        safeName = fallback;
        target = p.normalize(p.join(root, safeName));
      }
      final uniqueName = _uniqueFileName(root, safeName, used);
      final file = File(p.join(root, uniqueName));
      await file.writeAsBytes(attachment.bytes, flush: true);
      final date = attachment.date;
      if (date != null) {
        try {
          await file.setLastModified(date);
        } on FileSystemException {
          // Установка времени изменения — необязательный шаг; файл уже записан.
        }
      }
      result.add(file);
    }
    return result;
  }
}

/// Функциональная обёртка над [EmailMessage.saveAttachments].
Future<List<File>> saveAttachments(EmailMessage message, Directory outputDir) =>
    message.saveAttachments(outputDir);

const Set<String> _reservedWindowsNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

/// Превращает произвольное имя вложения в безопасное имя файла Windows.
///
/// Отбрасывает каталоги (`/` и `\`), запрещённые символы `< > : " / \ | ? *`
/// и управляющие символы заменяет на `_`, удаляет ведущие/хвостовые точки и
/// пробелы, защищает зарезервированные имена устройств (`CON`, `NUL`, …),
/// ограничивает длину 120 символами (по рунам), сохраняя расширение.
String sanitizeAttachmentFilename(
  String raw, {
  String fallback = 'attachment.bin',
}) {
  var name = raw.replaceAll('\\', '/');
  final slash = name.lastIndexOf('/');
  if (slash >= 0) name = name.substring(slash + 1);
  name = name.replaceFirst(RegExp(r'^[A-Za-z]:'), '');
  final cleaned = StringBuffer();
  for (final rune in name.runes) {
    if (rune < 0x20 || rune == 0x7F) continue;
    if (rune == 0x3C ||
        rune == 0x3E ||
        rune == 0x3A ||
        rune == 0x22 ||
        rune == 0x2F ||
        rune == 0x5C ||
        rune == 0x7C ||
        rune == 0x3F ||
        rune == 0x2A) {
      cleaned.write('_');
    } else {
      cleaned.writeCharCode(rune);
    }
  }
  var result = cleaned.toString().trim();
  result = result.replaceAll(RegExp(r'^[ .]+'), '');
  result = result.replaceAll(RegExp(r'[ .]+$'), '');
  if (result.isEmpty || result == '.' || result == '..') return fallback;
  final dot = result.lastIndexOf('.');
  final base = (dot > 0 ? result.substring(0, dot) : result).toUpperCase();
  if (_reservedWindowsNames.contains(base)) {
    result = '_$result';
  }
  result = _truncateFileName(result, 120);
  return result.isEmpty ? fallback : result;
}

String _truncateFileName(String name, int maxRunes) {
  final runes = name.runes.toList(growable: false);
  if (runes.length <= maxRunes) return name;
  final dot = name.lastIndexOf('.');
  var extension = '';
  var base = name;
  if (dot > 0) {
    final ext = name.substring(dot);
    if (ext.runes.length <= 20) {
      extension = ext;
      base = name.substring(0, dot);
    }
  }
  final baseRunes = base.runes.toList(growable: false);
  final extRunes = extension.runes.length;
  final keep = maxRunes - extRunes;
  if (keep <= 1) return String.fromCharCodes(runes.take(maxRunes));
  final trimmed = String.fromCharCodes(baseRunes.take(keep)).trim();
  if (trimmed.isEmpty) return String.fromCharCodes(runes.take(maxRunes));
  return '$trimmed$extension';
}

String _uniqueFileName(String root, String name, Set<String> used) {
  final dot = name.lastIndexOf('.');
  final base = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  var candidate = name;
  var index = 2;
  while (used.contains(candidate.toLowerCase()) ||
      File(p.join(root, candidate)).existsSync()) {
    candidate = '${base}_$index$extension';
    index++;
  }
  used.add(candidate.toLowerCase());
  return candidate;
}
