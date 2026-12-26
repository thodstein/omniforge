import 'structured_exception.dart';

/// Собственный парсер/сериализатор YAML (подмножество, достаточное для
/// JSON-подобных данных, 100% на Dart, без внешних пакетов).
///
/// Поддерживается:
/// - документ с необязательным маркером `---` (один документ; `...` завершает
///   документ);
/// - блочные отображения (`ключ: значение`) и последовательности (`- элемент`)
///   с вложенными отступами (пробелы; табуляция в отступе — ошибка);
/// - flow-коллекции `{}`/`[]` (в т.ч. перенос по строкам);
/// - скаляры: plain, `'...'` (удвоение `''`), `"..."` (escape-последовательности
///   `\\n`, `\\r`, `\\t`, `\\"`, `\\\\`, `\\xXX`, `\\uXXXX`, `\\UXXXXXXXX` и др.),
///   числа int/double (знак, десятичная точка, экспонента), `true`/`false`,
///   `null`/`~`, пустое значение → `null`;
/// - комментарии `#` (вне кавычек, только в начале строки или после пробела);
/// - многострочные скаляры `|` и `>` с базовым chomping (`-`, `+`).
///
/// Не поддерживается (осознанно, с понятной ошибкой
/// [StructuredDataException]): якоря `&`, алиасы `*`, теги `!`, несколько
/// документов в одном файле, сложные ключи (`? ...`), табуляция в отступах.
/// Ключи отображений в канонической модели всегда `String` (числовые/иные
/// скалярные ключи сохраняются как текст); порядок ключей сохраняется.
abstract final class YamlCodec {
  /// Разбирает YAML-текст в каноническую модель (`null`, `bool`, `int`,
  /// `double`, `String`, `List<Object?>`, `Map<String, Object?>`).
  static Object? decode(String text) {
    final parser = _YamlParser(text);
    return parser.parse();
  }

  /// Сериализует каноническую модель в YAML. При `pretty: true` — блочный
  /// стиль с отступами 2 пробела; при `pretty: false` — flow-стиль.
  static String encode(Object? data, {bool pretty = true}) {
    _validateYamlValue(data);
    if (!pretty) {
      final buffer = StringBuffer();
      _writeFlow(data, buffer);
      buffer.write('\n');
      return buffer.toString();
    }
    final buffer = StringBuffer();
    _writeBlockRoot(data, buffer);
    final result = buffer.toString();
    return result.endsWith('\n') ? result : '$result\n';
  }

  static void _validateYamlValue(Object? value) {
    if (value == null || value is bool || value is int || value is String) {
      return;
    }
    if (value is double) {
      if (!value.isFinite) {
        throw StructuredDataException(
          'Число $value нельзя представить в YAML.',
        );
      }
      return;
    }
    if (value is List) {
      for (final item in value) {
        _validateYamlValue(item);
      }
      return;
    }
    if (value is Map) {
      for (final entry in value.entries) {
        if (entry.key is! String) {
          throw StructuredDataException(
            'Ключи YAML-отображения должны быть строками, '
            'получено: ${entry.key.runtimeType}.',
          );
        }
        _validateYamlValue(entry.value);
      }
      return;
    }
    throw StructuredDataException(
      'Неподдерживаемый тип значения для YAML: ${value.runtimeType}.',
    );
  }

  static void _writeBlockRoot(Object? data, StringBuffer buffer) {
    if (data is Map) {
      if (data.isEmpty) {
        buffer.write('{}\n');
      } else {
        _writeBlockMap(data.cast<String, Object?>(), 0, buffer);
      }
    } else if (data is List) {
      if (data.isEmpty) {
        buffer.write('[]\n');
      } else {
        _writeBlockList(data, 0, buffer);
      }
    } else {
      buffer
        ..write(_scalarInline(data))
        ..write('\n');
    }
  }

  static void _writeBlockMap(
    Map<String, Object?> map,
    int indent,
    StringBuffer buffer,
  ) {
    final pad = ' ' * indent;
    for (final entry in map.entries) {
      final value = entry.value;
      buffer
        ..write(pad)
        ..write(_keyToken(entry.key))
        ..write(':');
      if (value is Map && value.isNotEmpty) {
        buffer.write('\n');
        _writeBlockMap(value.cast<String, Object?>(), indent + 2, buffer);
      } else if (value is List && value.isNotEmpty) {
        buffer.write('\n');
        _writeBlockList(value, indent + 2, buffer);
      } else if (value is Map) {
        buffer.write(' {}\n');
      } else if (value is List) {
        buffer.write(' []\n');
      } else {
        buffer
          ..write(' ')
          ..write(_scalarInline(value))
          ..write('\n');
      }
    }
  }

