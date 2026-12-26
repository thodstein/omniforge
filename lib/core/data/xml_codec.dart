import 'package:xml/xml.dart' as xml;

import 'structured_exception.dart';

/// Типизированный XML-маппинг без потери типов JSON-подобной модели.
///
/// Схема (корневой элемент всегда `data`):
/// - скаляр (string/number/boolean/null) — `<name type="string|number|boolean|null">текст</name>`;
/// - массив — `<name type="array">` с дочерними `<item ...>`;
/// - объект — `<name type="object">` с дочерними элементами по ключам;
/// - ключ, не являющийся допустимым XML-именем (или конфликтующий после
///   санитизации), кодируется безопасным ASCII-именем с атрибутом
///   `name="исходный ключ"`; допустимые ASCII-имена `[A-Za-z_][A-Za-z0-9_.-]*`
///   пишутся как есть;
/// - `int` пишется без точки, `double` — с точкой/экспонентой (как в Dart),
///   поэтому тип числа восстанавливается однозначно (`5` → int, `5.0` →
///   double);
/// - `pretty: true` добавляет отступы 2 пробела и переводы строк только между
///   элементами контейнеров; текст скаляров не форматируется.
///
/// Декодер также понимает «простой» XML без `type`: листовой элемент → текст
/// (обрезка пробелов по краям), повторяющиеся дочерние элементы → список,
/// разные дочерние элементы → объект, атрибуты → ключи `@имя`, текст рядом с
/// атрибутами/дочерними → `#text`, CDATA включается в текст. Атрибут `type` со
/// значениями `string|number|boolean|null|object|array` зарезервирован за
/// типизированным форматом; при неизвестном значении он читается как обычный
/// атрибут `@type`.
abstract final class XmlCodec {
  static const String rootName = 'data';

  static const Set<String> _typeValues = <String>{
    'string',
    'number',
    'boolean',
    'null',
    'object',
    'array',
  };

  /// Кодирует каноническую модель в XML-строку (UTF-8-совместимый текст,
  /// объявление `<?xml version="1.0" encoding="UTF-8"?>`).
  static String encode(Object? data, {bool pretty = true}) {
    _validateValue(data);
    final buffer = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>');
    if (pretty) buffer.write('\n');
    _writeElement(
      tag: rootName,
      originalKey: null,
      value: data,
      buffer: buffer,
      pretty: pretty,
      indent: 0,
    );
    if (pretty) buffer.write('\n');
    return buffer.toString();
  }

  /// Разбирает XML (типизированный формат [encode] или простой XML) в
  /// каноническую модель.
  static Object? decode(String text) {
    if (text.trim().isEmpty) {
      throw const StructuredDataException('Пустой XML-документ.');
    }
    final xml.XmlDocument document;
    try {
      document = xml.XmlDocument.parse(text);
    } catch (error) {
      throw StructuredDataException(
        'Некорректный XML: не удалось разобрать документ.',
        cause: error,
      );
    }
    final xml.XmlElement root;
    try {
      root = document.rootElement;
    } catch (error) {
      throw StructuredDataException(
        'В XML-документе отсутствует корневой элемент.',
        cause: error,
      );
    }
    return _decodeElement(root);
  }

