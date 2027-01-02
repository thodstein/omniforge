import 'dart:convert';
import 'dart:typed_data';

/// Элемент ASN.1 DER (тег + длина + значение).
///
/// Используется для построения и разбора структур CMS SignedData, RFC 3161
/// TimeStampReq/TimeStampResp и PKCS#12 без зависимостей от внешних
/// ASN.1-библиотек, чтобы сохранять строгий контроль над кодировкой.
class DerElement {
  DerElement({
    required this.tag,
    required this.bytes,
    required this.value,
    required this.offset,
  });

  /// Первый байт тега (однобайтовые теги; в используемых структурах
  /// многобайтовые теги не встречаются).
  final int tag;

  /// Полная DER-кодировка элемента (тег, длина, значение).
  final Uint8List bytes;

  /// Содержимое элемента (без тега и длины).
  final Uint8List value;

  /// Смещение начала элемента в исходном буфере.
  final int offset;

  /// Смещение сразу после элемента.
  int get end => offset + bytes.length;

  /// Примитивный OCTET STRING или составной (BER) OCTET STRING.
  Uint8List octetStringValue() {
    if (tag == 0x04) return value;
    if (tag == 0x24) {
      final builder = BytesBuilder(copy: false);
      for (final child in children()) {
        builder.add(child.octetStringValue());
      }
      return builder.takeBytes();
    }
    throw const FormatException('Ожидался OCTET STRING.');
  }

  /// Дочерние элементы составного (constructed) значения.
  List<DerElement> children() {
    final result = <DerElement>[];
    var pos = 0;
    while (pos < value.length) {
      final element = Der.parse(value, pos);
      result.add(element);
      pos = element.end;
    }
    return result;
  }
}

/// Утилиты DER-кодирования и декодирования.
abstract final class Der {
  static const int tagBoolean = 0x01;
  static const int tagInteger = 0x02;
  static const int tagBitString = 0x03;
  static const int tagOctetString = 0x04;
  static const int tagNull = 0x05;
  static const int tagObjectIdentifier = 0x06;
  static const int tagUtf8String = 0x0C;
  static const int tagPrintableString = 0x13;
  static const int tagIa5String = 0x16;
  static const int tagUtcTime = 0x17;
  static const int tagGeneralizedTime = 0x18;
  static const int tagSequence = 0x30;
  static const int tagSet = 0x31;

  /// Разбирает один элемент DER, начиная со смещения [offset].
  ///
  /// Бросает [FormatException] при усечении или некорректной длине.
  static DerElement parse(Uint8List data, [int offset = 0]) {
    if (offset < 0 || offset >= data.length) {
      throw const FormatException('ASN.1: пустые данные или выход за границы.');
    }
    final start = offset;
    final tag = data[offset++];
    if ((tag & 0x1F) == 0x1F) {
      throw const FormatException(
        'ASN.1: многобайтовые теги не поддерживаются.',
      );
    }
    if (offset >= data.length) {
      throw const FormatException('ASN.1: отсутствует длина элемента.');
    }
    final lengthByte = data[offset++];
    int length;
    if ((lengthByte & 0x80) == 0) {
      length = lengthByte;
    } else {
      final count = lengthByte & 0x7F;
      if (count == 0) {
        throw const FormatException(
          'ASN.1: неопределённая длина (BER) не поддерживается.',
        );
      }
      if (count > 4) {
        throw const FormatException('ASN.1: слишком длинное поле длины.');
      }
      if (offset + count > data.length) {
        throw const FormatException('ASN.1: усечённое поле длины.');
      }
      var parsed = 0;
      for (var i = 0; i < count; i++) {
        parsed = (parsed << 8) | data[offset++];
      }
      if (parsed < 0) {
        throw const FormatException('ASN.1: отрицательная длина.');
      }
      length = parsed;
    }
    if (length < 0 || offset + length > data.length) {
      throw const FormatException(
        'ASN.1: значение элемента выходит за границы.',
      );
    }
    final value = Uint8List.sublistView(data, offset, offset + length);
    final bytes = Uint8List.sublistView(data, start, offset + length);
    return DerElement(tag: tag, bytes: bytes, value: value, offset: start);
  }