  static void _writeBlockList(
    List<Object?> list,
    int indent,
    StringBuffer buffer,
  ) {
    final pad = ' ' * indent;
    for (final item in list) {
      if (item is Map && item.isNotEmpty) {
        buffer
          ..write(pad)
          ..write('-\n');
        _writeBlockMap(item.cast<String, Object?>(), indent + 2, buffer);
      } else if (item is List && item.isNotEmpty) {
        buffer
          ..write(pad)
          ..write('-\n');
        _writeBlockList(item, indent + 2, buffer);
      } else if (item is Map) {
        buffer
          ..write(pad)
          ..write('- {}\n');
      } else if (item is List) {
        buffer
          ..write(pad)
          ..write('- []\n');
      } else {
        buffer
          ..write(pad)
          ..write('- ')
          ..write(_scalarInline(item))
          ..write('\n');
      }
    }
  }

  static String _scalarInline(Object? value) {
    if (value == null) return 'null';
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return value.toString();
    if (value is double) return value.toString();
    if (value is String) return _stringToken(value);
    throw StructuredDataException(
      'Неподдерживаемый тип скаляра YAML: ${value.runtimeType}.',
    );
  }

  static String _keyToken(String key) {
    if (_isPlainSafe(key) && key.isNotEmpty) return key;
    return _quoteDouble(key);
  }

  static String _stringToken(String value) {
    if (_isPlainSafe(value)) return value;
    return _quoteDouble(value);
  }

  static const Set<String> _reservedWords = <String>{
    'null',
    '~',
    'true',
    'false',
    'yes',
    'no',
    'on',
    'off',
    'y',
    'n',
    '.nan',
    '.inf',
    '+.inf',
    '-.inf',
  };

  static final RegExp _intScalarPattern = RegExp(r'^[+-]?\d+$');
  static final RegExp _doubleScalarPattern = RegExp(
    r'^[+-]?(?:(?:\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?|\d+[eE][+-]?\d+)$',
  );

  static bool _looksLikeTypedScalar(String value) {
    if (value.isEmpty) return true;
    if (_reservedWords.contains(value.toLowerCase())) return true;
    if (_intScalarPattern.hasMatch(value)) return true;
    if (_doubleScalarPattern.hasMatch(value)) return true;
    return false;
  }

  static bool _isPlainSafe(String value) {
    if (value.isEmpty) return false;
    if (value.trim() != value) return false;
    if (_looksLikeTypedScalar(value)) return false;
    const indicators = '-?:,[]{}#&*!|>\'"%@`';
    if (indicators.contains(value[0])) return false;
    if (value.endsWith(':')) return false;
    if (value.contains(': ') || value.contains(' #')) return false;
    if (value.contains('\t') || value.contains('\n') || value.contains('\r')) {
      return false;
    }
    for (final rune in value.runes) {
      if (rune < 0x20 || rune == 0x7F) return false;
      if (rune >= 0xD800 && rune <= 0xDFFF) return false;
    }
    for (final rune in value.runes) {
      final ch = String.fromCharCode(rune);
      if (',[]{}&*!|>\'"%@`#'.contains(ch) || ch == '\\') return false;
    }
    return true;
  }

  static String _quoteDouble(String value) {
    final buffer = StringBuffer('"');
    for (final rune in value.runes) {
      switch (rune) {
        case 0x22:
          buffer.write(r'\"');
        case 0x5C:
          buffer.write(r'\\');
        case 0x0A:
          buffer.write(r'\n');
        case 0x0D:
          buffer.write(r'\r');
        case 0x09:
          buffer.write(r'\t');
        case 0x00:
          buffer.write(r'\0');
        default:
          if (rune < 0x20 || rune == 0x7F) {
            buffer
              ..write(r'\x')
              ..write(rune.toRadixString(16).toUpperCase().padLeft(2, '0'));
          } else {
            buffer.writeCharCode(rune);
          }
      }
    }
    buffer.write('"');
    return buffer.toString();
  }

  static void _writeFlow(Object? value, StringBuffer buffer) {
    if (value is Map) {
      buffer.write('{');
      var first = true;
      for (final entry in value.entries) {
        if (!first) buffer.write(', ');
        first = false;
        buffer
          ..write(_quoteDouble(entry.key as String))
          ..write(': ');
        _writeFlow(entry.value, buffer);
      }
      buffer.write('}');
    } else if (value is List) {
      buffer.write('[');
      for (var i = 0; i < value.length; i++) {
        if (i > 0) buffer.write(', ');
        _writeFlow(value[i], buffer);
      }
      buffer.write(']');
    } else if (value is String) {
      buffer.write(_quoteDouble(value));
    } else if (value == null) {
      buffer.write('null');
    } else if (value is bool) {
      buffer.write(value ? 'true' : 'false');
    } else if (value is num) {
      buffer.write(value.toString());
    } else {
      throw StructuredDataException(
        'Неподдерживаемый тип для flow-значения YAML: ${value.runtimeType}.',
      );
    }
  }
}

