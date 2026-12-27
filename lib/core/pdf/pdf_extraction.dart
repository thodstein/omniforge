import 'dart:convert';
import 'dart:typed_data';

import '../../engines/pdf/pdf_engine.dart';
import '../ocr/csv_writer.dart';

/// Экспорт текста PDF в TXT/Markdown/HTML (чистый Dart, без движков).
///
/// Страницы разделяются form feed (`\f`) в сыром выводе движков (`mutool
/// draw -F txt`, PDFBox). Переводы строк нормализуются к LF, хвостовые пробелы
/// и пустые строки по краям страниц удаляются.
abstract final class PdfTextExport {
  /// Сообщение об отсутствии текстового слоя в PDF.
  static const String noTextLayerMessage =
      'В PDF не найден текстовый слой; используйте OCR (Searchable PDF).';

  /// Нормализованные непустые страницы текста (пустые страницы в середине
  /// сохраняются как пустые строки, хвостовые пустые страницы отбрасываются).
  static List<String> pagesOf(String rawText) {
    final normalized = rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final pages = <String>[
      for (final chunk in normalized.split('\f')) _normalizePage(chunk),
    ];
    while (pages.isNotEmpty && pages.last.isEmpty) {
      pages.removeLast();
    }
    return pages;
  }

  /// Есть ли в тексте хотя бы один непустой символ вне form feed.
  static bool hasText(String rawText) =>
      pagesOf(rawText).any((page) => page.trim().isNotEmpty);

  static String _normalizePage(String chunk) {
    final lines = chunk
        .split('\n')
        .map((line) {
          return line.replaceAll(RegExp(r'[ \t]+$'), '');
        })
        .toList(growable: false);
    var start = 0;
    var end = lines.length;
    while (start < end && lines[start].trim().isEmpty) {
      start++;
    }
    while (end > start && lines[end - 1].trim().isEmpty) {
      end--;
    }
    if (start >= end) return '';
    return lines.sublist(start, end).join('\n');
  }

  /// Полный текст: страницы разделены form feed на отдельной строке (`\n\f\n`).
  static String toPlainText(String rawText) {
    final pages = pagesOf(rawText);
    if (pages.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < pages.length; i++) {
      if (i > 0) buffer.write('\n\f\n');
      buffer.write(pages[i]);
    }
    buffer.write('\n');
    return buffer.toString();
  }

  /// Markdown: заголовок `# <title>` и страницы через `\n\n---\n\n`.
  static String toMarkdown(String rawText, {required String title}) {
    final pages = pagesOf(rawText);
    final heading = _singleLine(title, fallback: 'Документ');
    final buffer = StringBuffer()..writeln('# $heading');
    for (var i = 0; i < pages.length; i++) {
      if (i == 0) {
        buffer.writeln();
      } else {
        buffer
          ..writeln()
          ..writeln('---')
          ..writeln();
      }
      if (pages[i].isNotEmpty) {
        buffer.writeln(pages[i]);
      }
    }
    return buffer.toString();
  }

  /// Валидный HTML5 (UTF-8): заголовок, текст в `<pre>`, `<hr>` между
  /// страницами, всё текстовое содержимое экранировано.
  static String toHtml(String rawText, {required String title}) {
    final pages = pagesOf(rawText);
    final heading = _singleLine(title, fallback: 'Документ');
    final buffer = StringBuffer()
      ..writeln('<!doctype html>')
      ..writeln('<html lang="ru">')
      ..writeln('<head>')
      ..writeln('<meta charset="utf-8">')
      ..writeln('<title>${htmlEscape(heading)}</title>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln('<h1>${htmlEscape(heading)}</h1>');
    for (var i = 0; i < pages.length; i++) {
      if (i > 0) buffer.writeln('<hr>');
      if (pages[i].isNotEmpty) {
        buffer.writeln('<pre>${htmlEscape(pages[i])}</pre>');
      }
    }
    buffer
      ..writeln('</body>')
      ..writeln('</html>');
    return buffer.toString();
  }

  /// Экранирование текста для HTML (`&`, `<`, `>`, кавычки).
  static String htmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _singleLine(String value, {required String fallback}) {
    final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return normalized.isEmpty ? fallback : normalized;
  }
}

/// Строка извлечённой таблицы (без служебных колонок `page`/`row`).
class PdfTableRow {
  const PdfTableRow({
    required this.pageNumber,
    required this.rowNumber,
    required this.cells,
  });

