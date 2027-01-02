import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../engines/pdf/pdf_engine.dart';
import '../process/cancellation.dart';

/// Проверяет, является ли страница PDF пустой (без текстового слоя и
/// заметных чернил на рендере 48 DPI).
///
/// [inkThreshold] — допустимое число «чернильных» пикселей (шаг выборки 2×2);
/// `null` — адаптивный порог `max(8, 0.0006 × площадь)`.
Future<bool> isPdfPageBlank(
  PdfEngine engine,
  File source,
  int pageIndex,
  Directory work, {
  String? password,
  CancellationToken? cancel,
  int? inkThreshold,
}) async {
  final text = await engine.extractText(
    source,
    password: password,
    pageIndex: pageIndex,
    cancel: cancel,
  );
  if (text.replaceAll(RegExp(r'[\s\f]+'), '').isNotEmpty) return false;
  final png = File(p.join(work.path, 'blank_$pageIndex.png'));
  await engine.renderPage(
    source,
    pageIndex,
    png,
    dpi: 48,
    password: password,
    cancel: cancel,
  );
  final image = img.decodePng(await png.readAsBytes());
  if (image == null) return false;
  final threshold =
      inkThreshold ??
      math.max(8, (image.width * image.height * 0.0006).round());
  var ink = 0;
  for (var y = 0; y < image.height; y += 2) {
    for (var x = 0; x < image.width; x += 2) {
      final pixel = image.getPixel(x, y);
      final luma = 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
      if (luma < 235) {
        ink++;
        if (ink > threshold) return false;
      }
    }
  }
  return true;
}

/* ------------------------------------------------------- доступность */

/// Замечание структурной проверки доступности PDF.
class PdfAccessibilityFinding {
  const PdfAccessibilityFinding({
    required this.code,
    required this.severity,
    required this.message,
  });

  /// Машиночитаемый код замечания (`not_tagged`, `no_lang`, …).
  final String code;

  /// Степень важности: `error`, `warning` или `info`.
  final String severity;

  /// Пояснение на русском.
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'severity': severity,
    'message': message,
  };
}

/// Структурный отчёт доступности PDF (не сертификация PDF/UA/WCAG).
class PdfAccessibilityReport {
  const PdfAccessibilityReport({
    required this.pages,
    required this.tagged,
    required this.hasMarkInfo,
    required this.markedTrue,
    required this.hasLang,
    required this.lang,
    required this.hasStructTree,
    required this.hasTitle,
    required this.title,
    required this.altTextsCount,
    required this.hasDisplayDocTitle,
    required this.hasTabsStructure,
    required this.bookmarks,
    required this.textPages,
    required this.scannedPages,
    required this.score,
    required this.findings,
  });

  final int pages;

  /// Присутствуют `/MarkInfo` и `/Marked true`.
  final bool tagged;
  final bool hasMarkInfo;
  final bool markedTrue;
  final bool hasLang;
  final String? lang;
  final bool hasStructTree;
  final bool hasTitle;
  final String? title;
  final int altTextsCount;
  final bool hasDisplayDocTitle;
  final bool hasTabsStructure;
  final int bookmarks;
  final int textPages;
  final int scannedPages;

  /// Скромная структурная оценка 0…100.
  final int score;
  final List<PdfAccessibilityFinding> findings;

  /// Сериализация отчёта для `<base>_accessibility.json`.
  Map<String, Object?> toJson({required String sourceName}) =>
      <String, Object?>{
        'format': 1,
        'kind': 'pdf.accessibility',
        'source': sourceName,
        'disclaimer':
            'Структурная оценка доступности по признакам PDF, не сертификация '
            'PDF/UA или WCAG.',
        'pages': pages,
        'score': score,
        'tagged': tagged,
        'mark_info': hasMarkInfo,
        'marked_true': markedTrue,
        'has_struct_tree': hasStructTree,
        'has_lang': hasLang,
        'lang': lang,
        'has_title': hasTitle,
        'title': title,
        'alt_texts_count': altTextsCount,
        'has_display_doc_title': hasDisplayDocTitle,
        'has_tabs_structure': hasTabsStructure,
        'bookmarks': bookmarks,
        'text_pages': textPages,
        'scanned_pages': scannedPages,
        'findings': findings.map((finding) => finding.toJson()).toList(),
      };
}