class _RawLine {
  const _RawLine(this.raw, this.number);

  final String raw;
  final int number;
}

class _LogicalLine {
  const _LogicalLine({
    required this.rawIndex,
    required this.number,
    required this.indent,
    required this.content,
  });

  final int rawIndex;
  final int number;
  final int indent;
  final String content;
}

class _YamlParser {
  _YamlParser(String source) {
    var text = source;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final rawLines = text.split('\n');
    _lines = List<_RawLine>.generate(
      rawLines.length,
      (i) => _RawLine(rawLines[i], i + 1),
      growable: true,
    );
    _trimDocumentEnd();
  }

  late final List<_RawLine> _lines;
  int _index = 0;

  void _trimDocumentEnd() {
    var found = -1;
    for (var i = 0; i < _lines.length; i++) {
      final raw = _lines[i].raw;
      if (_isDocEndLine(raw)) {
        // Маркер конца документа допускается только без отступа.
        if (raw.startsWith('...')) {
          found = i;
          break;
        }
      }
    }
    if (found >= 0) {
      _lines.removeRange(found, _lines.length);
    }
  }

  bool _isDocEndLine(String raw) {
    if (!raw.startsWith('...')) return false;
    if (raw.length == 3) return true;
    final next = raw.codeUnitAt(3);
    if (next == 0x20 || next == 0x09) {
      final rest = _stripComment(raw.substring(3)).trim();
      return rest.isEmpty;
    }
    return false;
  }

  bool _isDocStartLine(String content) {
    if (content == '---') return true;
    if (!content.startsWith('---')) return false;
    if (content.length == 3) return true;
    final next = content.codeUnitAt(3);
    return next == 0x20 || next == 0x09;
  }

  Object? parse() {
    var first = _peek();
    if (first == null) return null;
    if (first.indent == 0 && _isDocStartLine(first.content)) {
      final rest = first.content.substring(3).trim();
      _index = first.rawIndex + 1;
      if (rest.isNotEmpty) {
        final value = _parseInlineText(rest, first.number);
        final leftover = _peek();
        if (leftover != null) {
          throw StructuredDataException(
            'Лишний текст YAML после документа (строка ${leftover.number}).',
          );
        }
        return value;
      }
      first = _peek();
      if (first == null) return null;
    }
    final value = _parseNode(first.indent);
    final leftover = _peek();
    if (leftover != null) {
      throw StructuredDataException(
        'Лишний текст YAML (строка ${leftover.number}): '
        '«${leftover.content}».',
      );
    }
    return value;
  }

  _LogicalLine? _peek() {
    var i = _index;
    while (i < _lines.length) {
      final raw = _lines[i].raw;
      if (raw.trim().isEmpty) {
        i++;
        continue;
      }
      final strippedLeft = raw.trimLeft();
      if (strippedLeft.startsWith('#')) {
        i++;
        continue;
      }
      var indent = 0;
      while (indent < raw.length && raw.codeUnitAt(indent) == 0x20) {
        indent++;
      }
      if (indent < raw.length && raw.codeUnitAt(indent) == 0x09) {
        throw StructuredDataException(
          'Табуляция в отступе YAML недопустима (строка ${i + 1}).',
        );
      }
      final content = _stripComment(raw.substring(indent)).trimRight();
      if (content.isEmpty) {
        i++;
        continue;
      }
      return _LogicalLine(
        rawIndex: i,
        number: i + 1,
        indent: indent,
        content: content,
      );
    }
    return null;
  }

  Object? _parseNode(int indent) {
    final line = _peek();
    if (line == null) return null;
    if (line.indent < indent) return null;
    if (line.indent > indent) {
      throw StructuredDataException(
        'Неожиданный отступ ${line.indent} (ожидался $indent) '
        'в строке ${line.number}.',
      );
    }
    final content = line.content;
    if (indent == 0 && _isDocStartLine(content)) {
      throw const StructuredDataException(
        'Несколько документов YAML в одном файле не поддерживаются.',
      );
    }
    if (_isSequenceIndicator(content)) {
      return _parseBlockSequence(indent);
    }
    if (_findMappingColon(content) >= 0) {
      return _parseBlockMapping(indent);
    }
    _index = line.rawIndex + 1;
    return _parseInlineLine(line, content, parentIndent: indent);
  }