  /// Разбирает все дочерние элементы последовательности/множества.
  static List<DerElement> parseChildren(Uint8List content) {
    final result = <DerElement>[];
    var pos = 0;
    while (pos < content.length) {
      final element = parse(content, pos);
      result.add(element);
      pos = element.end;
    }
    return result;
  }

  /// Кодирует TLV с указанным тегом и содержимым.
  static Uint8List encodeTlv(int tag, List<int> content) {
    final length = content.length;
    final builder = BytesBuilder(copy: false);
    builder.addByte(tag);
    if (length < 0x80) {
      builder.addByte(length);
    } else if (length <= 0xFF) {
      builder.addByte(0x81);
      builder.addByte(length);
    } else if (length <= 0xFFFF) {
      builder.addByte(0x82);
      builder.addByte((length >> 8) & 0xFF);
      builder.addByte(length & 0xFF);
    } else if (length <= 0xFFFFFF) {
      builder.addByte(0x83);
      builder.addByte((length >> 16) & 0xFF);
      builder.addByte((length >> 8) & 0xFF);
      builder.addByte(length & 0xFF);
    } else {
      builder.addByte(0x84);
      builder.addByte((length >> 24) & 0xFF);
      builder.addByte((length >> 16) & 0xFF);
      builder.addByte((length >> 8) & 0xFF);
      builder.addByte(length & 0xFF);
    }
    builder.add(content);
    return builder.takeBytes();
  }

  static Uint8List sequence(List<List<int>> parts) =>
      encodeTlv(tagSequence, _concat(parts));

  /// SET (по умолчанию сортирует элементы по DER-байтам, как требует DER).
  static Uint8List setOf(List<List<int>> parts, {bool sort = true}) {
    final items = <Uint8List>[
      for (final part in parts) Uint8List.fromList(part),
    ];
    if (sort) {
      items.sort(compareBytes);
    }
    final builder = BytesBuilder(copy: false);
    for (final item in items) {
      builder.add(item);
    }
    return encodeTlv(tagSet, builder.takeBytes());
  }

  static Uint8List integer(BigInt value) {
    if (value.isNegative) {
      throw ArgumentError.value(
        value,
        'value',
        'Отрицательные INTEGER не нужны.',
      );
    }
    var bytes = <int>[];
    if (value == BigInt.zero) {
      bytes.add(0);
    } else {
      var current = value;
      while (current > BigInt.zero) {
        bytes.add((current & BigInt.from(0xFF)).toInt());
        current = current >> 8;
      }
      bytes = bytes.reversed.toList();
      if ((bytes.first & 0x80) != 0) {
        bytes.insert(0, 0);
      }
    }
    return encodeTlv(tagInteger, bytes);
  }

  static BigInt readInteger(Uint8List content) {
    if (content.isEmpty) {
      throw const FormatException('ASN.1: пустой INTEGER.');
    }
    var value = BigInt.zero;
    for (final byte in content) {
      value = (value << 8) | BigInt.from(byte);
    }
    if ((content.first & 0x80) != 0) {
      value -= BigInt.one << (content.length * 8);
    }
    return value;
  }

  static Uint8List oid(String dotted) {
    final parts = dotted
        .split('.')
        .map((part) => int.tryParse(part.trim()))
        .toList(growable: false);
    if (parts.length < 2 || parts.any((part) => part == null || part < 0)) {
      throw FormatException('Некорректный OID: $dotted');
    }
    final first = parts[0]!;
    final second = parts[1]!;
    if (first > 2 || (first < 2 && second > 39)) {
      throw FormatException('Некорректный OID: $dotted');
    }
    final bytes = <int>[];
    _writeBase128(bytes, first * 40 + second);
    for (var i = 2; i < parts.length; i++) {
      _writeBase128(bytes, parts[i]!);
    }
    return encodeTlv(tagObjectIdentifier, bytes);
  }

