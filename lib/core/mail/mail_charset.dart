import 'dart:convert';
import 'dart:typed_data';

/// Локальные таблицы кодировок для почтовых форматов (EML/MSG), VCF и ICS.
///
/// Модуль намеренно автономный: не зависит от других модулей кодировок
/// проекта. Поддерживаются UTF-8, US-ASCII, windows-1251 (CP1251),
/// windows-1252, KOI8-R, ISO-8859-1, ISO-8859-5 и UTF-16 (LE/BE, с BOM или
/// без). Неизвестная кодировка декодируется как UTF-8 с заменой битых
/// последовательностей (`U+FFFD`), декодер никогда не бросает исключений.
abstract final class MailCharset {
  static const String utf8Name = 'utf-8';
  static const String asciiName = 'us-ascii';
  static const String cp1251Name = 'windows-1251';
  static const String cp1252Name = 'windows-1252';
  static const String koi8rName = 'koi8-r';
  static const String iso88591Name = 'iso-8859-1';
  static const String iso88595Name = 'iso-8859-5';
  static const String utf16leName = 'utf-16le';
  static const String utf16beName = 'utf-16be';

  /// Старшая половина таблицы Windows-1251 (байты 0x80–0xFF).
  static const List<int> cp1251High = <int>[
    0x0402,
    0x0403,
    0x201A,
    0x0453,
    0x201E,
    0x2026,
    0x2020,
    0x2021,
    0x20AC,
    0x2030,
    0x0409,
    0x2039,
    0x040A,
    0x040C,
    0x040B,
    0x040F,
    0x0452,
    0x2018,
    0x2019,
    0x201C,
    0x201D,
    0x2022,
    0x2013,
    0x2014,
    0x0098,
    0x2122,
    0x0459,
    0x203A,
    0x045A,
    0x045C,
    0x045B,
    0x045F,
    0x00A0,
    0x040E,
    0x045E,
    0x0408,
    0x00A4,
    0x0490,
    0x00A6,
    0x00A7,
    0x0401,
    0x00A9,
    0x0404,
    0x00AB,
    0x00AC,
    0x00AD,
    0x00AE,
    0x0407,
    0x00B0,
    0x00B1,
    0x0406,
    0x0456,
    0x0491,
    0x00B5,
    0x00B6,
    0x00B7,
    0x0451,
    0x2116,
    0x0454,
    0x00BB,
    0x0458,
    0x0405,
    0x0455,
    0x0457,
    0x0410,
    0x0411,
    0x0412,
    0x0413,
    0x0414,
    0x0415,
    0x0416,
    0x0417,
    0x0418,
    0x0419,
    0x041A,
    0x041B,
    0x041C,
    0x041D,
    0x041E,
    0x041F,
    0x0420,
    0x0421,
    0x0422,
    0x0423,
    0x0424,
    0x0425,
    0x0426,
    0x0427,
    0x0428,
    0x0429,
    0x042A,
    0x042B,
    0x042C,
    0x042D,
    0x042E,
    0x042F,
    0x0430,
    0x0431,
    0x0432,
    0x0433,
    0x0434,
    0x0435,
    0x0436,
    0x0437,
    0x0438,
    0x0439,
    0x043A,
    0x043B,
    0x043C,
    0x043D,
    0x043E,
    0x043F,
    0x0440,
    0x0441,
    0x0442,
    0x0443,
    0x0444,
    0x0445,
    0x0446,
    0x0447,
    0x0448,
    0x0449,
    0x044A,
    0x044B,
    0x044C,
    0x044D,
    0x044E,
    0x044F,
  ];