  Object? _parseBlockMapping(int indent) {
    final map = <String, Object?>{};
    while (true) {
      final line = _peek();
      if (line == null) break;
      if (line.indent < indent) break;
      if (line.indent > indent) {
        throw StructuredDataException(
          'Неожиданный отступ ${line.indent} в отображении YAML '
          '(строка ${line.number}).',
        );
      }
      final content = line.content;
      if (indent == 0 && _isDocStartLine(content)) {
        throw const StructuredDataException(
          'Несколько документов YAML в одном файле не поддерживаются.',
        );
      }
      final colon = _findMappingColon(content);
      if (colon < 0) {
        if (_isSequenceIndicator(content)) {
          throw StructuredDataException(
            'Неожиданный элемент последовательности внутри отображения '
            '(строка ${line.number}).',
          );
        }
        throw StructuredDataException(
          'Ожидалось «ключ: значение» в строке ${line.number}: «$content».',
        );
      }
      _index = line.rawIndex + 1;
      final rawKey = content.substring(0, colon).trim();
      if (rawKey.isEmpty) {
        throw StructuredDataException(
          'Пустой ключ отображения YAML (строка ${line.number}).',
        );
      }
      final key = _parseKey(rawKey, line.number);
      if (map.containsKey(key)) {
        throw StructuredDataException(
          'Дублирующийся ключ «$key» в строке ${line.number}.',
        );
      }
      final rest = content.substring(colon + 1).trim();
      Object? value;
      if (rest.isEmpty) {
        final next = _peek();
        if (next != null && next.indent > indent) {
          value = _parseNode(next.indent);
        } else if (next != null &&
            next.indent == indent &&
            _isSequenceIndicator(next.content)) {
          value = _parseBlockSequence(indent);
        } else {
          value = null;
        }
      } else if (rest.startsWith('|') || rest.startsWith('>')) {
        value = _parseBlockScalar(
          rest,
          parentIndent: indent,
          lineNumber: line.number,
        );
      } else if (_isSequenceIndicator(rest)) {
        throw StructuredDataException(
          'Элемент последовательности должен начинаться с новой строки '
          '(строка ${line.number}).',
        );
      } else {
        value = _parseInlineLine(line, rest, parentIndent: indent);
      }
      map[key] = value;
    }
    return map;
  }

  List<Object?> _parseBlockSequence(int indent) {
    final list = <Object?>[];
    while (true) {
      final line = _peek();
      if (line == null) break;
      if (line.indent < indent) break;
      if (line.indent > indent) {
        throw StructuredDataException(
          'Неожиданный отступ ${line.indent} в последовательности YAML '
          '(строка ${line.number}).',
        );
      }
      final content = line.content;
      if (!_isSequenceIndicator(content)) break;
      _index = line.rawIndex + 1;
      var offset = 1;
      while (offset < content.length &&
          (content.codeUnitAt(offset) == 0x20 ||
              content.codeUnitAt(offset) == 0x09)) {
        offset++;
      }
      final rest = content.substring(offset);
      if (rest.isEmpty) {
        final next = _peek();
        if (next != null && next.indent > indent) {
          list.add(_parseNode(next.indent));
        } else {
          list.add(null);
        }
        continue;
      }
      if (rest.startsWith('|') || rest.startsWith('>')) {
        list.add(
          _parseBlockScalar(
            rest,
            parentIndent: indent,
            lineNumber: line.number,
          ),
        );
        continue;
      }
      final absoluteIndent = indent + offset;
      if (_isSequenceIndicator(rest) || _findMappingColon(rest) >= 0) {
        // Компактная запись: «- key: value» / «- - item». Превращаем остаток
        // строки в виртуальную строку с абсолютным отступом.
        _lines.insert(
          _index,
          _RawLine('${' ' * absoluteIndent}$rest', line.number),
        );
        list.add(_parseNode(absoluteIndent));
        continue;
      }
      list.add(_parseInlineLine(line, rest, parentIndent: indent));
    }
    return list;
  }

  String _parseKey(String rawKey, int lineNumber) {
    if (rawKey.startsWith('"') || rawKey.startsWith("'")) {
      final text = rawKey.trim();
      if (text.startsWith('"')) {
        final parsed = _readDoubleQuoted(text, 0, lineNumber);
        if (text.substring(parsed.next).trim().isNotEmpty) {
          throw StructuredDataException(
            'Лишние символы после ключа в строке $lineNumber.',
          );
        }
        return parsed.value;
      }
      final parsed = _readSingleQuoted(text, 0, lineNumber);
      if (text.substring(parsed.next).trim().isNotEmpty) {
        throw StructuredDataException(
          'Лишние символы после ключа в строке $lineNumber.',
        );
      }
      return parsed.value;
    }
    if (rawKey.startsWith('&') ||
        rawKey.startsWith('*') ||
        rawKey.startsWith('!')) {
      throw StructuredDataException(
        'Якоря, алиасы и теги YAML не поддерживаются (строка $lineNumber).',
      );
    }
    return rawKey;
  }

  Object? _parseInlineLine(
    _LogicalLine line,
    String text, {
    required int parentIndent,
  }) {
    final trimmed = text.trim();
    if (trimmed.startsWith('|') || trimmed.startsWith('>')) {
      return _parseBlockScalar(
        trimmed,
        parentIndent: parentIndent,
        lineNumber: line.number,
      );
    }
    return _parseInlineText(trimmed, line.number);
  }