  /// Номер страницы (1-based).
  final int pageNumber;

  /// Номер строки таблицы на странице (1-based, только строки с ≥2 колонками).
  final int rowNumber;

  final List<String> cells;
}

/// Результат эвристического извлечения таблиц из структурированного текста.
class PdfTableExtractionResult {
  const PdfTableExtractionResult({
    required this.columnCount,
    required this.rows,
    required this.tablePages,
  });

  static const PdfTableExtractionResult empty = PdfTableExtractionResult(
    columnCount: 0,
    rows: <PdfTableRow>[],
    tablePages: 0,
  );

  /// Максимальное число колонок (все строки выровнены по нему).
  final int columnCount;

  final List<PdfTableRow> rows;

  /// Число страниц, на которых найдены строки с двумя и более колонками.
  final int tablePages;

  bool get hasTables => rows.isNotEmpty && columnCount >= 2;

  int get rowCount => rows.length;

  int get tableCount => tablePages;

  /// Строки CSV: заголовок `page,row,column_1..column_N` и данные.
  ///
  /// Для пустого результата возвращает пустой список (файл не создаётся).
  List<List<String>> csvRows() {
    if (!hasTables) return const <List<String>>[];
    final header = <String>[
      'page',
      'row',
      for (var i = 1; i <= columnCount; i++) 'column_$i',
    ];
    return <List<String>>[
      header,
      for (final row in rows)
        <String>['${row.pageNumber}', '${row.rowNumber}', ...row.cells],
    ];
  }

  /// CSV по RFC 4180 (UTF-8 с BOM, разделитель — запятая, CRLF).
  ///
  /// Для пустого результата возвращает пустые байты.
  Uint8List toCsvBytes() =>
      hasTables ? CsvWriter.write(csvRows()) : Uint8List(0);

  String toCsv() => utf8.decode(toCsvBytes());
}

/// Эвристика извлечения таблиц PDF по координатам строк.
///
/// Строки структурированного текста группируются по `y` (допуск [yTolerance]),
/// затем внутри строки:
/// * текст одной строки разбивается на ячейки по двум и более пробелам/табу;
/// * отдельные текстовые фрагменты с одинаковым `y` считаются одной ячейкой,
///   если разрыв по `x` не превышает [columnGap], и разными колонками — если
///   разрыв больше порога.
///
/// Строка считается табличной, если в ней получилось ≥2 непустых ячеек.
/// Колонки выравниваются по максимуму в документе.
abstract final class PdfTableExtractor {
  static final RegExp _multiSpace = RegExp(r' {2,}');

  static PdfTableExtractionResult extract(
    PdfStructuredText structured, {
    double yTolerance = 3.0,
    double columnGap = 12.0,
  }) {
    if (yTolerance <= 0 || !yTolerance.isFinite) {
      throw ArgumentError.value(
        yTolerance,
        'yTolerance',
        'Допуск по вертикали должен быть положительным числом',
      );
    }
    if (columnGap <= 0 || !columnGap.isFinite) {
      throw ArgumentError.value(
        columnGap,
        'columnGap',
        'Порог разрыва колонок должен быть положительным числом',
      );
    }
    final collected = <PdfTableRow>[];
    var maxColumns = 0;
    var tablePages = 0;
    for (var pageIndex = 0; pageIndex < structured.pages.length; pageIndex++) {
      final page = structured.pages[pageIndex];
      final pageRows = _extractPage(
        page,
        yTolerance: yTolerance,
        columnGap: columnGap,
      );
      if (pageRows.isEmpty) continue;
      tablePages++;
      final pageNumber = page.pageIndex >= 0
          ? page.pageIndex + 1
          : pageIndex + 1;
      for (var rowIndex = 0; rowIndex < pageRows.length; rowIndex++) {
        final cells = pageRows[rowIndex];
        if (cells.length > maxColumns) maxColumns = cells.length;
        collected.add(
          PdfTableRow(
            pageNumber: pageNumber,
            rowNumber: rowIndex + 1,
            cells: cells,
          ),
        );
      }
    }
    if (collected.isEmpty || maxColumns < 2) {
      return PdfTableExtractionResult.empty;
    }
    final aligned = <PdfTableRow>[
      for (final row in collected)
        PdfTableRow(
          pageNumber: row.pageNumber,
          rowNumber: row.rowNumber,
          cells: List<String>.unmodifiable(<String>[
            ...row.cells,
            for (var i = row.cells.length; i < maxColumns; i++) '',
          ]),
        ),
    ];
    return PdfTableExtractionResult(
      columnCount: maxColumns,
      rows: List<PdfTableRow>.unmodifiable(aligned),
      tablePages: tablePages,
    );
  }

