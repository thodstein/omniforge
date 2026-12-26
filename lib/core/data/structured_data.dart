import 'dart:convert';
import 'dart:typed_data';

import '../ocr/xlsx_writer.dart';
import 'delimited_codec.dart';
import 'structured_exception.dart';
import 'text_encoding.dart';
import 'xml_codec.dart';
import 'xlsx_reader.dart';
import 'yaml_codec.dart';

export 'delimited_codec.dart' show DelimitedCodec;
export 'structured_exception.dart' show StructuredDataException;
export 'xml_codec.dart' show XmlCodec;
export 'xlsx_reader.dart' show XlsxDocument, XlsxReader, XlsxSheetData;
export 'yaml_codec.dart' show YamlCodec;

/// Поддерживаемые форматы структурированных данных.
enum StructuredFormat {
  json('json'),
  yaml('yaml'),
  xml('xml'),
  csv('csv'),
  tsv('tsv'),
  xlsx('xlsx');

  const StructuredFormat(this.id);

  /// Каноническое имя формата (совпадает с расширением файла).
  final String id;

  /// Табличные форматы (CSV/TSV/XLSX).
  bool get isTabular =>
      this == StructuredFormat.csv ||
      this == StructuredFormat.tsv ||
      this == StructuredFormat.xlsx;

  /// Табличные текстовые форматы с разделителем.
  bool get isDelimited =>
      this == StructuredFormat.csv || this == StructuredFormat.tsv;

  /// Разбирает имя формата или расширение (с точкой или без, без учёта
  /// регистра): `json`, `yml`/`yaml`, `xml`, `csv`, `tsv`/`tab`, `xlsx`.
  /// Возвращает `null`, если формат неизвестен.
  static StructuredFormat? tryParse(String name) {
    var value = name.trim().toLowerCase();
    while (value.startsWith('.')) {
      value = value.substring(1);
    }
    return switch (value) {
      'json' => StructuredFormat.json,
      'yaml' || 'yml' => StructuredFormat.yaml,
      'xml' => StructuredFormat.xml,
      'csv' => StructuredFormat.csv,
      'tsv' || 'tab' => StructuredFormat.tsv,
      'xlsx' => StructuredFormat.xlsx,
      _ => null,
    };
  }

  /// Как [tryParse], но при неизвестном имени выбрасывает
  /// [StructuredDataException].
  static StructuredFormat parse(String name) {
    final format = tryParse(name);
    if (format == null) {
      throw StructuredDataException('Неизвестный формат данных: «$name».');
    }
    return format;
  }

  /// Алиас для разбора расширения файла.
  static StructuredFormat? tryFromExtension(String extension) =>
      tryParse(extension);

  /// Алиас для разбора расширения файла с ошибкой при неизвестном.
  static StructuredFormat fromExtension(String extension) => parse(extension);

  /// Алиас для разбора расширения файла.
  static StructuredFormat? tryParseExtension(String extension) =>
      tryParse(extension);

  /// Алиас для разбора расширения файла с ошибкой при неизвестном.
  static StructuredFormat parseExtension(String extension) => parse(extension);
}

/// Единая точка декодирования/кодирования структурированных данных.
///
/// Каноническая модель значений: `null`, `bool`, `int`, `double`, `String`,
/// `List<Object?>`, `Map<String, Object?>` (порядок ключей сохраняется).
/// Все ошибки — [StructuredDataException] (русские сообщения).
///
/// Особенности форматов:
/// - JSON — UTF-8 (BOM допускается), стандартный `dart:convert`;
/// - YAML — собственный парсер (см. [YamlCodec]);
/// - XML — типизированный маппинг (см. [XmlCodec]);
/// - CSV/TSV — таблица `List<List<Object?>>` (клетки-строки; при
///   `inferTypes: true` распознаются числа/bool); при конвертации в
///   JSON/YAML/XML первая строка трактуется как заголовки (см.
///   [StructuredDataConverter]);
/// - XLSX — таблица выбранного листа `List<List<Object?>>` с типами
///   (int/double/bool/String/null); при `allSheets: true` —
///   `Map<String, List<List<Object?>>>`.
abstract final class StructuredDataCodec {
  /// Декодирует байты. Для текстовых форматов ожидается UTF-8 (BOM
  /// допускается; не-UTF-8 нужно предварительно перекодировать через
  /// `text_encoding.dart`).
  static Object? decode(
    List<int> bytes,
    StructuredFormat format, {
    String? sheetName,
    bool inferTypes = false,
    String? delimiter,
    bool allSheets = false,
  }) {
    if (format == StructuredFormat.xlsx) {
      return _decodeXlsx(bytes, sheetName: sheetName, allSheets: allSheets);
    }
    final text = _decodeUtf8Strict(bytes, format);
    return decodeText(
      text,
      format,
      inferTypes: inferTypes,
      delimiter: delimiter,
    );
  }

