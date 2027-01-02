import 'dart:convert';
import 'dart:math' as math;

import 'package:xml/xml.dart' as xml;

import '../data/structured_exception.dart';
import '../data/yaml_codec.dart';

/// Одно совпадение регулярного выражения с текстом.
class TextStudioMatch {
  const TextStudioMatch({
    required this.offset,
    required this.length,
    required this.text,
    required this.groups,
    required this.namedGroups,
  });

  /// Смещение начала совпадения в исходной строке (в UTF-16 code units).
  final int offset;

  /// Длина совпадения в UTF-16 code units.
  final int length;

  /// Полный текст совпадения (`group(0)`).
  final String text;

  /// Захваченные группы 1..N (не участвовавшие группы — `null`).
  final List<String?> groups;

  /// Именованные группы (пустой список, если имён нет).
  final Map<String, String?> namedGroups;

  int get end => offset + length;

  @override
  String toString() => 'TextStudioMatch($offset..$end, «$text»)';
}

/// Вид строки в построчном сравнении текстов.
enum DiffLineKind { same, added, removed }

/// Строка результата построчного сравнения.
class DiffLine {
  const DiffLine({
    required this.kind,
    required this.text,
    this.lineA,
    this.lineB,
  });

  final DiffLineKind kind;

  /// Текст строки без завершающего перевода строки.
  final String text;

  /// Номер строки в первом тексте (1-based) для [DiffLineKind.same] и
  /// [DiffLineKind.removed].
  final int? lineA;

  /// Номер строки во втором тексте (1-based) для [DiffLineKind.same] и
  /// [DiffLineKind.added].
  final int? lineB;

  String get prefix => switch (kind) {
    DiffLineKind.same => '  ',
    DiffLineKind.added => '+ ',
    DiffLineKind.removed => '- ',
  };

  @override
  String toString() => '$prefix$text';
}

/// Результат построчного сравнения двух текстов.
///
/// [added] и [removed] — общее число добавленных и удалённых строк.
/// [changed] — число пар «удалена + добавлена» внутри соседних блоков замены
/// (сколько удалённых строк заменено добавленными). [unchanged] — число
/// совпавших строк.
class LineDiffResult {
  const LineDiffResult({
    required this.lines,
    required this.added,
    required this.removed,
    required this.changed,
    required this.unchanged,
  });

  final List<DiffLine> lines;
  final int added;
  final int removed;
  final int changed;
  final int unchanged;

  bool get identical => added == 0 && removed == 0 && changed == 0;
}

/// Офлайн-инструменты работы с текстом: регулярные выражения, проверка и
/// форматирование JSON/YAML/XML, построчное сравнение и пакетная обработка.
///
/// Чистый Dart, без сети и внешних процессов. Ошибки ввода — [FormatException]
/// с сообщением на русском языке.
abstract final class TextStudio {
  static const int _diffMyersCellLimit = 4000000;

  // ---------------------------------------------------------------------------
  // Регулярные выражения
  // ---------------------------------------------------------------------------

  /// Компилирует регулярное выражение с проверкой и русской ошибкой.
  ///
  /// Бросает [FormatException], если шаблон пуст или синтаксически некорректен.
  static RegExp compileRegex(
    String pattern, {
    bool caseSensitive = true,
    bool multiline = false,
    bool dotAll = false,
  }) {
    if (pattern.isEmpty) {
      throw const FormatException('Регулярное выражение не может быть пустым.');
    }
    try {
      return RegExp(
        pattern,
        caseSensitive: caseSensitive,
        multiLine: multiline,
        dotAll: dotAll,
      );
    } on FormatException catch (error) {
      throw FormatException(
        'Некорректное регулярное выражение «$pattern»: ${error.message}',
        pattern,
      );
    }
  }

  /// Проверяет корректность шаблона (бросает [FormatException] с русским
  /// текстом при ошибке).
  static void validateRegex(
    String pattern, {
    bool caseSensitive = true,
    bool multiline = false,
    bool dotAll = false,
  }) {
    compileRegex(
      pattern,
      caseSensitive: caseSensitive,
      multiline: multiline,
      dotAll: dotAll,
    );
  }