  static List<List<String>> _extractPage(
    PdfTextPage page, {
    required double yTolerance,
    required double columnGap,
  }) {
    final lines =
        page.lines
            .where((line) => line.text.trim().isNotEmpty)
            .toList(growable: false)
          ..sort((a, b) {
            final byY = a.y.compareTo(b.y);
            if (byY != 0) return byY;
            return a.x.compareTo(b.x);
          });
    if (lines.isEmpty) return const <List<String>>[];

    // Группировка строк по вертикали (среднее y группы как опорное).
    final groups = <List<PdfTextLine>>[];
    double? anchorY;
    for (final line in lines) {
      final anchor = anchorY;
      if (anchor == null || (line.y - anchor).abs() > yTolerance) {
        groups.add(<PdfTextLine>[line]);
        anchorY = line.y;
      } else {
        groups.last.add(line);
        final count = groups.last.length;
        anchorY = anchor + (line.y - anchor) / count;
      }
    }

    final rows = <List<String>>[];
    for (final group in groups) {
      final cells = _buildRowCells(group, columnGap);
      if (cells.length >= 2) rows.add(cells);
    }
    return rows;
  }

  static List<String> _buildRowCells(
    List<PdfTextLine> group,
    double columnGap,
  ) {
    final cells = <_RowCell>[];
    for (final line in group) {
      final text = line.text.replaceAll('\t', '  ').trim();
      if (text.isEmpty) continue;
      final total = text.length;
      final width = line.width.isFinite && line.width > 0 ? line.width : 0.0;
      final matches = _multiSpace.allMatches(text).toList(growable: false);
      if (matches.isEmpty) {
        cells.add(
          _RowCell(
            text: text,
            startX: line.x,
            endX: line.x + width,
            split: false,
          ),
        );
        continue;
      }
      var start = 0;
      void addSegment(int from, int to) {
        final part = text.substring(from, to).trim();
        if (part.isEmpty) return;
        final fromFraction = total == 0 ? 0.0 : from / total;
        final toFraction = total == 0 ? 1.0 : to / total;
        cells.add(
          _RowCell(
            text: part,
            startX: line.x + width * fromFraction,
            endX: line.x + width * toFraction,
            split: true,
          ),
        );
      }

      for (final match in matches) {
        addSegment(start, match.start);
        start = match.end;
      }
      addSegment(start, total);
    }
    if (cells.isEmpty) return const <String>[];
    cells.sort((a, b) {
      final byX = a.startX.compareTo(b.startX);
      if (byX != 0) return byX;
      return a.text.compareTo(b.text);
    });

    // Склеиваем близкие несplit-фрагменты (разрыв x ≤ columnGap), но не
    // трогаем ячейки, разделённые 2+ пробелами или разрывом > columnGap.
    final merged = <_RowCell>[];
    for (final cell in cells) {
      if (merged.isEmpty) {
        merged.add(cell);
        continue;
      }
      final previous = merged.last;
      final gap = cell.startX - previous.endX;
      if (!cell.split && !previous.split && gap <= columnGap) {
        merged[merged.length - 1] = _RowCell(
          text: '${previous.text} ${cell.text}',
          startX: previous.startX,
          endX: cell.endX > previous.endX ? cell.endX : previous.endX,
          split: false,
        );
      } else {
        merged.add(cell);
      }
    }
    return List<String>.unmodifiable(
      merged.map((cell) => cell.text.trim()).where((text) => text.isNotEmpty),
    );
  }
}

class _RowCell {
  const _RowCell({
    required this.text,
    required this.startX,
    required this.endX,
    required this.split,
  });

  final String text;
  final double startX;
  final double endX;

  /// Ячейка получена делением одной строки по 2+ пробелам (жёсткая граница).
  final bool split;
}