  /// Декодирует строку (для XLSX выбрасывает [StructuredDataException] —
  /// используйте `decode` с байтами).
  static Object? decodeText(
    String text,
    StructuredFormat format, {
    bool inferTypes = false,
    String? delimiter,
  }) {
    switch (format) {
      case StructuredFormat.xlsx:
        throw const StructuredDataException(
          'XLSX — двоичный формат: используйте decode с байтами.',
        );
      case StructuredFormat.json:
        return _decodeJson(text);
      case StructuredFormat.yaml:
        try {
          return YamlCodec.decode(_stripBom(text));
        } on StructuredDataException {
          rethrow;
        } catch (error) {
          throw StructuredDataException(
            'Ошибка разбора YAML: $error',
            cause: error,
          );
        }
      case StructuredFormat.xml:
        try {
          return XmlCodec.decode(_stripBom(text));
        } on StructuredDataException {
          rethrow;
        } catch (error) {
          throw StructuredDataException(
            'Ошибка разбора XML: $error',
            cause: error,
          );
        }
      case StructuredFormat.csv:
      case StructuredFormat.tsv:
        final effectiveDelimiter =
            delimiter ??
            (format == StructuredFormat.csv
                ? DelimitedCodec.csvDelimiter
                : DelimitedCodec.tsvDelimiter);
        return DelimitedCodec.decode(
          text,
          delimiter: effectiveDelimiter,
          inferTypes: inferTypes,
        );
    }
  }

  /// Кодирует данные в байты. Для CSV/TSV по умолчанию UTF-8 с BOM и CRLF
  /// (`bom: true`, `lineEnding: LineEnding.crlf`); для JSON/YAML/XML — UTF-8
  /// без BOM. Для XLSX используется XlsxWriter (лист `sheetName` по умолчанию
  /// «Sheet1»; словарь `{имяЛиста: строки}` создаёт несколько листов).
  static Uint8List encode(
    Object? data,
    StructuredFormat format, {
    bool pretty = true,
    String? sheetName,
    String? delimiter,
    bool bom = true,
    LineEnding lineEnding = LineEnding.crlf,
    bool trailingNewline = true,
  }) {
    if (format == StructuredFormat.xlsx) {
      return _encodeXlsx(data, sheetName: sheetName);
    }
    final text = encodeText(
      data,
      format,
      pretty: pretty,
      sheetName: sheetName,
      delimiter: delimiter,
      lineEnding: lineEnding,
      trailingNewline: trailingNewline,
    );
    final body = utf8.encode(text);
    final addBom =
        bom &&
        (format == StructuredFormat.csv || format == StructuredFormat.tsv);
    if (!addBom) return Uint8List.fromList(body);
    final result = Uint8List(body.length + 3);
    result[0] = 0xEF;
    result[1] = 0xBB;
    result[2] = 0xBF;
    result.setRange(3, result.length, body);
    return result;
  }

  /// Кодирует данные в строку (для XLSX не поддерживается).
  static String encodeText(
    Object? data,
    StructuredFormat format, {
    bool pretty = true,
    String? sheetName,
    String? delimiter,
    LineEnding lineEnding = LineEnding.crlf,
    bool trailingNewline = true,
  }) {
    switch (format) {
      case StructuredFormat.xlsx:
        throw const StructuredDataException(
          'XLSX — двоичный формат: используйте encode с байтами.',
        );
      case StructuredFormat.json:
        _validateCanonical(data);
        return _encodeJson(data, pretty);
      case StructuredFormat.yaml:
        _validateCanonical(data);
        return YamlCodec.encode(data, pretty: pretty);
      case StructuredFormat.xml:
        _validateCanonical(data);
        return XmlCodec.encode(data, pretty: pretty);
      case StructuredFormat.csv:
      case StructuredFormat.tsv:
        _validateCanonical(data);
        final effectiveDelimiter =
            delimiter ??
            (format == StructuredFormat.csv
                ? DelimitedCodec.csvDelimiter
                : DelimitedCodec.tsvDelimiter);
        final grid = _gridFromValue(data);
        return DelimitedCodec.encode(
          grid,
          delimiter: effectiveDelimiter,
          lineEnding: lineEnding,
          trailingNewline: trailingNewline,
        );
    }
  }
}

