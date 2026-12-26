// Модели хранилища OCR-документов и результатов полнотекстового поиска.
//
// Используются методами AppDatabase (upsertOcrDocument, searchOcrDocuments,
// listOcrEntities) и не зависят от Drift-таблиц.

/// Страница OCR-документа для сохранения в `ocr_pages`.
class OcrPageRecord {
  const OcrPageRecord({
    required this.pageNo,
    required this.width,
    required this.height,
    required this.text,
    this.confidence,
  });

  /// Номер страницы (1-based или 0-based — задаёт вызывающий код).
  final int pageNo;

  /// Размеры страницы в пикселях.
  final int width;
  final int height;

  /// Распознанный текст страницы.
  final String text;

  /// Средняя уверенность OCR страницы (0..1), если известна.
  final double? confidence;
}

/// Текстовая строка/блок OCR с ограничивающим прямоугольником.
class OcrBlockRecord {
  const OcrBlockRecord({
    required this.pageNo,
    required this.lineNo,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.text,
    this.score = 0,
  });

  final int pageNo;
  final int lineNo;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final String text;
  final double score;
}

/// Извлечённый реквизит (ИНН, сумма, дата, организация и т.п.).
class OcrEntityRecord {
  const OcrEntityRecord({
    this.id,
    this.docId,
    this.pageNo,
    required this.kind,
    required this.value,
    this.normalized,
    this.context,
    this.confidence,
  });

  /// Идентификатор записи БД (заполняется при чтении из `ocr_entities`).
  final int? id;

  /// Идентификатор документа (заполняется при чтении из `ocr_entities`).
  final int? docId;

  final int? pageNo;

  /// Тип реквизита (`inn`, `ogrn`, `snils`, `kpp`, `bik`, `account`, `date`,
  /// `amount`, `contract`, `org`, `fio` и т.п.).
  final String kind;

  /// Исходное текстовое значение.
  final String value;

  /// Нормализованное значение (например, цифры без разделителей).
  final String? normalized;

  /// Окружающий фрагмент текста.
  final String? context;

  /// Уверенность извлечения (0..1).
  final double? confidence;
}

/// Попадание полнотекстового поиска по OCR-документам.
class OcrSearchHit {
  const OcrSearchHit({
    required this.id,
    required this.path,
    required this.title,
    required this.snippet,
    required this.rank,
  });

  /// Идентификатор `ocr_documents.id`.
  final int id;

  /// Путь к исходному документу.
  final String path;

  /// Заголовок документа, если задан.
  final String? title;

  /// Фрагмент нормализованного текста с подсветкой `[термин]`.
  final String snippet;

  /// Оценка релевантности `bm25(ocr_fts)` (чем меньше, тем релевантнее).
  final double rank;
}