  Object? _parseInlineText(String text, int lineNumber) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('"') || trimmed.startsWith("'")) {
      final parsed = trimmed.startsWith('"')
          ? _readDoubleQuoted(trimmed, 0, lineNumber)
          : _readSingleQuoted(trimmed, 0, lineNumber);
      if (trimmed.substring(parsed.next).trim().isNotEmpty) {
        throw StructuredDataException(
          'Лишние символы после строки YAML (строка $lineNumber).',
        );
      }
      return parsed.value;
    }
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      var combined = trimmed;
      var guard = 0;
      while (!_flowClosed(combined)) {
        if (_index >= _lines.length) {
          throw StructuredDataException(
            'Незакрытая flow-коллекция YAML (строка $lineNumber).',
          );
        }
        final nextRaw = _lines[_index].raw;
        _index++;
        final stripped = _stripComment(nextRaw.trimLeft());
        if (stripped.isEmpty) continue;
        combined = '$combined\n$stripped';
        guard++;
        if (guard > 100000) {
          throw StructuredDataException(
            'Слишком длинная flow-коллекция YAML (строка $lineNumber).',
          );
        }
      }
      return _FlowParser(combined, lineNumber).parse();
    }
    if (trimmed.startsWith('&') ||
        trimmed.startsWith('*') ||
        trimmed.startsWith('!')) {
      throw StructuredDataException(
        'Якоря, алиасы и теги YAML не поддерживаются (строка $lineNumber).',
      );
    }
    return _YamlParser._parsePlainScalar(trimmed);
  }

  static Object? _parsePlainScalar(String text) {
    final value = text.trim();
    if (value.isEmpty) return null;
    switch (value) {
      case '~':
      case 'null':
      case 'Null':
      case 'NULL':
        return null;
      case 'true':
      case 'True':
      case 'TRUE':
        return true;
      case 'false':
      case 'False':
      case 'FALSE':
        return false;
    }
    if (YamlCodec._intScalarPattern.hasMatch(value)) {
      final parsedInt = int.tryParse(value);
      if (parsedInt != null) return parsedInt;
      final parsedDouble = double.tryParse(value);
      if (parsedDouble != null && parsedDouble.isFinite) return parsedDouble;
      if (parsedDouble != null) {
        throw StructuredDataException(
          'Число $value вне допустимого диапазона.',
        );
      }
      return value;
    }
    if (YamlCodec._doubleScalarPattern.hasMatch(value)) {
      final parsedDouble = double.tryParse(value);
      if (parsedDouble != null && parsedDouble.isFinite) return parsedDouble;
      if (parsedDouble != null) {
        throw StructuredDataException(
          'Число $value вне допустимого диапазона.',
        );
      }
    }
    return value;
  }

  String _parseBlockScalar(
    String indicatorText, {
    required int parentIndent,
    required int lineNumber,
  }) {
    final indicator = indicatorText.trim();
    if (indicator.isEmpty) {
      throw StructuredDataException(
        'Некорректный индикатор блочной строки (строка $lineNumber).',
      );
    }
    final style = indicator[0];
    if (style != '|' && style != '>') {
      throw StructuredDataException(
        'Некорректный индикатор блочной строки «$indicator» '
        '(строка $lineNumber).',
      );
    }
    String? chomp;
    int? explicitIndent;
    for (var i = 1; i < indicator.length; i++) {
      final ch = indicator[i];
      if (ch == '+' || ch == '-') {
        if (chomp != null) {
          throw StructuredDataException(
            'Повторный chomping-индикатор в строке $lineNumber.',
          );
        }
        chomp = ch;
      } else if (ch.codeUnitAt(0) >= 0x31 && ch.codeUnitAt(0) <= 0x39) {
        if (explicitIndent != null) {
          throw StructuredDataException(
            'Повторный индикатор отступа в строке $lineNumber.',
          );
        }
        explicitIndent = ch.codeUnitAt(0) - 0x30;
      } else {
        throw StructuredDataException(
          'Некорректный индикатор блочной строки «$indicator» '
          '(строка $lineNumber).',
        );
      }
    }
    var contentIndent = explicitIndent == null
        ? null
        : parentIndent + explicitIndent;
    if (contentIndent == null) {
      for (var i = _index; i < _lines.length; i++) {
        final raw = _lines[i].raw;
        if (raw.trim().isEmpty) continue;
        var spaces = 0;
        while (spaces < raw.length && raw.codeUnitAt(spaces) == 0x20) {
          spaces++;
        }
        contentIndent = spaces > parentIndent ? spaces : parentIndent + 1;
        break;
      }
      contentIndent ??= parentIndent + 1;
    }

    final collected = <String>[];
    var i = _index;
    while (i < _lines.length) {
      final raw = _lines[i].raw;
      if (raw.trim().isEmpty) {
        collected.add('');
        i++;
        continue;
      }
      var spaces = 0;
      while (spaces < raw.length && raw.codeUnitAt(spaces) == 0x20) {
        spaces++;
      }
      if (spaces < contentIndent) break;
      if (spaces <= parentIndent) break;
      collected.add(raw.substring(contentIndent));
      i++;
    }
    _index = i;
    return _buildBlockScalar(style: style, chomp: chomp, lines: collected);
  }

  static String _buildBlockScalar({
    required String style,
    required String? chomp,
    required List<String> lines,
  }) {
    var end = lines.length;
    while (end > 0 && lines[end - 1].isEmpty) {
      end--;
    }
    final contentLines = lines.sublist(0, end);
    final trailingEmpty = lines.length - end;
    String core;
    if (style == '|') {
      core = contentLines.join('\n');
    } else {
      final buffer = StringBuffer();
      var i = 0;
      while (i < contentLines.length) {
        final line = contentLines[i];
        if (line.isEmpty) {
          var blanks = 0;
          while (i < contentLines.length && contentLines[i].isEmpty) {
            blanks++;
            i++;
          }
          buffer.write('\n' * blanks);
          continue;
        }
        final prev = i == 0 ? null : contentLines[i - 1];
        final currentMoreIndented =
            line.startsWith(' ') || line.startsWith('\t');
        if (prev != null && prev.isNotEmpty) {
          final prevMoreIndented =
              prev.startsWith(' ') || prev.startsWith('\t');
          if (!prevMoreIndented && !currentMoreIndented) {
            buffer.write(' ');
          } else {
            buffer.write('\n');
          }
        }
        buffer.write(line);
        i++;
      }
      core = buffer.toString();
    }
    if (chomp == '-') return core;
    if (chomp == '+') {
      if (core.isEmpty) {
        return '\n' * trailingEmpty;
      }
      return '$core\n${'\n' * trailingEmpty}';
    }
    if (core.isEmpty) return '';
    return '$core\n';
  }

  static String _stripComment(String content) {
    var single = false;
    var double = false;
    var i = 0;
    while (i < content.length) {
      final code = content.codeUnitAt(i);
      if (double) {
        if (code == 0x5C) {
          i += 2;
          continue;
        }
        if (code == 0x22) double = false;
      } else if (single) {
        if (code == 0x27) {
          if (i + 1 < content.length && content.codeUnitAt(i + 1) == 0x27) {
            i += 2;
            continue;
          }
          single = false;
        }
      } else if (code == 0x22) {
        double = true;
      } else if (code == 0x27) {
        single = true;
      } else if (code == 0x23) {
        final before = i == 0 ? 0x20 : content.codeUnitAt(i - 1);
        if (before == 0x20 || before == 0x09) {
          return content.substring(0, i).trimRight();
        }
      }
      i++;
    }
    return content.trimRight();
  }

  static bool _isSequenceIndicator(String content) {
    if (content == '-') return true;
    if (content.length < 2 || content.codeUnitAt(0) != 0x2D) return false;
    final next = content.codeUnitAt(1);
    return next == 0x20 || next == 0x09;
  }

  static int _findMappingColon(String content) {
    var single = false;
    var double = false;
    var flowDepth = 0;
    var i = 0;
    while (i < content.length) {
      final code = content.codeUnitAt(i);
      if (double) {
        if (code == 0x5C) {
          i += 2;
          continue;
        }
        if (code == 0x22) double = false;
      } else if (single) {
        if (code == 0x27) {
          if (i + 1 < content.length && content.codeUnitAt(i + 1) == 0x27) {
            i += 2;
            continue;
          }
          single = false;
        }
      } else {
        if (code == 0x22) {
          double = true;
        } else if (code == 0x27) {
          single = true;
        } else if (code == 0x7B || code == 0x5B) {
          flowDepth++;
        } else if (code == 0x7D || code == 0x5D) {
          if (flowDepth > 0) flowDepth--;
        } else if (code == 0x3A && flowDepth == 0) {
          final next = i + 1 < content.length ? content.codeUnitAt(i + 1) : -1;
          if (next == -1 || next == 0x20 || next == 0x09) {
            return i;
          }
        }
      }
      i++;
    }
    return -1;
  }

  static bool _flowClosed(String text) {
    var single = false;
    var double = false;
    var depth = 0;
    var sawBracket = false;
    var i = 0;
    while (i < text.length) {
      final code = text.codeUnitAt(i);
      if (double) {
        if (code == 0x5C) {
          i += 2;
          continue;
        }
        if (code == 0x22) double = false;
      } else if (single) {
        if (code == 0x27) {
          if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x27) {
            i += 2;
            continue;
          }
          single = false;
        }
      } else if (code == 0x22) {
        double = true;
      } else if (code == 0x27) {
        single = true;
      } else if (code == 0x7B || code == 0x5B) {
        depth++;
        sawBracket = true;
      } else if (code == 0x7D || code == 0x5D) {
        depth--;
        if (depth <= 0) return true;
      }
      i++;
    }
    if (sawBracket && depth <= 0 && !double && !single) return true;
    return false;
  }

  static ({int next, String value}) _readDoubleQuoted(
    String source,
    int start,
    int lineNumber,
  ) {
    if (start >= source.length || source.codeUnitAt(start) != 0x22) {
      throw StructuredDataException(
        'Ожидалась двойная кавычка (строка $lineNumber).',
      );
    }
    var i = start + 1;
    final buffer = StringBuffer();
    while (i < source.length) {
      final code = source.codeUnitAt(i);
      if (code == 0x22) {
        return (next: i + 1, value: buffer.toString());
      }
      if (code == 0x5C) {
        i++;
        if (i >= source.length) {
          throw StructuredDataException(
            'Незавершённая escape-последовательность (строка $lineNumber).',
          );
        }
        final esc = source[i];
        i++;
        switch (esc) {
          case '"':
            buffer.write('"');
          case r'\':
            buffer.write(r'\');
          case '/':
            buffer.write('/');
          case 'n':
            buffer.write('\n');
          case 'r':
            buffer.write('\r');
          case 't':
            buffer.write('\t');
          case 'b':
            buffer.write('\b');
          case 'f':
            buffer.write('\f');
          case '0':
            buffer.write('\u0000');
          case 'a':
            buffer.write('\u0007');
          case 'v':
            buffer.write('\u000B');
          case 'e':
            buffer.write('\u001B');
          case ' ':
            buffer.write(' ');
          case '\n':
            while (i < source.length && source[i] == ' ') {
              i++;
            }
          case 'x':
            final parsed = _readHex(source, i, 2, lineNumber);
            buffer.writeCharCode(parsed.value);
            i = parsed.next;
          case 'u':
            final parsed = _readHex(source, i, 4, lineNumber);
            buffer.writeCharCode(parsed.value);
            i = parsed.next;
          case 'U':
            final parsed = _readHex(source, i, 8, lineNumber);
            buffer.writeCharCode(parsed.value);
            i = parsed.next;
          default:
            throw StructuredDataException(
              'Неизвестная escape-последовательность «\\$esc» '
              '(строка $lineNumber).',
            );
        }
        continue;
      }
      buffer.writeCharCode(code);
      i++;
    }
    throw StructuredDataException(
      'Незакрытая двойная кавычка (строка $lineNumber).',
    );
  }

  static ({int next, int value}) _readHex(
    String source,
    int start,
    int length,
    int lineNumber,
  ) {
    if (start + length > source.length) {
      throw StructuredDataException(
        'Недостаточно hex-цифр в escape-последовательности '
        '(строка $lineNumber).',
      );
    }
    final hex = source.substring(start, start + length);
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) {
      throw StructuredDataException(
        'Некорректная hex-последовательность «$hex» (строка $lineNumber).',
      );
    }
    if (parsed > 0x10FFFF) {
      throw StructuredDataException(
        'Код символа U+${parsed.toRadixString(16).toUpperCase()} вне '
        'допустимого диапазона (строка $lineNumber).',
      );
    }
    return (next: start + length, value: parsed);
  }

  static ({int next, String value}) _readSingleQuoted(
    String source,
    int start,
    int lineNumber,
  ) {
    if (start >= source.length || source.codeUnitAt(start) != 0x27) {
      throw StructuredDataException(
        'Ожидалась одинарная кавычка (строка $lineNumber).',
      );
    }
    var i = start + 1;
    final buffer = StringBuffer();
    while (i < source.length) {
      final code = source.codeUnitAt(i);
      if (code == 0x27) {
        if (i + 1 < source.length && source.codeUnitAt(i + 1) == 0x27) {
          buffer.write("'");
          i += 2;
          continue;
        }
        return (next: i + 1, value: buffer.toString());
      }
      buffer.writeCharCode(code);
      i++;
    }
    throw StructuredDataException(
      'Незакрытая одинарная кавычка (строка $lineNumber).',
    );
  }
}