  /// Старшая половина таблицы KOI8-R (байты 0x80–0xFF).
  static const List<int> koi8rHigh = <int>[
    0x2500,
    0x2502,
    0x250C,
    0x2510,
    0x2514,
    0x2518,
    0x251C,
    0x2524,
    0x252C,
    0x2534,
    0x253C,
    0x2580,
    0x2584,
    0x2588,
    0x258C,
    0x2590,
    0x2591,
    0x2592,
    0x2593,
    0x2320,
    0x25A0,
    0x2219,
    0x221A,
    0x2248,
    0x2264,
    0x2265,
    0x00A0,
    0x2321,
    0x00B0,
    0x00B2,
    0x00B7,
    0x00F7,
    0x2550,
    0x2551,
    0x2552,
    0x0451,
    0x2553,
    0x2554,
    0x2555,
    0x2556,
    0x2557,
    0x2558,
    0x2559,
    0x255A,
    0x255B,
    0x255C,
    0x255D,
    0x255E,
    0x255F,
    0x2560,
    0x2561,
    0x0401,
    0x2562,
    0x2563,
    0x2564,
    0x2565,
    0x2566,
    0x2567,
    0x2568,
    0x2569,
    0x256A,
    0x256B,
    0x256C,
    0x00A9,
    0x044E,
    0x0430,
    0x0431,
    0x0446,
    0x0434,
    0x0435,
    0x0444,
    0x0433,
    0x0445,
    0x0438,
    0x0439,
    0x043A,
    0x043B,
    0x043C,
    0x043D,
    0x043E,
    0x043F,
    0x044F,
    0x0440,
    0x0441,
    0x0442,
    0x0443,
    0x0436,
    0x0432,
    0x044C,
    0x044B,
    0x0437,
    0x0448,
    0x044D,
    0x0449,
    0x0447,
    0x044A,
    0x042E,
    0x0410,
    0x0411,
    0x0426,
    0x0414,
    0x0415,
    0x0424,
    0x0413,
    0x0425,
    0x0418,
    0x0419,
    0x041A,
    0x041B,
    0x041C,
    0x041D,
    0x041E,
    0x041F,
    0x042F,
    0x0420,
    0x0421,
    0x0422,
    0x0423,
    0x0416,
    0x0412,
    0x042C,
    0x042B,
    0x0417,
    0x0428,
    0x042D,
    0x0429,
    0x0427,
    0x042A,
  ];

  /// Старшая половина таблицы ISO-8859-5 (байты 0x80–0xFF).
  static const List<int> iso88595High = <int>[
    0x0080,
    0x0081,
    0x0082,
    0x0083,
    0x0084,
    0x0085,
    0x0086,
    0x0087,
    0x0088,
    0x0089,
    0x008A,
    0x008B,
    0x008C,
    0x008D,
    0x008E,
    0x008F,
    0x0090,
    0x0091,
    0x0092,
    0x0093,
    0x0094,
    0x0095,
    0x0096,
    0x0097,
    0x0098,
    0x0099,
    0x009A,
    0x009B,
    0x009C,
    0x009D,
    0x009E,
    0x009F,
    0x00A0,
    0x0401,
    0x0402,
    0x0403,
    0x0404,
    0x0405,
    0x0406,
    0x0407,
    0x0408,
    0x0409,
    0x040A,
    0x040B,
    0x040C,
    0x00AD,
    0x040E,
    0x040F,
    0x0410,
    0x0411,
    0x0412,
    0x0413,
    0x0414,
    0x0415,
    0x0416,
    0x0417,
    0x0418,
    0x0419,
    0x041A,
    0x041B,
    0x041C,
    0x041D,
    0x041E,
    0x041F,
    0x0420,
    0x0421,
    0x0422,
    0x0423,
    0x0424,
    0x0425,
    0x0426,
    0x0427,
    0x0428,
    0x0429,
    0x042A,
    0x042B,
    0x042C,
    0x042D,
    0x042E,
    0x042F,
    0x0430,
    0x0431,
    0x0432,
    0x0433,
    0x0434,
    0x0435,
    0x0436,
    0x0437,
    0x0438,
    0x0439,
    0x043A,
    0x043B,
    0x043C,
    0x043D,
    0x043E,
    0x043F,
    0x0440,
    0x0441,
    0x0442,
    0x0443,
    0x0444,
    0x0445,
    0x0446,
    0x0447,
    0x0448,
    0x0449,
    0x044A,
    0x044B,
    0x044C,
    0x044D,
    0x044E,
    0x044F,
    0x2116,
    0x0451,
    0x0452,
    0x0453,
    0x0454,
    0x0455,
    0x0456,
    0x0457,
    0x0458,
    0x0459,
    0x045A,
    0x045B,
    0x045C,
    0x00A7,
    0x045E,
    0x045F,
  ];