/// Анализ структурных признаков доступности PDF.
abstract final class PdfAccessibilityAnalyzer {
  static PdfAccessibilityReport analyze({
    required Uint8List pdfBytes,
    required PdfMetadata metadata,
    required List<PdfOutlineItem> outlines,
    required PdfStructuredText structured,
    required int pageCount,
  }) {
    final searchText = _collectSearchableText(pdfBytes);
    final hasMarkInfo = RegExp(r'/MarkInfo\b').hasMatch(searchText);
    final markedTrue = RegExp(r'/Marked\s+true\b').hasMatch(searchText);
    final tagged = hasMarkInfo && markedTrue;
    final hasStructTree = RegExp(r'/StructTreeRoot\b').hasMatch(searchText);
    final lang = _extractLang(searchText);
    final hasLang = lang != null;
    final title = _nonEmpty(metadata.title);
    final hasTitle = title != null;
    final altTextsCount = RegExp(r'/Alt\b\s*(?:\(|<)')
        .allMatches(searchText)
        .length;
    final hasDisplayDocTitle = RegExp(r'/DisplayDocTitle\s+true\b')
        .hasMatch(searchText);
    final hasTabsStructure = RegExp(r'/Tabs\s*/S\b').hasMatch(searchText);
    final bookmarks = _countOutlines(outlines);

    final pages = math.max(0, pageCount);
    final textPageIndices = <int>{};
    for (final page in structured.pages) {
      if (page.pageIndex < 0 || (pages > 0 && page.pageIndex >= pages)) {
        continue;
      }
      final hasText = page.lines.any(
        (line) => line.text.replaceAll(RegExp(r'\s+'), '').isNotEmpty,
      );
      if (hasText) textPageIndices.add(page.pageIndex);
    }
    final textPages = pages == 0
        ? textPageIndices.length
        : math.min(textPageIndices.length, pages);
    final scannedPages = pages == 0 ? 0 : pages - textPages;

    var score = 0;
    if (tagged) score += 20;
    if (hasStructTree) score += 15;
    if (hasLang) score += 10;
    if (hasTitle) score += 10;
    if (bookmarks > 0) score += 10;
    if (pages > 0) score += ((textPages / pages) * 20).round();
    if (altTextsCount > 0) score += 5;
    if (hasDisplayDocTitle) score += 5;
    if (hasTabsStructure) score += 5;
    score = score.clamp(0, 100);

    final findings = <PdfAccessibilityFinding>[];
    if (!tagged) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'not_tagged',
          severity: 'error',
          message:
              'Документ не размечен как тегированный: отсутствует '
              '/MarkInfo /Marked true.',
        ),
      );
    }
    if (!hasStructTree) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_struct_tree',
          severity: 'error',
          message: 'Отсутствует дерево структуры /StructTreeRoot.',
        ),
      );
    }
    if (!hasLang) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_lang',
          severity: 'warning',
          message: 'Не указан язык документа (/Lang).',
        ),
      );
    }
    if (!hasTitle) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_title',
          severity: 'warning',
          message: 'Не задан заголовок документа (Title в метаданных).',
        ),
      );
    }
    if (bookmarks == 0) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_bookmarks',
          severity: 'warning',
          message: 'В документе нет закладок (оглавления).',
        ),
      );
    }
    if (scannedPages > 0) {
      findings.add(
        PdfAccessibilityFinding(
          code: 'scanned_pages',
          severity: scannedPages == pages ? 'error' : 'warning',
          message:
              'Страниц без текстового слоя: $scannedPages из $pages — '
              'доступность ограничена (требуется OCR).',
        ),
      );
    }
    if (altTextsCount == 0) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_alt_text',
          severity: 'warning',
          message:
              'Не найдены альтернативные описания (/Alt) для изображений и '
              'формул.',
        ),
      );
    }
    if (!hasDisplayDocTitle) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_display_doc_title',
          severity: 'info',
          message:
              'Не включён показ заголовка документа в заголовке окна '
              '(/DisplayDocTitle).',
        ),
      );
    }
    if (!hasTabsStructure) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'no_tabs_structure',
          severity: 'info',
          message: 'Не задан порядок обхода структуры (/Tabs /S).',
        ),
      );
    }
    if (!findings.any(
      (finding) => finding.severity == 'error' || finding.severity == 'warning',
    )) {
      findings.add(
        const PdfAccessibilityFinding(
          code: 'structure_ok',
          severity: 'info',
          message: 'Основные структурные признаки доступности присутствуют.',
        ),
      );
    }
    return PdfAccessibilityReport(
      pages: pages,
      tagged: tagged,
      hasMarkInfo: hasMarkInfo,
      markedTrue: markedTrue,
      hasLang: hasLang,
      lang: lang,
      hasStructTree: hasStructTree,
      hasTitle: hasTitle,
      title: title,
      altTextsCount: altTextsCount,
      hasDisplayDocTitle: hasDisplayDocTitle,
      hasTabsStructure: hasTabsStructure,
      bookmarks: bookmarks,
      textPages: textPages,
      scannedPages: scannedPages,
      score: score,
      findings: List<PdfAccessibilityFinding>.unmodifiable(findings),
    );
  }

  /// Собирает текст PDF и распакованные объектные потоки `/ObjStm` для
  /// структурного поиска признаков доступности.
  static String _collectSearchableText(Uint8List pdfBytes) {
    final raw = latin1.decode(pdfBytes, allowInvalid: true);
    final buffer = StringBuffer(raw);
    for (final match in RegExp(r'/Type\s*/ObjStm\b').allMatches(raw)) {
      final dictStart = raw.lastIndexOf('<<', match.start);
      if (dictStart < 0) continue;
      final streamIndex = raw.indexOf('stream', match.end);
      if (streamIndex < 0 || streamIndex - match.end > 4096) continue;
      final dictSlice = raw.substring(dictStart, streamIndex);
      if (!RegExp(r'/FlateDecode\b').hasMatch(dictSlice)) continue;
      if (RegExp(r'/Filter\b').hasMatch(dictSlice) &&
          !RegExp(r'/FlateDecode\b').hasMatch(dictSlice)) {
        continue;
      }
      final lengthMatch = RegExp(r'/Length\s+(\d+)').firstMatch(dictSlice);
      if (lengthMatch == null) continue;
      final length = int.parse(lengthMatch.group(1)!);
      var streamStart = streamIndex + 'stream'.length;
      if (streamStart >= raw.length) continue;
      if (raw.codeUnitAt(streamStart) == 0x0D) streamStart++;
      if (streamStart < raw.length && raw.codeUnitAt(streamStart) == 0x0A) {
        streamStart++;
      }
      if (length <= 0 || streamStart + length > raw.length) continue;
      final compressed = Uint8List.fromList(
        raw
            .substring(streamStart, streamStart + length)
            .codeUnits
            .map((code) => code & 0xFF)
            .toList(growable: false),
      );
      try {
        final decoded = ZLibDecoder().convert(compressed);
        buffer
          ..write('\n')
          ..write(latin1.decode(decoded, allowInvalid: true));
      } on Object {
        // Повреждённый объектный поток пропускаем: структурный анализ
        // продолжается по остальным данным PDF.
        continue;
      }
    }
    return buffer.toString();
  }

  static String? _extractLang(String text) {
    final match = RegExp(
      r'/Lang\s*(?:\(((?:\\.|[^\\()])*)\)|<([0-9A-Fa-f\s]+)>)',
    ).firstMatch(text);
    if (match == null) return null;
    final literal = match.group(1);
    if (literal != null) {
      final decoded = _decodePdfLiteral(literal).trim();
      return decoded.isEmpty ? null : decoded;
    }
    final hex = match.group(2)!.replaceAll(RegExp(r'\s+'), '');
    if (hex.isEmpty || hex.length.isOdd) return null;
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      final byte = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (byte == null) return null;
      bytes.add(byte);
    }
    final decoded = _decodePdfTextBytes(bytes).trim();
    return decoded.isEmpty ? null : decoded;
  }

  static String _decodePdfLiteral(String value) {
    final bytes = <int>[];
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code != 0x5C || i + 1 >= value.length) {
        bytes.add(code & 0xFF);
        continue;
      }
      final next = value.codeUnitAt(++i);
      switch (next) {
        case 0x6E:
          bytes.add(0x0A);
        case 0x72:
          bytes.add(0x0D);
        case 0x74:
          bytes.add(0x09);
        case 0x62:
          bytes.add(0x08);
        case 0x66:
          bytes.add(0x0C);
        case 0x28:
        case 0x29:
        case 0x5C:
          bytes.add(next);
        default:
          if (next >= 0x30 && next <= 0x37) {
            var octal = next - 0x30;
            for (var j = 0; j < 2 && i + 1 < value.length; j++) {
              final digit = value.codeUnitAt(i + 1);
              if (digit < 0x30 || digit > 0x37) break;
              octal = octal * 8 + (digit - 0x30);
              i++;
            }
            bytes.add(octal & 0xFF);
          } else {
            bytes.add(next & 0xFF);
          }
      }
    }
    return _decodePdfTextBytes(bytes);
  }

  static String _decodePdfTextBytes(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    return latin1.decode(bytes, allowInvalid: true);
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static int _countOutlines(List<PdfOutlineItem> items) {
    var count = 0;
    for (final item in items) {
      count += 1 + _countOutlines(item.children);
    }
    return count;
  }
}