class _FlowParser {
  _FlowParser(this.source, this.lineNumber);

  final String source;
  final int lineNumber;
  int _pos = 0;

  Object? parse() {
    _skipWhitespace();
    final value = _parseValue();
    _skipWhitespace();
    if (_pos != source.length) {
      throw _error('Лишние символы после flow-значения');
    }
    return value;
  }

  Never _error(String message) {
    throw StructuredDataException('$message (строка $lineNumber).');
  }

  void _skipWhitespace() {
    while (_pos < source.length) {
      final code = source.codeUnitAt(_pos);
      if (code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D) {
        _pos++;
      } else {
        break;
      }
    }
  }

  Object? _parseValue() {
    _skipWhitespace();
    if (_pos >= source.length) {
      _error('Неожиданный конец flow-выражения');
    }
    final code = source.codeUnitAt(_pos);
    if (code == 0x7B) return _parseMap();
    if (code == 0x5B) return _parseList();
    if (code == 0x22) {
      final parsed = _YamlParser._readDoubleQuoted(source, _pos, lineNumber);
      _pos = parsed.next;
      return parsed.value;
    }
    if (code == 0x27) {
      final parsed = _YamlParser._readSingleQuoted(source, _pos, lineNumber);
      _pos = parsed.next;
      return parsed.value;
    }
    if (code == 0x26 || code == 0x2A || code == 0x21) {
      _error('Якоря, алиасы и теги YAML не поддерживаются');
    }
    return _parsePlainScalar();
  }

