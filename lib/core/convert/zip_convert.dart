import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

/// Ошибка чтения/записи ZIP при пакетной конвертации (`convert.zip`).
class ZipConvertException implements Exception {
  const ZipConvertException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Лимиты безопасности пакетной ZIP-конвертации.
abstract final class ZipConvertLimits {
  /// Максимум конвертируемых файлов в одном архиве.
  static const int maxEntries = 500;

  /// Максимум суммарного распакованного размера (512 МБ).
  static const int maxTotalUncompressedBytes = 512 * 1024 * 1024;

  /// Максимум размера входного ZIP-файла (512 МБ).
  static const int maxInputZipBytes = 512 * 1024 * 1024;

  /// Жёсткий предел записей (включая служебные) — защита от перебора.
  static const int maxRawEntries = 5000;
}

/// Файловая запись ZIP, подготовленная к конвертации.
class ZipConvertEntry {
  const ZipConvertEntry({required this.path, required this.bytes});

  /// Нормализованный относительный путь внутри архива (разделитель `/`).
  final String path;
  final Uint8List bytes;
}

/// Нормализует путь записи ZIP (прямые слэши, без `./` и пустых сегментов).
///
/// Возвращает `null` для небезопасных путей: абсолютных и с `..`.
String? normalizeZipEntryPath(String raw) {
  final value = raw.replaceAll('\\', '/');
  if (value.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(value)) {
    return null;
  }
  final segments = <String>[];
  for (final segment in value.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') return null;
    segments.add(segment);
  }
  if (segments.isEmpty) return null;
  return segments.join('/');
}

/// Служебные/скрытые записи, которые пропускаются: `__MACOSX` на любом
/// уровне и элементы с ведущей точкой (`.DS_Store`, `.git/...` и т.п.).
bool isIgnoredZipEntry(String path) {
  for (final segment in path.split('/')) {
    if (segment.isEmpty) continue;
    if (segment == '__MACOSX') return true;
    if (segment.startsWith('.')) return true;
  }
  return false;
}

/// Читает файловые записи ZIP-архива для конвертации.
///
/// Каталоги, `__MACOSX`, скрытые элементы и небезопасные пути (абсолютные,
/// с `..`) пропускаются. Лимиты [ZipConvertLimits] проверяются по заявленным
/// размерам до распаковки и по фактическим — при чтении. Пустой архив —
/// ошибка [ZipConvertException].
List<ZipConvertEntry> readZipConversionEntries(
  Uint8List zipBytes, {
  int maxEntries = ZipConvertLimits.maxEntries,
  int maxTotalUncompressedBytes = ZipConvertLimits.maxTotalUncompressedBytes,
}) {
  if (zipBytes.isEmpty) {
    throw const ZipConvertException('ZIP-архив пуст.');
  }
  if (zipBytes.length > ZipConvertLimits.maxInputZipBytes) {
    throw ZipConvertException(
      'ZIP-архив больше ${ZipConvertLimits.maxInputZipBytes ~/ (1024 * 1024)} МБ.',
    );
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zipBytes, verify: true);
  } on Object catch (error) {
    throw ZipConvertException('Не удалось прочитать ZIP-архив: $error');
  }
  if (archive.files.length > ZipConvertLimits.maxRawEntries) {
    throw ZipConvertException(
      'Слишком много записей в ZIP-архиве: ${archive.files.length} '
      '(лимит ${ZipConvertLimits.maxRawEntries}).',
    );
  }
  final candidates = <({String path, ArchiveFile file})>[];
  var totalDeclared = 0;
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final normalized = normalizeZipEntryPath(file.name);
    if (normalized == null) continue;
    if (isIgnoredZipEntry(normalized)) continue;
    candidates.add((path: normalized, file: file));
    totalDeclared += file.size;
    if (candidates.length > maxEntries) {
      throw ZipConvertException(
        'В ZIP-архиве слишком много файлов: ${candidates.length} '
        '(лимит $maxEntries).',
      );
    }
    if (totalDeclared > maxTotalUncompressedBytes) {
      throw ZipConvertException(
        'Распакованный размер ZIP превышает лимит '
        '${maxTotalUncompressedBytes ~/ (1024 * 1024)} МБ.',
      );
    }
  }
  if (candidates.isEmpty) {
    throw const ZipConvertException(
      'ZIP-архив не содержит файлов для конвертации.',
    );
  }
  final entries = <ZipConvertEntry>[];
  var totalActual = 0;
  for (final candidate in candidates) {
    final Uint8List bytes;
    try {
      bytes = candidate.file.readBytes() ?? Uint8List(0);
    } on Object catch (error) {
      throw ZipConvertException(
        'Не удалось распаковать «${candidate.path}»: $error',
      );
    }
    totalActual += bytes.length;
    if (totalActual > maxTotalUncompressedBytes) {
      throw ZipConvertException(
        'Распакованный размер ZIP превышает лимит '
        '${maxTotalUncompressedBytes ~/ (1024 * 1024)} МБ.',
      );
    }
    entries.add(ZipConvertEntry(path: candidate.path, bytes: bytes));
  }
  return entries;
}

/// Заменяет расширение записи ZIP на [targetFormat] (`docs/a.txt` → `docs/a.md`).
String addExtensionToZipPath(String entryPath, String targetFormat) {
  final extension = targetFormat.startsWith('.')
      ? targetFormat
      : '.$targetFormat';
  return p.posix.setExtension(entryPath, extension);
}

/// Собирает ZIP-архив из записей результатов с уникальными путями.
Uint8List buildZipBytes(Iterable<ZipConvertEntry> entries) {
  final archive = Archive();
  final used = <String>{};
  for (final entry in entries) {
    var path = normalizeZipEntryPath(entry.path) ?? 'file';
    final key = path.toLowerCase();
    if (used.contains(key)) {
      path = _uniqueZipPath(path, used);
    }
    used.add(path.toLowerCase());
    archive.add(ArchiveFile.bytes(path, entry.bytes));
  }
  return ZipEncoder().encodeBytes(archive);
}

String _uniqueZipPath(String desired, Set<String> usedLower) {
  final dir = p.posix.dirname(desired);
  final base = p.posix.basenameWithoutExtension(desired);
  final ext = p.posix.extension(desired);
  for (var counter = 2; counter <= 9999; counter++) {
    final name = '${base}_$counter$ext';
    final candidate = dir == '.' ? name : '$dir/$name';
    if (!usedLower.contains(candidate.toLowerCase())) return candidate;
  }
  throw ZipConvertException(
    'Не удалось подобрать уникальное имя для «$desired».',
  );
}