/* -------------------------------------------------------- автоповорот */

/// Решение детектора автоповорота по одной странице.
class PdfAutoRotateDecision {
  const PdfAutoRotateDecision({
    required this.pageIndex,
    required this.rotation,
    required this.verticalLines,
    required this.totalLines,
    required this.reason,
  });

  /// 0-based индекс страницы.
  final int pageIndex;

  /// Дополнительный поворот по часовой стрелке: 0, 90 или 270.
  final int rotation;

  /// Число вертикальных текстовых строк.
  final int verticalLines;

  /// Всего непустых текстовых строк на странице.
  final int totalLines;

  /// Причина решения: `no_text`, `horizontal`, `vertical_left`,
  /// `vertical_right`.
  final String reason;
}

/// Эвристический детектор ориентации страниц PDF по геометрии текстовых строк.
///
/// Если большинство непустых строк страницы вытянуты по вертикали
/// (`height > width × 1.2`), страница повёрнута на 90° относительно
/// отображаемой ориентации. Направление выбирается по положению верхней
/// вертикальной строки: в левой половине — поворот по часовой стрелке 90°,
/// в правой — 270°. Страницы без текстового слоя не поворачиваются.
abstract final class PdfAutoRotateDetector {
  static const double verticalAspectRatio = 1.2;
  static const double majorityThreshold = 0.6;

