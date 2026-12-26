/// Разбор человекочитаемых размеров для CLI (`--max-size`).
///
/// Поддерживаются значения вида `2MB`, `1.5MB`, `2 MB`, `500KB`, `2048kb`,
/// `100000B`, `500000` (без единицы — байты). Единицы B, KB, MB, GB
/// регистронезависимы, коэффициенты — 1024; результат округляется до байта.
library;

final RegExp _sizePattern = RegExp(r'^(\d+(?:\.\d+)?)\s*([a-zA-Z]*)$');

/// Разбирает строку размера в байты.
///
/// Бросает [FormatException] с понятным сообщением при некорректном числе,
/// неизвестной единице или неположительном результате.
int parseByteSize(String raw) {
  final trimmed = raw.trim();
  final normalized = trimmed.replaceAll(',', '.');
  final match = _sizePattern.firstMatch(normalized);
  if (match == null) {
    throw FormatException(
      'Некорректный размер «$raw»: ожидается число с единицей B, KB, MB или '
      'GB (например, 2MB).',
    );
  }
  final number = double.tryParse(match.group(1)!);
  if (number == null || !number.isFinite) {
    throw FormatException('Некорректное число в размере «$raw».');
  }
  final unitRaw = match.group(2)!;
  final unit = unitRaw.toLowerCase();
  final int multiplier;
  switch (unit) {
    case '':
    case 'b':
      multiplier = 1;
    case 'k':
    case 'kb':
    case 'kib':
      multiplier = 1024;
    case 'm':
    case 'mb':
    case 'mib':
      multiplier = 1024 * 1024;
    case 'g':
    case 'gb':
    case 'gib':
      multiplier = 1024 * 1024 * 1024;
    default:
      throw FormatException(
        'Неизвестная единица размера «$unitRaw»: допустимо B, KB, MB или GB.',
      );
  }
  final scaled = number * multiplier;
  if (!scaled.isFinite || scaled > 9007199254740991) {
    throw FormatException('Размер «$raw» слишком велик.');
  }
  final bytes = scaled.round();
  if (bytes <= 0) {
    throw FormatException('Размер «$raw» должен быть положительным.');
  }
  return bytes;
}
