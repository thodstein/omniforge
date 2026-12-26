/// Ошибка разбора/сериализации структурированных данных (JSON/YAML/XML/
/// CSV/TSV/XLSX). Сообщение — на русском, пригодно для показа пользователю и
/// журнала задания.
class StructuredDataException implements Exception {
  const StructuredDataException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}