  static List<PdfAutoRotateDecision> detect({
    required List<PdfPageGeometry> geometries,
    required PdfStructuredText structured,
  }) {
    final linesByPage = <int, List<PdfTextLine>>{};
    for (final page in structured.pages) {
      for (final line in page.lines) {
        if (line.text.trim().isEmpty) continue;
        linesByPage
            .putIfAbsent(line.pageIndex, () => <PdfTextLine>[])
            .add(line);
      }
    }
    final widthsByPage = <int, double>{
      for (final page in structured.pages)
        if (page.width > 0) page.pageIndex: page.width,
    };
    final decisions = <PdfAutoRotateDecision>[];
    for (var index = 0; index < geometries.length; index++) {
      final geometry = geometries[index];
      final lines = linesByPage[index] ?? const <PdfTextLine>[];
      final pageWidth = widthsByPage[index] ?? geometry.width;
      decisions.add(_detectPage(index, lines, pageWidth));
    }
    return decisions;
  }

  static PdfAutoRotateDecision _detectPage(
    int pageIndex,
    List<PdfTextLine> lines,
    double pageWidth,
  ) {
    final total = lines.length;
    if (total == 0) {
      return PdfAutoRotateDecision(
        pageIndex: pageIndex,
        rotation: 0,
        verticalLines: 0,
        totalLines: 0,
        reason: 'no_text',
      );
    }
    final vertical = lines
        .where(
          (line) =>
              line.height > 0 &&
              line.width >= 0 &&
              line.height > line.width * verticalAspectRatio,
        )
        .toList(growable: false);
    if (vertical.length / total < majorityThreshold) {
      return PdfAutoRotateDecision(
        pageIndex: pageIndex,
        rotation: 0,
        verticalLines: vertical.length,
        totalLines: total,
        reason: 'horizontal',
      );
    }
    final anchor = vertical.reduce((a, b) {
      if (a.y != b.y) return a.y < b.y ? a : b;
      return a.x <= b.x ? a : b;
    });
    final anchorCenterX = anchor.x + anchor.width / 2;
    final rotation = pageWidth > 0 && anchorCenterX > pageWidth / 2 ? 270 : 90;
    return PdfAutoRotateDecision(
      pageIndex: pageIndex,
      rotation: rotation,
      verticalLines: vertical.length,
      totalLines: total,
      reason: rotation == 90 ? 'vertical_left' : 'vertical_right',
    );
  }
}