  /// Старшая половина таблицы Windows-1252 (байты 0x80–0xFF).
  static const List<int> cp1252High = <int>[
    0x20AC,
    0x0081,
    0x201A,
    0x0192,
    0x201E,
    0x2026,
    0x2020,
    0x2021,
    0x02C6,
    0x2030,
    0x0160,
    0x2039,
    0x0152,
    0x008D,
    0x017D,
    0x008F,
    0x0090,
    0x2018,
    0x2019,
    0x201C,
    0x201D,
    0x2022,
    0x2013,
    0x2014,
    0x02DC,
    0x2122,
    0x0161,
    0x203A,
    0x0153,
    0x009D,
    0x017E,
    0x0178,
    0x00A0,
    0x00A1,
    0x00A2,
    0x00A3,
    0x00A4,
    0x00A5,
    0x00A6,
    0x00A7,
    0x00A8,
    0x00A9,
    0x00AA,
    0x00AB,
    0x00AC,
    0x00AD,
    0x00AE,
    0x00AF,
    0x00B0,
    0x00B1,
    0x00B2,
    0x00B3,
    0x00B4,
    0x00B5,
    0x00B6,
    0x00B7,
    0x00B8,
    0x00B9,
    0x00BA,
    0x00BB,
    0x00BC,
    0x00BD,
    0x00BE,
    0x00BF,
    0x00C0,
    0x00C1,
    0x00C2,
    0x00C3,
    0x00C4,
    0x00C5,
    0x00C6,
    0x00C7,
    0x00C8,
    0x00C9,
    0x00CA,
    0x00CB,
    0x00CC,
    0x00CD,
    0x00CE,
    0x00CF,
    0x00D0,
    0x00D1,
    0x00D2,
    0x00D3,
    0x00D4,
    0x00D5,
    0x00D6,
    0x00D7,
    0x00D8,
    0x00D9,
    0x00DA,
    0x00DB,
    0x00DC,
    0x00DD,
    0x00DE,
    0x00DF,
    0x00E0,
    0x00E1,
    0x00E2,
    0x00E3,
    0x00E4,
    0x00E5,
    0x00E6,
    0x00E7,
    0x00E8,
    0x00E9,
    0x00EA,
    0x00EB,
    0x00EC,
    0x00ED,
    0x00EE,
    0x00EF,
    0x00F0,
    0x00F1,
    0x00F2,
    0x00F3,
    0x00F4,
    0x00F5,
    0x00F6,
    0x00F7,
    0x00F8,
    0x00F9,
    0x00FA,
    0x00FB,
    0x00FC,
    0x00FD,
    0x00FE,
    0x00FF,
  ];

  static const Map<String, String> _aliases = <String, String>{
    'utf-8': utf8Name,
    'utf8': utf8Name,
    'unicode-1-1-utf-8': utf8Name,
    'us-ascii': asciiName,
    'ascii': asciiName,
    'ansi_x3.4-1968': asciiName,
    'iso-ir-6': asciiName,
    'csascii': asciiName,
    'windows-1251': cp1251Name,
    'cp1251': cp1251Name,
    'cp-1251': cp1251Name,
    'win-1251': cp1251Name,
    'windows1251': cp1251Name,
    'x-cp1251': cp1251Name,
    '1251': cp1251Name,
    'windows-1252': cp1252Name,
    'cp1252': cp1252Name,
    'cp-1252': cp1252Name,
    'win-1252': cp1252Name,
    'x-cp1252': cp1252Name,
    'koi8-r': koi8rName,
    'koi8r': koi8rName,
    'koi8': koi8rName,
    'cskoi8r': koi8rName,
    'iso-8859-1': iso88591Name,
    'iso8859-1': iso88591Name,
    'iso88591': iso88591Name,
    'iso_8859-1': iso88591Name,
    'latin1': iso88591Name,
    'latin-1': iso88591Name,
    'l1': iso88591Name,
    'iso-8859-5': iso88595Name,
    'iso8859-5': iso88595Name,
    'iso88595': iso88595Name,
    'iso_8859-5': iso88595Name,
    'cyrillic': iso88595Name,
    'utf-16le': utf16leName,
    'utf16le': utf16leName,
    'utf-16-le': utf16leName,
    'utf-16be': utf16beName,
    'utf16be': utf16beName,
    'utf-16-be': utf16beName,
    'utf-16': 'utf-16',
    'utf16': 'utf-16',
  };

  /// Нормализует имя кодировки (регистр, кавычки, языковой суффикс RFC 2231).
  ///
  /// Возвращает каноническое имя из [utf8Name], [cp1251Name], … или
  /// нижний регистр исходного имени для неизвестных кодировок.
  static String normalizeName(String? charset) {
    if (charset == null) return '';
    var name = charset.trim();
    while (name.length >= 2 &&
        ((name.startsWith('"') && name.endsWith('"')) ||
            (name.startsWith("'") && name.endsWith("'")))) {
      name = name.substring(1, name.length - 1).trim();
    }
    final star = name.indexOf('*');
    if (star >= 0) name = name.substring(0, star);
    name = name.toLowerCase();
    return _aliases[name] ?? name;
  }