  Map<String, Object?> _parseMap() {
    _pos++; // '{'
    _skipWhitespace();
    final map = <String, Object?>{};
    if (_pos < source.length && source.codeUnitAt(_pos) == 0x7D) {
      _pos++;
      return map;
    }
    while (true) {
      _skipWhitespace();
      if (_pos >= source.length) _error('Незакрытая flow-карта');
      if (source.codeUnitAt(_pos) == 0x7D) {
        _pos++;
        return map;
      }
      String key;
      final code = source.codeUnitAt(_pos);
      if (code == 0x22) {
        final parsed = _YamlParser._readDoubleQuoted(source, _pos, lineNumber);
        _pos = parsed.next;
        key = parsed.value;
      } else if (code == 0x27) {
        final parsed = _YamlParser._readSingleQuoted(source, _pos, lineNumber);
        _pos = parsed.next;
        key = parsed.value;
      } else if (code == 0x26 || code == 0x2A || code == 0x21) {
        _error('Якоря, алиасы и теги YAML не поддерживаются');
      } else {
        final raw = _parsePlainKey();
        if (raw.isEmpty) _error('Пустой ключ flow-карты');
        key = raw;
      }
      _skipWhitespace();
      if (_pos >= source.length || source.codeUnitAt(_pos) != 0x3A) {
        _error('Ожидалось «:» после ключа flow-карты');
      }
      _pos++;
      _skipWhitespace();
      Object? value;
      if (_pos < source.length) {
        final nextCode = source.codeUnitAt(_pos);
        if (nextCode == 0x2C || nextCode == 0x7D) {
          value = null;
        } else {
          value = _parseValue();
        }
      } else {
        value = null;
      }
      if (map.containsKey(key)) {
        _error('Дублирующийся ключ «$key»');
      }
      map[key] = value;
      _skipWhitespace();
      if (_pos >= source.length) _error('Незакрытая flow-карта');
      final sep = source.codeUnitAt(_pos);
      if (sep == 0x2C) {
        _pos++;
        _skipWhitespace();
        if (_pos < source.length && source.codeUnitAt(_pos) == 0x7D) {
          _pos++;
          return map;
        }
        continue;
      }
      if (sep == 0x7D) {
        _pos++;
        return map;
      }
      _error('Ожидалось «,» или «}» в flow-карте');
    }
  }

