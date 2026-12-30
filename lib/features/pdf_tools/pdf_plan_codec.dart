import '../../core/error/app_exception.dart';
import '../../engines/pdf/pdf_engine.dart';

/// Диапазон страниц для задания разбиения PDF (страницы 0-based).
class PdfPageRangeSelection {
  const PdfPageRangeSelection({required this.label, required this.pages});

  final String label;
  final List<int> pages;
}

final RegExp _pageRangePattern = RegExp(
  r'^(\d+|end|конец)?\s*-\s*(\d+|end|конец)?$',
);

/// Конечная точка диапазона: число (с 1) либо ключевое слово `End`/`конец`,
/// означающее последнюю страницу документа.
int? _parsePageRangeEndpoint(String raw, int pageCount) {
  final value = raw.trim().toLowerCase();
  if (value == 'end' || value == 'конец') return pageCount;
  return int.tryParse(value);
}

/// Разбор строки диапазонов вида `1-3, 5, 8-` (нумерация страниц с 1).
///
/// Вместо номера конечной страницы допускается ключевое слово `End`/`конец`
/// (без учёта регистра): `11-End` равносильно `11-` (до последней страницы).
/// Возвращает список выборок с человекочитаемыми метками для имён файлов.
/// Пустые фрагменты между запятыми игнорируются; выход за пределы документа —
/// ошибка [EngineException].
List<PdfPageRangeSelection> parsePdfPageRanges(String raw, int pageCount) {
  if (pageCount <= 0) {
    throw const EngineException('PDF не содержит страниц для разбиения.');
  }
  final tokens = raw
      .split(RegExp(r'[,;]+'))
      .map((token) => token.trim())
      .where((token) => token.isNotEmpty)
      .toList(growable: false);
  if (tokens.isEmpty) {
    throw const EngineException(
      'Укажите диапазоны страниц, например: 1-3, 5, 8-10.',
    );
  }
  final result = <PdfPageRangeSelection>[];
  final seenLabels = <String>{};
  var counter = 1;
  for (final token in tokens) {
    final normalized = token
        .replaceAll('–', '-')
        .replaceAll('—', '-')
        .trim()
        .toLowerCase();
    final match = _pageRangePattern.firstMatch(normalized);
    int start;
    int end;
    if (match != null) {
      final leftRaw = match.group(1);
      final rightRaw = match.group(2);
      if (leftRaw == null && rightRaw == null) {
        throw EngineException('Некорректный диапазон страниц: «$token».');
      }
      start = leftRaw == null
          ? 1
          : (_parsePageRangeEndpoint(leftRaw, pageCount) ?? -1);
      end = rightRaw == null
          ? pageCount
          : (_parsePageRangeEndpoint(rightRaw, pageCount) ?? -1);
      if (start < 1 || end < 1) {
        throw EngineException('Некорректный диапазон страниц: «$token».');
      }
      if (start > end) {
        throw EngineException('Начало диапазона больше конца: «$token».');
      }
    } else {
      final page = _parsePageRangeEndpoint(normalized, pageCount);
      if (page == null) {
        throw EngineException(
          'Не удалось разобрать диапазон «$token». Используйте 1-3, 5, 8- '
          'или 8-End.',
        );
      }
      start = page;
      end = page;
    }
    if (start < 1 || end < 1) {
      throw EngineException('Страницы нумеруются с 1: «$token».');
    }
    if (start > pageCount || end > pageCount) {
      throw EngineException(
        'Диапазон «$token» выходит за пределы PDF ($pageCount стр.).',
      );
    }
    final pages = <int>[for (var page = start; page <= end; page++) page - 1];
    final label = start == end ? '$start' : '$start-$end';
    var uniqueLabel = label;
    if (!seenLabels.add(uniqueLabel)) {
      uniqueLabel = '${label}_$counter';
      while (!seenLabels.add(uniqueLabel)) {
        counter++;
        uniqueLabel = '${label}_$counter';
      }
    }
    counter++;
    result.add(PdfPageRangeSelection(label: uniqueLabel, pages: pages));
  }
  return result;
}