  /// Декодирует байты с явно указанной кодировкой.
  ///
  /// Если [charset] пуст или `null`, используется эвристика [decodeAuto].
  /// Неизвестная кодировка декодируется как UTF-8 с заменой битых байтов.
  static String decode(List<int> bytes, String? charset) {
    final normalized = normalizeName(charset);
    if (normalized.isEmpty) return decodeAuto(bytes);
    switch (normalized) {
      case utf8Name:
        return _decodeUtf8(bytes);
      case asciiName:
        return _decodeAscii(bytes);
      case cp1251Name:
        return _decodeTable(bytes, cp1251High);
      case cp1252Name:
        return _decodeTable(bytes, cp1252High);
      case koi8rName:
        return _decodeTable(bytes, koi8rHigh);
      case iso88591Name:
        return String.fromCharCodes(bytes);
      case iso88595Name:
        return _decodeTable(bytes, iso88595High);
      case utf16leName:
        return decodeUtf16(bytes, littleEndian: true);
      case utf16beName:
        return decodeUtf16(bytes, littleEndian: false);
      case 'utf-16':
        return decodeUtf16(bytes, littleEndian: null);
      default:
        return _decodeUtf8(bytes);
    }
  }

  /// Декодирует байты без явной кодировки: UTF-8 (строго), при ошибке —
  /// windows-1251 (типичная кириллическая кодировка писем).
  static String decodeAuto(List<int> bytes) {
    if (_hasUtf8Bom(bytes)) return _decodeUtf8(bytes);
    if (_hasUtf16LeBom(bytes)) return decodeUtf16(bytes, littleEndian: true);
    if (_hasUtf16BeBom(bytes)) return decodeUtf16(bytes, littleEndian: false);
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      return _decodeTable(bytes, cp1251High);
    }
  }

  /// Декодирует UTF-8 с необязательным BOM.
  static String decodeUtf8(List<int> bytes) => _decodeUtf8(bytes);

  /// Декодирует UTF-16. При `littleEndian == null` порядок байтов берётся из
  /// BOM, а при его отсутствии — big-endian (RFC 2781).
  static String decodeUtf16(List<int> bytes, {bool? littleEndian}) {
    var start = 0;
    var le = littleEndian;
    if (bytes.length >= 2) {
      if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
        le = true;
        start = 2;
      } else if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
        le = false;
        start = 2;
      }
    }
    final isLe = le ?? false;
    final units = <int>[];
    for (var i = start; i + 1 < bytes.length; i += 2) {
      final lo = bytes[i] & 0xFF;
      final hi = bytes[i + 1] & 0xFF;
      units.add(isLe ? lo | (hi << 8) : (lo << 8) | hi);
    }
    return String.fromCharCodes(units);
  }

  /// Декодирует windows-1251.
  static String decodeCp1251(List<int> bytes) =>
      _decodeTable(bytes, cp1251High);

  static String _decodeUtf8(List<int> bytes) {
    var start = 0;
    if (_hasUtf8Bom(bytes)) start = 3;
    final data = start == 0 ? bytes : bytes.sublist(start);
    final text = utf8.decode(data, allowMalformed: true);
    if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
      return text.substring(1);
    }
    return text;
  }

  static String _decodeAscii(List<int> bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      final value = b & 0xFF;
      buffer.writeCharCode(value < 0x80 ? value : 0xFFFD);
    }
    return buffer.toString();
  }

  static String _decodeTable(List<int> bytes, List<int> high) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      final value = b & 0xFF;
      if (value < 0x80) {
        buffer.writeCharCode(value);
      } else {
        buffer.writeCharCode(high[value - 0x80]);
      }
    }
    return buffer.toString();
  }

  static bool _hasUtf8Bom(List<int> bytes) =>
      bytes.length >= 3 &&
      (bytes[0] & 0xFF) == 0xEF &&
      (bytes[1] & 0xFF) == 0xBB &&
      (bytes[2] & 0xFF) == 0xBF;

  static bool _hasUtf16LeBom(List<int> bytes) =>
      bytes.length >= 2 &&
      (bytes[0] & 0xFF) == 0xFF &&
      (bytes[1] & 0xFF) == 0xFE;

  static bool _hasUtf16BeBom(List<int> bytes) =>
      bytes.length >= 2 &&
      (bytes[0] & 0xFF) == 0xFE &&
      (bytes[1] & 0xFF) == 0xFF;

  /// Кодирует строку в UTF-16LE (для тестов/синтетических MSG).
  static Uint8List encodeUtf16Le(String value, {bool withBom = false}) {
    final units = value.codeUnits;
    final offset = withBom ? 2 : 0;
    final out = Uint8List(offset + units.length * 2);
    if (withBom) {
      out[0] = 0xFF;
      out[1] = 0xFE;
    }
    for (var i = 0; i < units.length; i++) {
      out[offset + i * 2] = units[i] & 0xFF;
      out[offset + i * 2 + 1] = (units[i] >> 8) & 0xFF;
    }
    return out;
  }
}