/// Конвертация между форматами с сохранением типов, где это возможно.
///
/// Правила табличных преобразований:
/// - CSV/TSV/XLSX → JSON/YAML/XML: первая строка — заголовки; пустые
///   заголовки заменяются на `column_N`, дубликаты получают суффикс `_2`, `_3`;
///   недостающие клетки строки → `null`; лишние клетки добавляют
///   синтетические колонки `column_N`. `firstRowAsHeader: false` оставляет
///   массив массивов;
/// - JSON/YAML/XML → CSV/TSV/XLSX: массив объектов → таблица с объединением
///   ключей (порядок первого появления), первая строка — заголовки; массив
///   массивов → таблица как есть; массив скаляров → один столбец; объект
///   верхнего уровня → одна строка данных (заголовки = ключи); для XLSX
///   словарь `{имяЛиста: массив объектов/массивов}` создаёт несколько листов;
/// - CSV/TSV → XLSX: клетки остаются строками (если не включён `inferTypes`);
///   XLSX → CSV/TSV: числа/bool превращаются в текст, `null` → пустая клетка.
abstract final class StructuredDataConverter {
  /// Конвертирует [bytes] из формата [from] в [to]. Все ошибки —
  /// [StructuredDataException].
  ///
  /// [delimiter] переопределяет разделитель CSV/TSV для чтения и записи;
  /// [inputDelimiter]/[outputDelimiter] позволяют задать их раздельно
  /// (например, CSV с `;` → TSV с табуляцией).
  /// [inferTypes] включает распознавание чисел/bool при чтении CSV/TSV.
  /// [sheetName] выбирает лист XLSX (при `allSheets: true` — все листы для
  /// XLSX→XLSX/JSON/YAML/XML; CSV/TSV не поддерживают несколько листов).
  static Uint8List convert({
    required List<int> bytes,
    required StructuredFormat from,
    required StructuredFormat to,
    String? sheetName,
    bool inferTypes = false,
    bool pretty = true,
    String? delimiter,
    String? inputDelimiter,
    String? outputDelimiter,
    bool bom = true,
    LineEnding lineEnding = LineEnding.crlf,
    bool allSheets = false,
    bool firstRowAsHeader = true,
  }) {
    if (from == StructuredFormat.xlsx && to == StructuredFormat.xlsx) {
      final document = XlsxReader.read(bytes);
      if (document.sheets.isEmpty) {
        throw const StructuredDataException('В книге XLSX нет листов.');
      }
      if (sheetName == null) {
        final sheets = <String, Object?>{};
        for (final sheet in document.sheets) {
          sheets[sheet.name] = sheet.rows;
        }
        return StructuredDataCodec.encode(sheets, StructuredFormat.xlsx);
      }
      final selected = document.findSheet(sheetName);
      if (selected == null) {
        throw StructuredDataException(
          'Лист «$sheetName» не найден. Доступные листы: '
          '${document.sheets.map((s) => s.name).join(', ')}.',
        );
      }
      return StructuredDataCodec.encode(
        selected.rows,
        StructuredFormat.xlsx,
        sheetName: selected.name,
      );
    }

    final decoded = StructuredDataCodec.decode(
      bytes,
      from,
      sheetName: sheetName,
      inferTypes: inferTypes,
      delimiter: inputDelimiter ?? delimiter,
      allSheets: allSheets && from == StructuredFormat.xlsx,
    );

    if (to.isTabular) {
      if (allSheets && from == StructuredFormat.xlsx && to.isDelimited) {
        throw const StructuredDataException(
          'CSV/TSV не поддерживают несколько листов: выберите лист через '
          'sheetName или отключите allSheets.',
        );
      }
      return StructuredDataCodec.encode(
        decoded,
        to,
        pretty: pretty,
        sheetName: sheetName,
        delimiter: outputDelimiter ?? delimiter,
        bom: bom,
        lineEnding: lineEnding,
      );
    }

    Object? targetValue;
    if (from == StructuredFormat.csv ||
        from == StructuredFormat.tsv ||
        from == StructuredFormat.xlsx) {
      if (allSheets &&
          from == StructuredFormat.xlsx &&
          decoded is Map<String, Object?>) {
        final converted = <String, Object?>{};
        for (final entry in decoded.entries) {
          converted[entry.key] = _gridToTableValue(
            _asGrid(entry.value),
            firstRowAsHeader: firstRowAsHeader,
          );
        }
        targetValue = converted;
      } else {
        targetValue = _gridToTableValue(
          _asGrid(decoded),
          firstRowAsHeader: firstRowAsHeader,
        );
      }
    } else {
      targetValue = decoded;
    }
    return StructuredDataCodec.encode(
      targetValue,
      to,
      pretty: pretty,
      sheetName: sheetName,
      delimiter: outputDelimiter ?? delimiter,
      bom: bom,
      lineEnding: lineEnding,
    );
  }
}

