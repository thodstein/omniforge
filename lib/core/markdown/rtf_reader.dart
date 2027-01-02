import 'dart:typed_data';

import '../mail/mail_rtf.dart';

/// Ошибка чтения RTF в безопасном просмотре (сообщение на русском).
class RtfReadException implements Exception {
  const RtfReadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Безопасное чтение RTF в простой текст.
///
/// Поддерживаются группы `{…}`, управляющие слова, `\'hh` с кодовой
/// страницей из `\ansicpg` (включая 1251), `\uN`, `\par`/`\line`, `\tab`,
/// кириллица; разбор делегируется проверенному [RtfParser] (чистый Dart,
/// без внешних процессов и сети). Размер файла ограничен [maxBytes],
/// длина результата — [maxOutputChars].
abstract final class RtfReader {
  static const int maxBytes = 20 * 1024 * 1024;
  static const int maxOutputChars = 4 * 1024 * 1024;

  /// Проверяет, что поток похож на несжатый RTF (`{\rtf…`).
  static bool looksLikeRtf(List<int> bytes) {
    if (bytes.isEmpty) return false;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    return CompressedRtfCodec.isRawRtf(data);
  }

  /// Извлекает читаемый текст из RTF-документа.
  ///
  /// Бросает [RtfReadException] с русским сообщением для пустого,
  /// слишком большого или повреждённого файла.
  static String convert(List<int> bytes) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (data.isEmpty) {
      throw const RtfReadException('Файл RTF пуст.');
    }
    if (data.length > maxBytes) {
      throw RtfReadException(
        'Файл RTF слишком большой для безопасного просмотра '
        '(лимит ${maxBytes ~/ (1024 * 1024)} МБ).',
      );
    }
    if (!CompressedRtfCodec.isRawRtf(data)) {
      throw const RtfReadException('Файл не является корректным RTF.');
    }
    final String text;
    try {
      text = RtfParser.parseBytes(data).plainText;
    } on RtfDecodeException catch (error) {
      throw RtfReadException('Не удалось разобрать RTF: ${error.message}');
    } on Object catch (error) {
      throw RtfReadException('Не удалось разобрать RTF: $error');
    }
    if (text.length > maxOutputChars) {
      return '${text.substring(0, maxOutputChars)}\n…';
    }
    return text;
  }
}