  static void _validateValue(Object? value) {
    if (value == null || value is bool || value is int) return;
    if (value is double) {
      if (!value.isFinite) {
        throw StructuredDataException('Число $value нельзя представить в XML.');
      }
      return;
    }
    if (value is String) {
      _validateXmlChars(value);
      return;
    }
    if (value is List) {
      for (final item in value) {
        _validateValue(item);
      }
      return;
    }
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is! String) {
          throw StructuredDataException(
            'Ключи XML-объекта должны быть строками, '
            'получено: ${key.runtimeType}.',
          );
        }
        _validateXmlChars(key);
        _validateValue(entry.value);
      }
      return;
    }
    throw StructuredDataException(
      'Неподдерживаемый тип значения для XML: ${value.runtimeType}.',
    );
  }

  static void _validateXmlChars(String value) {
    for (final rune in value.runes) {
      final valid =
          rune == 0x9 ||
          rune == 0xA ||
          rune == 0xD ||
          (rune >= 0x20 && rune <= 0xD7FF) ||
          (rune >= 0xE000 && rune <= 0xFFFD) ||
          (rune >= 0x10000 && rune <= 0x10FFFF);
      if (!valid) {
        throw StructuredDataException(
          'Символ U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')} '
          'недопустим в XML 1.0.',
        );
      }
    }
  }

  static final RegExp _validXmlName = RegExp(r'^[A-Za-z_][A-Za-z0-9_.-]*$');

  static bool _isValidXmlName(String value) {
    return _validXmlName.hasMatch(value);
  }

  static String _sanitizeXmlName(String key) {
    final buffer = StringBuffer();
    for (final rune in key.runes) {
      final isAlpha =
          (rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A);
      final isDigit = rune >= 0x30 && rune <= 0x39;
      if (isAlpha || isDigit || rune == 0x5F || rune == 0x2E || rune == 0x2D) {
        buffer.writeCharCode(rune);
      } else {
        buffer.write('_');
      }
    }
    var name = buffer.toString();
    if (name.isEmpty) name = '_';
    final first = name.codeUnitAt(0);
    final firstIsAlpha =
        (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A);
    if (!firstIsAlpha && first != 0x5F) {
      name = '_$name';
    }
    if (!_isValidXmlName(name)) {
      // На случай экзотических первых символов после санитизации.
      name = '_${name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_')}';
    }
    return name;
  }

  static void _writeElement({
    required String tag,
    required String? originalKey,
    required Object? value,
    required StringBuffer buffer,
    required bool pretty,
    required int indent,
  }) {
    final pad = pretty ? ' ' * indent : '';
    final nameAttr = originalKey != null && originalKey != tag
        ? ' name="${_escapeAttribute(originalKey)}"'
        : '';
    if (value == null) {
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="null"/>');
      return;
    }
    if (value is bool) {
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="boolean">')
        ..write(value ? 'true' : 'false')
        ..write('</$tag>');
      return;
    }
    if (value is int) {
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="number">')
        ..write(value)
        ..write('</$tag>');
      return;
    }
    if (value is double) {
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="number">')
        ..write(value)
        ..write('</$tag>');
      return;
    }
    if (value is String) {
      if (value.isEmpty) {
        buffer
          ..write(pad)
          ..write('<$tag$nameAttr type="string"/>');
        return;
      }
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="string">')
        ..write(_escapeText(value))
        ..write('</$tag>');
      return;
    }
    if (value is List) {
      if (value.isEmpty) {
        buffer
          ..write(pad)
          ..write('<$tag$nameAttr type="array"/>');
        return;
      }
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="array">');
      if (pretty) buffer.write('\n');
      for (final item in value) {
        _writeElement(
          tag: 'item',
          originalKey: null,
          value: item,
          buffer: buffer,
          pretty: pretty,
          indent: indent + 2,
        );
        if (pretty) buffer.write('\n');
      }
      buffer
        ..write(pretty ? ' ' * indent : '')
        ..write('</$tag>');
      return;
    }
    if (value is Map) {
      final map = value.cast<String, Object?>();
      if (map.isEmpty) {
        buffer
          ..write(pad)
          ..write('<$tag$nameAttr type="object"/>');
        return;
      }
      buffer
        ..write(pad)
        ..write('<$tag$nameAttr type="object">');
      if (pretty) buffer.write('\n');
      final usedNames = <String>{};
      for (final entry in map.entries) {
        final key = entry.key;
        String childTag;
        String? childOriginalKey;
        if (_isValidXmlName(key) && !usedNames.contains(key)) {
          childTag = key;
          childOriginalKey = null;
        } else {
          final base = _isValidXmlName(key) ? key : _sanitizeXmlName(key);
          var candidate = base;
          var suffix = 2;
          while (usedNames.contains(candidate) || candidate == key) {
            candidate = '${base}_$suffix';
            suffix++;
          }
          childTag = candidate;
          childOriginalKey = key;
        }
        usedNames.add(childTag);
        _writeElement(
          tag: childTag,
          originalKey: childOriginalKey,
          value: entry.value,
          buffer: buffer,
          pretty: pretty,
          indent: indent + 2,
        );
        if (pretty) buffer.write('\n');
      }
      buffer
        ..write(pretty ? ' ' * indent : '')
        ..write('</$tag>');
      return;
    }
    throw StructuredDataException(
      'Неподдерживаемый тип значения для XML: ${value.runtimeType}.',
    );
  }

  static String _escapeText(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      switch (rune) {
        case 0x26:
          buffer.write('&amp;');
        case 0x3C:
          buffer.write('&lt;');
        case 0x3E:
          buffer.write('&gt;');
        case 0x0D:
          buffer.write('&#13;');
        default:
          buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static String _escapeAttribute(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      switch (rune) {
        case 0x26:
          buffer.write('&amp;');
        case 0x3C:
          buffer.write('&lt;');
        case 0x3E:
          buffer.write('&gt;');
        case 0x22:
          buffer.write('&quot;');
        case 0x27:
          buffer.write('&apos;');
        case 0x0A:
          buffer.write('&#10;');
        case 0x0D:
          buffer.write('&#13;');
        case 0x09:
          buffer.write('&#9;');
        default:
          buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static Object? _decodeElement(xml.XmlElement element) {
    final attributes = <String, String>{};
    for (final attribute in element.attributes) {
      attributes[attribute.name.qualified] = attribute.value;
    }
    final rawType = attributes['type'];
    final typed = rawType != null && _typeValues.contains(rawType);

    if (typed) {
      final text = _collectText(element);
      switch (rawType) {
        case 'null':
          return null;
        case 'boolean':
          final value = text.trim();
          if (value == 'true') return true;
          if (value == 'false') return false;
          throw StructuredDataException(
            'Некорректное логическое значение «${text.trim()}» '
            'в XML-элементе <${element.name.local}>.',
          );
        case 'number':
          return _parseTypedNumber(text.trim(), element.name.local);
        case 'string':
          return text;
        case 'object':
          final result = <String, Object?>{};
          final grouped = _groupChildren(element);
          for (final entry in grouped.entries) {
            result[entry.key] = entry.value.length == 1
                ? entry.value.first
                : entry.value;
          }
          return result;
        case 'array':
          final result = <Object?>[];
          for (final child in element.childElements) {
            result.add(_decodeElement(child));
          }
          return result;
      }
      throw StructuredDataException('Неизвестный тип XML-элемента «$rawType».');
    }

    final childElements = element.childElements.toList(growable: false);
    final text = _collectText(element);
    final hasAttrs = attributes.isNotEmpty;
    final trimmedText = text.trim();

    if (childElements.isEmpty) {
      if (hasAttrs) {
        final result = <String, Object?>{};
        for (final entry in attributes.entries) {
          result['@${entry.key}'] = entry.value;
        }
        if (trimmedText.isNotEmpty) {
          result['#text'] = trimmedText;
        }
        return result;
      }
      return trimmedText;
    }

    final attrsResult = <String, Object?>{};
    for (final entry in attributes.entries) {
      attrsResult['@${entry.key}'] = entry.value;
    }
    if (hasAttrs || trimmedText.isNotEmpty) {
      if (trimmedText.isNotEmpty) {
        attrsResult['#text'] = trimmedText;
      }
      final grouped = _groupChildren(element);
      for (final entry in grouped.entries) {
        attrsResult[entry.key] = entry.value.length == 1
            ? entry.value.first
            : entry.value;
      }
      return attrsResult;
    }

    // Без атрибутов и примешанного текста.
    final effectiveNames = <String>[];
    for (final child in childElements) {
      effectiveNames.add(_effectiveChildName(child));
    }
    final allSame =
        childElements.length > 1 && effectiveNames.toSet().length == 1;
    if (allSame) {
      return childElements.map(_decodeElement).toList(growable: false);
    }
    final grouped = _groupChildren(element);
    final result = <String, Object?>{};
    for (final entry in grouped.entries) {
      result[entry.key] = entry.value.length == 1
          ? entry.value.first
          : entry.value;
    }
    return result;
  }

  static Map<String, List<Object?>> _groupChildren(xml.XmlElement parent) {
    final grouped = <String, List<Object?>>{};
    for (final child in parent.childElements) {
      final key = _effectiveChildName(child);
      grouped.putIfAbsent(key, () => <Object?>[]).add(_decodeElement(child));
    }
    return grouped;
  }

  static String _effectiveChildName(xml.XmlElement child) {
    String? rawType;
    String? nameOverride;
    for (final attribute in child.attributes) {
      final key = attribute.name.qualified;
      if (key == 'type') rawType = attribute.value;
      if (key == 'name') nameOverride = attribute.value;
    }
    if (rawType != null &&
        _typeValues.contains(rawType) &&
        nameOverride != null) {
      return nameOverride;
    }
    return child.name.local;
  }

  static String _collectText(xml.XmlElement element) {
    final buffer = StringBuffer();
    for (final node in element.children) {
      if (node is xml.XmlText) {
        buffer.write(node.value);
      } else if (node is xml.XmlCDATA) {
        buffer.write(node.value);
      }
    }
    return buffer.toString();
  }

  static final RegExp _intPattern = RegExp(r'^[+-]?\d+$');

  static Object? _parseTypedNumber(String text, String elementName) {
    if (text.isEmpty) {
      throw StructuredDataException(
        'Пустое числовое значение в XML-элементе <$elementName>.',
      );
    }
    if (_intPattern.hasMatch(text)) {
      final parsedInt = int.tryParse(text);
      if (parsedInt != null) return parsedInt;
    }
    final parsedDouble = double.tryParse(text);
    if (parsedDouble != null && parsedDouble.isFinite) {
      return parsedDouble;
    }
    throw StructuredDataException(
      'Некорректное число «$text» в XML-элементе <$elementName>.',
    );
  }
}