String _stripBom(String text) {
  if (text.startsWith('\uFEFF')) return text.substring(1);
  return text;
}

String _decodeUtf8Strict(List<int> bytes, StructuredFormat format) {
  try {
    var text = utf8.decode(bytes);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  } on FormatException catch (error) {
    throw StructuredDataException(
      'Файл ${format.id.toUpperCase()} не в корректной кодировке UTF-8. '
      'Перекодируйте его через модуль кодировок.',
      cause: error,
    );
  }
}

Object? _decodeJson(String text) {
  final source = _stripBom(text);
  if (source.trim().isEmpty) {
    throw const StructuredDataException('Пустой документ JSON.');
  }
  final Object? raw;
  try {
    raw = jsonDecode(source);
  } on FormatException catch (error) {
    throw StructuredDataException(
      'Некорректный JSON: ${error.message}.',
      cause: error,
    );
  }
  return _canonicalizeJson(raw);
}

Object? _canonicalizeJson(Object? value) {
  if (value is Map) {
    final map = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throw const StructuredDataException(
          'Ключи JSON-объекта должны быть строками.',
        );
      }
      map[key] = _canonicalizeJson(entry.value);
    }
    return map;
  }
  if (value is List) {
    return value.map(_canonicalizeJson).toList(growable: false);
  }
  return value;
}

String _encodeJson(Object? data, bool pretty) {
  try {
    final encoder = pretty
        ? const JsonEncoder.withIndent('  ')
        : const JsonEncoder();
    return encoder.convert(data);
  } catch (error) {
    throw StructuredDataException(
      'Не удалось сериализовать данные в JSON: $error',
      cause: error,
    );
  }
}

void _validateCanonical(Object? value, [String path = r'$']) {
  if (value == null || value is bool || value is String || value is int) {
    return;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw StructuredDataException(
        'Число $value в $path нельзя представить в JSON/YAML/XML/таблице.',
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _validateCanonical(value[i], '$path[$i]');
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is! String) {
        throw StructuredDataException(
          'Ключ $path должен быть строкой, получено: '
          '${entry.key.runtimeType}.',
        );
      }
      _validateCanonical(entry.value, '$path.${entry.key}');
    }
    return;
  }
  throw StructuredDataException(
    'Недопустимый тип значения в $path: ${value.runtimeType}. '
    'Допустимы null, bool, int, double, String, List, Map<String, …>.',
  );
}

Object? _decodeXlsx(
  List<int> bytes, {
  String? sheetName,
  required bool allSheets,
}) {
  final document = XlsxReader.read(bytes);
  if (document.sheets.isEmpty) {
    throw const StructuredDataException('В книге XLSX нет листов.');
  }
  if (allSheets) {
    return <String, Object?>{
      for (final sheet in document.sheets) sheet.name: sheet.rows,
    };
  }
  if (sheetName != null) {
    final selected = document.findSheet(sheetName);
    if (selected == null) {
      throw StructuredDataException(
        'Лист «$sheetName» не найден. Доступные листы: '
        '${document.sheets.map((s) => s.name).join(', ')}.',
      );
    }
    return selected.rows;
  }
  return document.sheets.first.rows;
}

List<List<Object?>> _asGrid(Object? value) {
  if (value is List<List<Object?>>) return value;
  if (value is List) {
    return value
        .map((row) => row is List ? row.cast<Object?>() : <Object?>[row])
        .toList(growable: false);
  }
  throw const StructuredDataException(
    'Ожидалась таблица (список строк) для табличного формата.',
  );
}