  static String readOid(Uint8List content) {
    if (content.isEmpty) {
      throw const FormatException('ASN.1: пустой OBJECT IDENTIFIER.');
    }
    final values = <int>[];
    var current = 0;
    var complete = false;
    for (final byte in content) {
      current = (current << 7) | (byte & 0x7F);
      if ((byte & 0x80) == 0) {
        values.add(current);
        current = 0;
        complete = true;
      } else {
        complete = false;
      }
    }
    if (!complete || values.isEmpty) {
      throw const FormatException('ASN.1: некорректный OBJECT IDENTIFIER.');
    }
    final first = values.first;
    final result = <int>[];
    if (first < 40) {
      result
        ..add(0)
        ..add(first);
    } else if (first < 80) {
      result
        ..add(1)
        ..add(first - 40);
    } else {
      result
        ..add(2)
        ..add(first - 80);
    }
    for (var i = 1; i < values.length; i++) {
      result.add(values[i]);
    }
    return result.join('.');
  }

  static void _writeBase128(List<int> out, int value) {
    final chunks = <int>[value & 0x7F];
    var rest = value >> 7;
    while (rest > 0) {
      chunks.add(0x80 | (rest & 0x7F));
      rest >>= 7;
    }
    for (var i = chunks.length - 1; i >= 0; i--) {
      out.add(chunks[i]);
    }
  }

  static Uint8List octetString(List<int> bytes) =>
      encodeTlv(tagOctetString, bytes);

  static Uint8List nullValue() => Uint8List.fromList(<int>[tagNull, 0x00]);

  static Uint8List boolean(bool value) =>
      encodeTlv(tagBoolean, <int>[value ? 0xFF : 0x00]);

  static Uint8List bitString(Uint8List bytes, {int unusedBits = 0}) {
    if (unusedBits < 0 || unusedBits > 7 || (unusedBits > 0 && bytes.isEmpty)) {
      throw ArgumentError(
        'Некорректное число неиспользуемых битов: $unusedBits',
      );
    }
    return encodeTlv(tagBitString, <int>[unusedBits, ...bytes]);
  }

  static Uint8List utcTime(DateTime moment) {
    final t = moment.toUtc();
    final text =
        '${_twoDigits(t.year % 100)}${_twoDigits(t.month)}'
        '${_twoDigits(t.day)}${_twoDigits(t.hour)}'
        '${_twoDigits(t.minute)}${_twoDigits(t.second)}Z';
    return encodeTlv(tagUtcTime, ascii.encode(text));
  }

  static Uint8List generalizedTime(DateTime moment) {
    final t = moment.toUtc();
    final text =
        '${t.year.toString().padLeft(4, '0')}${_twoDigits(t.month)}'
        '${_twoDigits(t.day)}${_twoDigits(t.hour)}'
        '${_twoDigits(t.minute)}${_twoDigits(t.second)}Z';
    return encodeTlv(tagGeneralizedTime, ascii.encode(text));
  }

  /// Универсальное время: UTCTime до 2050 года, иначе GeneralizedTime.
  static Uint8List time(DateTime moment) =>
      moment.toUtc().year < 2050 ? utcTime(moment) : generalizedTime(moment);

  /// Явный контекстный тег `[number] EXPLICIT` (constructed).
  static Uint8List explicitContext(int number, List<int> content) =>
      encodeTlv(0xA0 | (number & 0x1F), content);

  /// Неявный контекстный тег `[number] IMPLICIT`.
  static Uint8List implicitContext(
    int number,
    List<int> content, {
    bool constructed = true,
  }) =>
      encodeTlv(0x80 | (constructed ? 0x20 : 0x00) | (number & 0x1F), content);

  static int compareBytes(List<int> a, List<int> b) {
    final minLength = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < minLength; i++) {
      final diff = a[i] - b[i];
      if (diff != 0) return diff;
    }
    return a.length - b.length;
  }

  static Uint8List _concat(List<List<int>> parts) {
    final builder = BytesBuilder(copy: false);
    for (final part in parts) {
      builder.add(part);
    }
    return builder.takeBytes();
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  /// Hex-строка в нижнем регистре.
  static String hex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write((byte & 0xFF).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// Декодирует hex-строку (пробелы игнорируются).
  static Uint8List fromHex(String value) {
    final cleaned = value.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.length.isOdd) {
      throw const FormatException('Hex-строка нечётной длины.');
    }
    final result = Uint8List(cleaned.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      final byte = int.tryParse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
      if (byte == null) {
        throw FormatException('Некорректный hex: $value');
      }
      result[i] = byte;
    }
    return result;
  }
}