  List<Object?> _parseList() {
    _pos++; // '['
    _skipWhitespace();
    final list = <Object?>[];
    if (_pos < source.length && source.codeUnitAt(_pos) == 0x5D) {
      _pos++;
      return list;
    }
    while (true) {
      _skipWhitespace();
      if (_pos >= source.length) _error('Незакрытая flow-последовательность');
      if (source.codeUnitAt(_pos) == 0x5D) {
        _pos++;
        return list;
      }
      list.add(_parseValue());
      _skipWhitespace();
      if (_pos >= source.length) _error('Незакрытая flow-последовательность');
      final sep = source.codeUnitAt(_pos);
      if (sep == 0x2C) {
        _pos++;
        _skipWhitespace();
        if (_pos < source.length && source.codeUnitAt(_pos) == 0x5D) {
          _pos++;
          return list;
        }
        continue;
      }
      if (sep == 0x5D) {
        _pos++;
        return list;
      }
      _error('Ожидалось «,» или «]» в flow-последовательности');
    }
  }

  String _parsePlainKey() {
    final start = _pos;
    while (_pos < source.length) {
      final code = source.codeUnitAt(_pos);
      if (code == 0x3A) break;
      if (code == 0x2C || code == 0x7D || code == 0x5B || code == 0x7B) {
        _error('Некорректный ключ flow-карты');
      }
      _pos++;
    }
    return source.substring(start, _pos).trim();
  }

  Object? _parsePlainScalar() {
    final start = _pos;
    while (_pos < source.length) {
      final code = source.codeUnitAt(_pos);
      if (code == 0x2C || code == 0x5D || code == 0x7D) break;
      _pos++;
    }
    final raw = source.substring(start, _pos).trim();
    if (raw.isEmpty) {
      _error('Пустое значение в flow-коллекции');
    }
    return _YamlParser._parsePlainScalar(raw);
  }
}