  /// Все совпадения шаблона в [text] с позициями, текстом и группами.
  static List<TextStudioMatch> regexFindAll(
    String text,
    String pattern, {
    bool caseSensitive = true,
    bool multiline = false,
    bool dotAll = false,
  }) {
    final regExp = compileRegex(
      pattern,
      caseSensitive: caseSensitive,
      multiline: multiline,
      dotAll: dotAll,
    );
    final result = <TextStudioMatch>[];
    for (final match in regExp.allMatches(text)) {
      final groups = <String?>[
        for (var i = 1; i <= match.groupCount; i++) match.group(i),
      ];
      final named = <String, String?>{};
      for (final name in match.groupNames) {
        named[name] = match.namedGroup(name);
      }
      result.add(
        TextStudioMatch(
          offset: match.start,
          length: match.end - match.start,
          text: match.group(0) ?? '',
          groups: List<String?>.unmodifiable(groups),
          namedGroups: Map<String, String?>.unmodifiable(named),
        ),
      );
    }
    return List<TextStudioMatch>.unmodifiable(result);
  }

  /// Замена по регулярному выражению.
  ///
  /// В строке замены поддерживаются `$0` (всё совпадение), `$1`…`$99`
  /// (нумерованные группы), `${name}` (именованные группы) и `$$` (литерал `$`).
  /// При [all] = `false` заменяется только первое совпадение.
  static String regexReplace(
    String text,
    String pattern,
    String replacement, {
    bool caseSensitive = true,
    bool multiline = false,
    bool dotAll = false,
    bool all = true,
  }) {
    final regExp = compileRegex(
      pattern,
      caseSensitive: caseSensitive,
      multiline: multiline,
      dotAll: dotAll,
    );
    String replace(Match match) {
      final regexMatch = match as RegExpMatch;
      final buffer = StringBuffer();
      var i = 0;
      while (i < replacement.length) {
        final code = replacement.codeUnitAt(i);
        if (code != 0x24) {
          buffer.writeCharCode(code);
          i++;
          continue;
        }
        if (i + 1 >= replacement.length) {
          buffer.write(r'$');
          i++;
          continue;
        }
        final next = replacement.codeUnitAt(i + 1);
        if (next == 0x24) {
          buffer.write(r'$');
          i += 2;
          continue;
        }
        if (next == 0x7B) {
          final close = replacement.indexOf('}', i + 2);
          if (close < 0) {
            buffer.write(r'$');
            i++;
            continue;
          }
          final name = replacement.substring(i + 2, close);
          final asNumber = int.tryParse(name);
          if (asNumber != null) {
            buffer.write(_groupValue(regexMatch, asNumber));
          } else if (name.isNotEmpty) {
            String? value;
            try {
              value = regexMatch.namedGroup(name);
            } on ArgumentError {
              value = null;
            }
            buffer.write(value ?? '');
          }
          i = close + 1;
          continue;
        }
        final digit = next - 0x30;
        if (digit >= 0 && digit <= 9) {
          var end = i + 1;
          while (end < replacement.length) {
            final d = replacement.codeUnitAt(end) - 0x30;
            if (d < 0 || d > 9) break;
            end++;
          }
          var expanded = false;
          for (var e = end; e > i + 1; e--) {
            final index = int.tryParse(replacement.substring(i + 1, e));
            if (index != null && index <= regexMatch.groupCount) {
              buffer.write(_groupValue(regexMatch, index));
              i = e;
              expanded = true;
              break;
            }
          }
          if (expanded) continue;
          buffer.write(r'$');
          i++;
          continue;
        }
        buffer.write(r'$');
        i++;
      }
      return buffer.toString();
    }

    if (all) {
      return text.replaceAllMapped(regExp, replace);
    }
    return text.replaceFirstMapped(regExp, replace);
  }

  static String _groupValue(RegExpMatch match, int index) {
    if (index == 0) return match.group(0) ?? '';
    if (index < 0 || index > match.groupCount) return '';
    return match.group(index) ?? '';
  }

  // ---------------------------------------------------------------------------
  // JSON / YAML / XML
  // ---------------------------------------------------------------------------