/// Преобразование описания плана страниц из JSON задания в [PdfPagePlanItem].
List<PdfPagePlanItem> parsePdfPagePlan(List<dynamic> rawPlan) {
  if (rawPlan.isEmpty) {
    throw const EngineException('План страниц пуст.');
  }
  final items = <PdfPagePlanItem>[];
  for (var index = 0; index < rawPlan.length; index++) {
    final raw = rawPlan[index];
    if (raw is! Map) {
      throw EngineException('Пункт плана №${index + 1} должен быть объектом.');
    }
    final position = index + 1;
    final sourceRaw = raw['sourcePage'];
    int? sourcePage;
    if (sourceRaw != null) {
      if (sourceRaw is num) {
        sourcePage = sourceRaw.toInt();
      } else {
        sourcePage = int.tryParse('$sourceRaw');
      }
      if (sourcePage == null || sourcePage < 0) {
        throw EngineException(
          'Пункт плана №$position: некорректный номер исходной страницы.',
        );
      }
    }
    final rotation = _intField(raw['rotation'], 0, 'поворот', position);
    if (rotation % 90 != 0) {
      throw EngineException(
        'Пункт плана №$position: поворот должен быть кратен 90°.',
      );
    }
    final autoTrim = raw['autoTrim'] == true;
    PdfMargins? crop;
    final cropRaw = raw['crop'];
    if (cropRaw is Map) {
      double margin(String key, String label) =>
          _doubleField(cropRaw[key], 0, label, position);
      final left = margin('left', 'левое поле');
      final top = margin('top', 'верхнее поле');
      final right = margin('right', 'правое поле');
      final bottom = margin('bottom', 'нижнее поле');
      if (left < 0 || top < 0 || right < 0 || bottom < 0) {
        throw EngineException(
          'Пункт плана №$position: поля обрезки не могут быть отрицательными.',
        );
      }
      if (left > 0 || top > 0 || right > 0 || bottom > 0) {
        crop = PdfMargins(left: left, top: top, right: right, bottom: bottom);
      }
    }
    PdfTargetSize? normalize;
    final normalizeRaw = raw['normalize'];
    if (normalizeRaw is Map) {
      final width = _doubleField(
        normalizeRaw['width'],
        0,
        'ширина нормализации',
        position,
      );
      final height = _doubleField(
        normalizeRaw['height'],
        0,
        'высота нормализации',
        position,
      );
      if (width <= 0 || height <= 0) {
        throw EngineException(
          'Пункт плана №$position: размер нормализации должен быть больше нуля.',
        );
      }
      normalize = PdfTargetSize(width, height);
    }
    double blankWidth = 595.28;
    double blankHeight = 841.89;
    final blankRaw = raw['blankSize'];
    if (blankRaw is Map) {
      blankWidth = _doubleField(
        blankRaw['width'],
        595.28,
        'ширина пустой страницы',
        position,
      );
      blankHeight = _doubleField(
        blankRaw['height'],
        841.89,
        'высота пустой страницы',
        position,
      );
      if (blankWidth <= 0 || blankHeight <= 0) {
        throw EngineException(
          'Пункт плана №$position: размер пустой страницы должен быть больше нуля.',
        );
      }
    }
    final backgroundRaw = (raw['background'] ?? 'white')
        .toString()
        .trim()
        .toLowerCase();
    final background = switch (backgroundRaw) {
      'white' => PdfBackgroundStyle.white,
      'grid' => PdfBackgroundStyle.grid,
      'ruled' => PdfBackgroundStyle.ruled,
      _ => throw EngineException(
        'Пункт плана №$position: неизвестная подложка «$backgroundRaw» '
        '(допустимо white, grid, ruled).',
      ),
    };
    if (sourcePage == null) {
      items.add(
        PdfPagePlanItem.blank(
          size: PdfTargetSize(blankWidth, blankHeight),
          background: background,
          rotation: rotation,
        ),
      );
    } else {
      items.add(
        PdfPagePlanItem.source(
          sourcePage,
          rotation: rotation,
          crop: crop,
          autoTrim: autoTrim,
          normalize: normalize,
        ),
      );
    }
  }
  return items;
}

/// Сериализация [PdfPagePlanItem] в map для задания `pdf.pagePlan`.
Map<String, Object?> encodePdfPagePlanItem(PdfPagePlanItem item) {
  if (item.isBlank) {
    return <String, Object?>{
      'sourcePage': null,
      'rotation': item.rotation,
      'blankSize': <String, double>{
        'width': item.blankSize.width,
        'height': item.blankSize.height,
      },
      'background': item.background.name,
    };
  }
  return <String, Object?>{
    'sourcePage': item.sourcePage,
    'rotation': item.rotation,
    if (item.crop != null && !item.crop!.isZero)
      'crop': <String, double>{
        'left': item.crop!.left,
        'top': item.crop!.top,
        'right': item.crop!.right,
        'bottom': item.crop!.bottom,
      },
    if (item.autoTrim) 'autoTrim': true,
    if (item.normalize != null)
      'normalize': <String, double>{
        'width': item.normalize!.width,
        'height': item.normalize!.height,
      },
  };
}

/// Безопасный фрагмент имени файла из произвольной метки (QR, заголовок).
String pdfSafeFileSlug(String label, {int maxLength = 48}) {
  if (maxLength < 1) {
    throw ArgumentError.value(maxLength, 'maxLength', 'Должно быть > 0');
  }
  final cleaned = label
      .trim()
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]+'), '_')
      .replaceAll(RegExp(r'\s+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (cleaned.isEmpty) return 'part';
  if (cleaned.length <= maxLength) return cleaned;
  return cleaned.substring(0, maxLength).replaceAll(RegExp(r'_+$'), '');
}

int _intField(dynamic raw, int fallback, String label, int position) {
  if (raw == null) return fallback;
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  final parsed = int.tryParse('$raw'.trim());
  if (parsed == null) {
    throw EngineException('Пункт плана №$position: некорректный $label.');
  }
  return parsed;
}

double _doubleField(dynamic raw, double fallback, String label, int position) {
  if (raw == null) return fallback;
  if (raw is num) return raw.toDouble();
  final text = '$raw'.trim().replaceAll(',', '.');
  if (text.isEmpty) return fallback;
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite) {
    throw EngineException('Пункт плана №$position: некорректный $label.');
  }
  return parsed;
}