/// Преобразует каноническое значение в таблицу (строки клеток).
List<List<Object?>> _gridFromValue(Object? data) {
  if (data is List) {
    if (data.isEmpty) return <List<Object?>>[];
    final allMaps = data.every((item) => item is Map);
    if (allMaps) {
      return _recordsToGrid(data.cast<Map<Object?, Object?>>());
    }
    final allLists = data.every((item) => item is List);
    if (allLists) {
      return data
          .map((row) => (row as List).cast<Object?>().toList(growable: false))
          .toList(growable: false);
    }
    final allScalars = data.every((item) => item is! List && item is! Map);
    if (allScalars) {
      return data.map((item) => <Object?>[item]).toList(growable: false);
    }
    throw const StructuredDataException(
      'Массив нельзя представить таблицей: он должен состоять только из '
      'объектов, только из массивов или только из скаляров.',
    );
  }
  if (data is Map) {
    if (data.isEmpty) return <List<Object?>>[];
    final keys = data.keys.cast<String>().toList(growable: false);
    return <List<Object?>>[
      keys.cast<Object?>(),
      <Object?>[for (final key in keys) data[key]],
    ];
  }
  throw StructuredDataException(
    'Значение типа ${data.runtimeType} нельзя представить таблицей: '
    'нужен массив или объект.',
  );
}

List<List<Object?>> _recordsToGrid(List<Map<Object?, Object?>> records) {
  final headers = <String>[];
  final seen = <String>{};
  for (final record in records) {
    for (final key in record.keys) {
      final name = key.toString();
      if (seen.add(name)) headers.add(name);
    }
  }
  if (headers.isEmpty) return <List<Object?>>[];
  final rows = <List<Object?>>[headers.cast<Object?>()];
  for (final record in records) {
    rows.add(<Object?>[
      for (final header in headers)
        record.containsKey(header) ? record[header] : null,
    ]);
  }
  return rows;
}

/// Преобразует таблицу в массив объектов (первая строка — заголовки) или
/// оставляет массив массивов.
Object? _gridToTableValue(
  List<List<Object?>> grid, {
  required bool firstRowAsHeader,
}) {
  if (!firstRowAsHeader) {
    return grid
        .map((row) => row.cast<Object?>().toList(growable: false))
        .toList(growable: false);
  }
  if (grid.isEmpty) return <Object?>[];
  var maxColumns = 0;
  for (final row in grid) {
    if (row.length > maxColumns) maxColumns = row.length;
  }
  if (maxColumns == 0) return <Object?>[];
  final headerRow = grid.first;
  final used = <String>{};
  final headers = <String>[];
  for (var c = 0; c < maxColumns; c++) {
    final raw = c < headerRow.length
        ? DelimitedCodec.stringifyCell(headerRow[c]).trim()
        : '';
    final base = raw.isEmpty ? 'column_${c + 1}' : raw;
    var candidate = base;
    var suffix = 2;
    while (!used.add(candidate)) {
      candidate = '${base}_$suffix';
      suffix++;
    }
    headers.add(candidate);
  }
  final records = <Object?>[];
  for (var r = 1; r < grid.length; r++) {
    final row = grid[r];
    final record = <String, Object?>{};
    for (var c = 0; c < headers.length; c++) {
      record[headers[c]] = c < row.length ? row[c] : null;
    }
    records.add(record);
  }
  return records;
}

bool _isSheetDictionary(Map<String, Object?> map) {
  if (map.isEmpty) return false;
  for (final value in map.values) {
    if (value is! List) return false;
    if (value.isEmpty) continue;
    final allMaps = value.every((item) => item is Map);
    final allLists = value.every((item) => item is List);
    if (!allMaps && !allLists) return false;
  }
  return true;
}

Object? _xlsxCellValue(Object? value) {
  if (value == null ||
      value is String ||
      value is bool ||
      value is int ||
      value is double) {
    return value;
  }
  return DelimitedCodec.stringifyCell(value);
}

List<List<Object?>> _gridForXlsx(Object? data) {
  final grid = _gridFromValue(data);
  return grid
      .map((row) => row.map<Object?>(_xlsxCellValue).toList(growable: false))
      .toList(growable: false);
}

Uint8List _encodeXlsx(Object? data, {String? sheetName}) {
  _validateCanonical(data);
  final sheets = <XlsxSheet>[];
  final sheetMap = data is Map ? data.cast<String, Object?>() : null;
  if (sheetMap != null && _isSheetDictionary(sheetMap)) {
    for (final entry in sheetMap.entries) {
      sheets.add(XlsxSheet(name: entry.key, rows: _gridForXlsx(entry.value)));
    }
  } else {
    sheets.add(
      XlsxSheet(name: sheetName ?? 'Sheet1', rows: _gridForXlsx(data)),
    );
  }
  if (sheets.isEmpty) {
    sheets.add(const XlsxSheet(name: 'Sheet1', rows: <List<Object?>>[]));
  }
  try {
    return XlsxWriter.write(sheets: sheets);
  } on StructuredDataException {
    rethrow;
  } catch (error) {
    throw StructuredDataException(
      'Не удалось сформировать XLSX: $error',
      cause: error,
    );
  }
}