  static Object? _decodeJson(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Введите JSON для обработки.');
    }
    try {
      return jsonDecode(trimmed);
    } on FormatException catch (error) {
      final offset = error.offset;
      if (offset != null && offset >= 0) {
        final position = _lineColumn(input, offset);
        throw FormatException(
          'Некорректный JSON (строка ${position.line}, '
          'столбец ${position.column}): ${error.message}',
          input,
          offset,
        );
      }
      throw FormatException('Некорректный JSON: ${error.message}', input);
    }
  }

  static ({int line, int column}) _lineColumn(String text, int offset) {
    final limit = offset < 0
        ? 0
        : offset > text.length
        ? text.length
        : offset;
    var line = 1;
    var column = 1;
    for (var i = 0; i < limit; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x0A) {
        line++;
        column = 1;
      } else if (code != 0x0D) {
        column++;
      }
    }
    return (line: line, column: column);
  }

  static String _encodeJson(Object? value, {required bool pretty}) {
    try {
      if (pretty) {
        return const JsonEncoder.withIndent('  ').convert(value);
      }
      return jsonEncode(value);
    } on JsonUnsupportedObjectError catch (error) {
      throw FormatException(
        'Не удалось представить JSON (значение вне допустимого диапазона): '
        '${error.unsupportedObject}',
      );
    } on Object catch (error) {
      throw FormatException('Не удалось представить JSON: $error');
    }
  }

  /// Проверяет JSON и возвращает разобранное значение.
  static Object? jsonValidate(String input) => _decodeJson(input);

  /// Форматирует JSON с отступом 2 пробела.
  static String jsonPretty(String input) =>
      _encodeJson(_decodeJson(input), pretty: true);

  /// Сжимает JSON в одну строку без лишних пробелов.
  static String jsonMinify(String input) =>
      _encodeJson(_decodeJson(input), pretty: false);

  static Object? _decodeYaml(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Введите YAML для обработки.');
    }
    try {
      return YamlCodec.decode(trimmed);
    } on StructuredDataException catch (error) {
      throw FormatException('Некорректный YAML: ${error.message}');
    }
  }

  static String _encodeYaml(Object? value, {required bool pretty}) {
    try {
      return YamlCodec.encode(value, pretty: pretty);
    } on StructuredDataException catch (error) {
      throw FormatException('Не удалось представить YAML: ${error.message}');
    }
  }

  /// Проверяет YAML и возвращает разобранное значение.
  static Object? yamlValidate(String input) => _decodeYaml(input);

  /// Форматирует YAML в блочном стиле с отступом 2 пробела.
  static String yamlPretty(String input) =>
      _encodeYaml(_decodeYaml(input), pretty: true);

  /// Конвертирует JSON → YAML.
  static String jsonToYaml(String input, {bool pretty = true}) =>
      _encodeYaml(_decodeJson(input), pretty: pretty);

  /// Конвертирует YAML → JSON.
  static String yamlToJson(String input, {bool pretty = true}) =>
      _encodeJson(_decodeYaml(input), pretty: pretty);

  static xml.XmlDocument _parseXml(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Введите XML для обработки.');
    }
    try {
      return xml.XmlDocument.parse(trimmed);
    } on xml.XmlParserException catch (error) {
      final position = error.position == null
          ? ''
          : ' (позиция ${error.position})';
      throw FormatException('Некорректный XML$position: ${error.message}');
    } on xml.XmlException catch (error) {
      throw FormatException('Некорректный XML: ${error.message}');
    }
  }

  /// Проверяет корректность (well-formed) XML.
  static void xmlValidate(String input) {
    _parseXml(input);
  }

  /// Форматирует XML с отступом 2 пробела.
  static String xmlPretty(String input) {
    final document = _parseXml(input);
    return document.toXmlString(pretty: true, indent: '  ');
  }

  // ---------------------------------------------------------------------------
  // Построчный Diff
  // ---------------------------------------------------------------------------

  static List<String> _splitDiffLines(String text) {
    if (text.isEmpty) return const <String>[];
    var normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.endsWith('\n')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized.split('\n');
  }

  /// Построчное сравнение двух текстов (LCS/Майерс).
  ///
  /// Результат детерминирован: в каждом блоке изменений сначала идут удалённые
  /// строки (`-`), затем добавленные (`+`), совпавшие строки сохраняют номера
  /// в обоих текстах. Для очень больших несопоставимых текстов (произведение
  /// числа строк больше 4 млн) применяется построчное сравнение по индексам.
  static LineDiffResult diffLines(String before, String after) {
    final a = _splitDiffLines(before);
    final b = _splitDiffLines(after);
    final rawOps = _lineOps(a, b);
    final lines = <DiffLine>[];
    var added = 0;
    var removed = 0;
    var changed = 0;
    var unchanged = 0;
    var lineA = 0;
    var lineB = 0;
    var i = 0;
    while (i < rawOps.length) {
      final op = rawOps[i];
      if (op.kind == DiffLineKind.same) {
        lineA++;
        lineB++;
        unchanged++;
        lines.add(
          DiffLine(
            kind: DiffLineKind.same,
            text: op.text,
            lineA: lineA,
            lineB: lineB,
          ),
        );
        i++;
        continue;
      }
      final removedOps = <_RawLineOp>[];
      final addedOps = <_RawLineOp>[];
      while (i < rawOps.length && rawOps[i].kind != DiffLineKind.same) {
        final current = rawOps[i];
        if (current.kind == DiffLineKind.removed) {
          removedOps.add(current);
        } else {
          addedOps.add(current);
        }
        i++;
      }
      for (final item in removedOps) {
        lineA++;
        removed++;
        lines.add(
          DiffLine(kind: DiffLineKind.removed, text: item.text, lineA: lineA),
        );
      }
      for (final item in addedOps) {
        lineB++;
        added++;
        lines.add(
          DiffLine(kind: DiffLineKind.added, text: item.text, lineB: lineB),
        );
      }
      changed += math.min(removedOps.length, addedOps.length);
    }
    return LineDiffResult(
      lines: List<DiffLine>.unmodifiable(lines),
      added: added,
      removed: removed,
      changed: changed,
      unchanged: unchanged,
    );
  }

  /// Текстовое представление результата сравнения с префиксами `  `/`+ `/`- `.
  static String formatDiff(
    LineDiffResult result, {
    bool withLineNumbers = false,
  }) {
    final buffer = StringBuffer();
    for (var i = 0; i < result.lines.length; i++) {
      if (i > 0) buffer.write('\n');
      final line = result.lines[i];
      buffer.write(line.prefix);
      if (withLineNumbers) {
        final left = (line.lineA ?? 0).toString().padLeft(4);
        final right = (line.lineB ?? 0).toString().padLeft(4);
        buffer
          ..write(left)
          ..write(' ')
          ..write(right)
          ..write(' | ');
      }
      buffer.write(line.text);
    }
    return buffer.toString();
  }

  static List<_RawLineOp> _lineOps(List<String> a, List<String> b) {
    final n = a.length;
    final m = b.length;
    if (n == 0 && m == 0) return const <_RawLineOp>[];
    if (n == 0) {
      return <_RawLineOp>[
        for (final line in b) _RawLineOp(DiffLineKind.added, line),
      ];
    }
    if (m == 0) {
      return <_RawLineOp>[
        for (final line in a) _RawLineOp(DiffLineKind.removed, line),
      ];
    }
    if (n * m > _diffMyersCellLimit) {
      return _fallbackLineOps(a, b);
    }
    return _myersLineOps(a, b);
  }

  static List<_RawLineOp> _fallbackLineOps(List<String> a, List<String> b) {
    final ops = <_RawLineOp>[];
    final common = math.min(a.length, b.length);
    for (var i = 0; i < common; i++) {
      if (a[i] == b[i]) {
        ops.add(_RawLineOp(DiffLineKind.same, a[i]));
      } else {
        ops.add(_RawLineOp(DiffLineKind.removed, a[i]));
        ops.add(_RawLineOp(DiffLineKind.added, b[i]));
      }
    }
    for (var i = common; i < a.length; i++) {
      ops.add(_RawLineOp(DiffLineKind.removed, a[i]));
    }
    for (var i = common; i < b.length; i++) {
      ops.add(_RawLineOp(DiffLineKind.added, b[i]));
    }
    return ops;
  }

  static List<_RawLineOp> _myersLineOps(List<String> a, List<String> b) {
    final n = a.length;
    final m = b.length;
    final max = n + m;
    final offset = max;
    final v = List<int>.filled(2 * max + 1, 0);
    final trace = <List<int>>[];
    var foundD = -1;
    for (var d = 0; d <= max; d++) {
      trace.add(List<int>.of(v));
      for (var k = -d; k <= d; k += 2) {
        int x;
        if (k == -d || (k != d && v[k - 1 + offset] < v[k + 1 + offset])) {
          x = v[k + 1 + offset];
        } else {
          x = v[k - 1 + offset] + 1;
        }
        var y = x - k;
        while (x < n && y < m && a[x] == b[y]) {
          x++;
          y++;
        }
        v[k + offset] = x;
        if (x >= n && y >= m) {
          foundD = d;
          break;
        }
      }
      if (foundD >= 0) break;
    }

    final reversed = <_RawLineOp>[];
    var x = n;
    var y = m;
    for (var d = foundD; d > 0; d--) {
      final prev = trace[d];
      final k = x - y;
      int prevK;
      if (k == -d || (k != d && prev[k - 1 + offset] < prev[k + 1 + offset])) {
        prevK = k + 1;
      } else {
        prevK = k - 1;
      }
      final prevX = prev[prevK + offset];
      final prevY = prevX - prevK;
      while (x > prevX && y > prevY) {
        reversed.add(_RawLineOp(DiffLineKind.same, a[x - 1]));
        x--;
        y--;
      }
      if (x == prevX) {
        reversed.add(_RawLineOp(DiffLineKind.added, b[y - 1]));
        y--;
      } else {
        reversed.add(_RawLineOp(DiffLineKind.removed, a[x - 1]));
        x--;
      }
    }
    while (x > 0 && y > 0 && a[x - 1] == b[y - 1]) {
      reversed.add(_RawLineOp(DiffLineKind.same, a[x - 1]));
      x--;
      y--;
    }
    while (x > 0) {
      reversed.add(_RawLineOp(DiffLineKind.removed, a[x - 1]));
      x--;
    }
    while (y > 0) {
      reversed.add(_RawLineOp(DiffLineKind.added, b[y - 1]));
      y--;
    }
    return reversed.reversed.toList(growable: false);
  }

  // ---------------------------------------------------------------------------
  // Пакетный режим
  // ---------------------------------------------------------------------------

  /// Разбивает текст на блоки по строке-разделителю `---`.
  ///
  /// Пустые блоки отбрасываются, края блоков обрезаются от пробелов.
  static List<String> splitBlocks(String input) {
    if (input.trim().isEmpty) return const <String>[];
    final normalized = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final blocks = <String>[];
    final current = <String>[];
    void flush() {
      final text = current.join('\n').trim();
      if (text.isNotEmpty) blocks.add(text);
      current.clear();
    }

    for (final line in normalized.split('\n')) {
      if (line.trim() == '---') {
        flush();
      } else {
        current.add(line);
      }
    }
    flush();
    return List<String>.unmodifiable(blocks);
  }

  /// Применяет [transform] к каждому элементу списка (чистая функция).
  static List<String> batchTransform(
    List<String> inputs,
    String Function(String) transform,
  ) {
    return List<String>.unmodifiable(<String>[
      for (final input in inputs) transform(input),
    ]);
  }

  /// Применяет [transform] к каждому блоку текста, разделённому `---`, и
  /// склеивает результат тем же разделителем.
  static String batchTransformText(
    String blocksText,
    String Function(String) transform, {
    String separator = '\n---\n',
  }) {
    final blocks = splitBlocks(blocksText);
    if (blocks.isEmpty) return '';
    return batchTransform(blocks, transform).join(separator);
  }
}

class _RawLineOp {
  const _RawLineOp(this.kind, this.text);

  final DiffLineKind kind;
  final String text;
}
