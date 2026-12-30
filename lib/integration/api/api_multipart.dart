import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/logging/app_logger.dart';
import 'api_models.dart';

/// Максимальное число частей одного multipart-запроса.
const int kMaxApiMultipartParts = 256;

/// Максимальное число файлов в одном multipart-запросе.
const int kMaxApiMultipartFiles = 100;

const Uuid _uploadUuid = Uuid();

/// Загруженный через `multipart/form-data` файл, сохранённый во временный
/// каталог загрузок API.
class ApiUploadedFile {
  const ApiUploadedFile({
    required this.field,
    required this.fileName,
    required this.path,
    required this.sizeBytes,
  });

  /// Имя поля формы, к которому был привязан файл.
  final String field;

  /// Безопасное имя файла после очистки (без каталогов и спецсимволов).
  final String fileName;

  /// Нормализованный абсолютный путь к сохранённому файлу.
  final String path;

  /// Фактический размер сохранённого файла в байтах.
  final int sizeBytes;
}

/// Результат разбора `multipart/form-data`.
class ApiMultipartResult {
  const ApiMultipartResult({
    required this.fields,
    required this.files,
    required this.uploadDirectory,
  });

  /// Текстовые поля формы (поддержаны повторяющиеся поля и вложенность
  /// `field[key]` / `field.sub`).
  final Map<String, Object?> fields;

  /// Сохранённые файлы в порядке следования частей запроса.
  final List<ApiUploadedFile> files;

  /// Каталог временных загрузок запроса (`null`, если файлов не было).
  final Directory? uploadDirectory;
}

/// Является ли `Content-Type` запроса `multipart/form-data`.
bool isMultipartFormDataContentType(String? contentTypeHeader) {
  if (contentTypeHeader == null) return false;
  final media = contentTypeHeader.split(';').first.trim().toLowerCase();
  return media == 'multipart/form-data';
}

/// Извлекает параметр `boundary` из заголовка `Content-Type`.
///
/// Возвращает `null`, если тип не `multipart/form-data` или boundary
/// отсутствует/некорректен.
String? extractMultipartBoundary(String? contentTypeHeader) {
  if (contentTypeHeader == null) return null;
  final segments = _splitHeaderParameters(contentTypeHeader);
  if (segments.isEmpty) return null;
  if (segments.first.trim().toLowerCase() != 'multipart/form-data') {
    return null;
  }
  for (var i = 1; i < segments.length; i++) {
    final segment = segments[i];
    final eq = segment.indexOf('=');
    if (eq <= 0) continue;
    final key = segment.substring(0, eq).trim().toLowerCase();
    if (key != 'boundary') continue;
    var value = segment.substring(eq + 1).trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = _unquoteHeaderValue(value);
    }
    if (value.isEmpty || value.length > 200) return null;
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7F) return null;
    }
    return value;
  }
  return null;
}

/// Очищает имя загружаемого файла: убирает каталоги (`../`, `..\`),
/// управляющие символы, недопустимые в Windows символы и зарезервированные
/// имена устройств. Гарантирует непустое безопасное имя с расширением.
String sanitizeUploadFileName(String? raw, {required int index}) {
  var name = (raw ?? '').replaceAll('\\', '/');
  final slash = name.lastIndexOf('/');
  if (slash >= 0) name = name.substring(slash + 1);
  name = name.replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"|?*]'), '_').trim();
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'file_$index';
  }
  if (name.startsWith('.')) name = 'file_${index}_$name';
  final extension = p.extension(name);
  if (name.length > 120) {
    final stem = p.basenameWithoutExtension(name);
    final maxStem = 120 - extension.length;
    name = maxStem > 0
        ? '${stem.substring(0, maxStem)}$extension'
        : name.substring(0, 120);
  }
  final stemLower = p.basenameWithoutExtension(name).toLowerCase();
  const reservedNames = <String>{
    'con',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };
  if (reservedNames.contains(stemLower)) {
    name = 'file_${index}_$name';
  }
  return name;
}

/// Потоково разбирает тело `multipart/form-data` в [uploadRoot]/api_uploads.
///
/// Ограничения [maxFileBytes] (на файл), [maxRequestBytes] (на всё тело
/// запроса) и [maxFieldBytes] (на текстовое поле) проверяются во время
/// чтения, без буферизации файлов в памяти. При любой ошибке созданный каталог
/// загрузок удаляется.
Future<ApiMultipartResult> parseApiMultipart({
  required Stream<List<int>> body,
  required String boundary,
  required Directory uploadRoot,
  required int maxFileBytes,
  required int maxRequestBytes,
  required int maxFieldBytes,
}) {
  final completer = Completer<ApiMultipartResult>();
  Directory? uploadDirectory;

  runZonedGuarded<void>(
    () {
      unawaited(() async {
        try {
          final result = await _parseApiMultipartInternal(
            body: body,
            boundary: boundary,
            uploadRoot: uploadRoot,
            maxFileBytes: maxFileBytes,
            maxRequestBytes: maxRequestBytes,
            maxFieldBytes: maxFieldBytes,
            onUploadDirectory: (directory) => uploadDirectory = directory,
          );
          if (!completer.isCompleted) completer.complete(result);
        } on Object catch (error, stackTrace) {
          await _deleteDirectoryQuietly(uploadDirectory);
          if (!completer.isCompleted) {
            completer.completeError(_mapParseError(error), stackTrace);
          }
        }
      }());
    },
    (Object error, StackTrace stackTrace) {
      final directory = uploadDirectory;
      unawaited(() async {
        await _deleteDirectoryQuietly(directory);
        if (!completer.isCompleted) {
          completer.completeError(_mapParseError(error), stackTrace);
        }
      }());
    },
  );

  return completer.future;
}

Object _mapParseError(Object error) {
  if (error is ApiHttpException) return error;
  if (error is MimeMultipartException || error is FormatException) {
    return const ApiHttpException(
      400,
      'invalid_multipart',
      'Некорректное тело multipart/form-data.',
    );
  }
  return error;
}

Future<ApiMultipartResult> _parseApiMultipartInternal({
  required Stream<List<int>> body,
  required String boundary,
  required Directory uploadRoot,
  required int maxFileBytes,
  required int maxRequestBytes,
  required int maxFieldBytes,
  required void Function(Directory directory) onUploadDirectory,
}) async {
  final rawFields = <String, List<String>>{};
  final files = <ApiUploadedFile>[];
  final usedNames = <String>{};
  Directory? uploadDirectory;
  var totalBytes = 0;

  Future<Directory> ensureUploadDirectory() async {
    final existing = uploadDirectory;
    if (existing != null) return existing;
    final directory = Directory(
      p.join(uploadRoot.path, 'api_uploads', 'upl_${_uploadUuid.v4()}'),
    );
    await directory.create(recursive: true);
    uploadDirectory = directory;
    onUploadDirectory(directory);
    return directory;
  }

  final countedBody = body.map<List<int>>((chunk) {
    totalBytes += chunk.length;
    if (totalBytes > maxRequestBytes) {
      throw ApiHttpException(
        413,
        'payload_too_large',
        'Размер multipart-запроса превышает лимит $maxRequestBytes байт.',
      );
    }
    return chunk;
  });

  try {
    final transformer = MimeMultipartTransformer(boundary);
    var partCount = 0;
    await for (final part in transformer.bind(countedBody)) {
      partCount++;
      if (partCount > kMaxApiMultipartParts) {
        throw const ApiHttpException(
          400,
          'invalid_multipart',
          'Слишком много частей multipart-запроса '
              '(максимум $kMaxApiMultipartParts).',
        );
      }
      final dispositionHeader = part.headers['content-disposition'];
      if (dispositionHeader == null || dispositionHeader.trim().isEmpty) {
        throw const ApiHttpException(
          400,
          'invalid_multipart',
          'Часть multipart-запроса без заголовка Content-Disposition.',
        );
      }
      final disposition = _parseContentDisposition(dispositionHeader);
      if (disposition == null ||
          disposition.type.toLowerCase() != 'form-data' ||
          disposition.name == null ||
          disposition.name!.isEmpty) {
        throw const ApiHttpException(
          400,
          'invalid_multipart',
          'Некорректный Content-Disposition части multipart-запроса.',
        );
      }
      final fieldName = disposition.name!;
      if (fieldName.length > 128 ||
          fieldName.codeUnits.any((code) => code < 0x20 || code == 0x7F)) {
        throw const ApiHttpException(
          400,
          'invalid_multipart',
          'Недопустимое имя поля multipart-формы.',
        );
      }
      if (disposition.filenamePresent) {
        final rawFilename = disposition.filename ?? '';
        if (rawFilename.isEmpty) {
          // Пустое поле выбора файла браузера — пропускаем содержимое.
          await for (final _ in part) {}
          continue;
        }
        if (files.length >= kMaxApiMultipartFiles) {
          throw const ApiHttpException(
            400,
            'invalid_multipart',
            'Слишком много файлов в multipart-запросе '
                '(максимум $kMaxApiMultipartFiles).',
          );
        }
        final directory = await ensureUploadDirectory();
        final safeName = sanitizeUploadFileName(
          rawFilename,
          index: files.length + 1,
        );
        final uniqueName = _uniqueUploadName(safeName, usedNames);
        final directoryPath = p.normalize(directory.path);
        final path = p.normalize(p.join(directoryPath, uniqueName));
        if (!p.isWithin(directoryPath, path)) {
          throw const ApiHttpException(
            400,
            'invalid_multipart',
            'Недопустимое имя загружаемого файла.',
          );
        }
        final file = File(path);
        final raf = await file.open(mode: FileMode.write);
        var fileBytes = 0;
        try {
          await for (final chunk in part) {
            fileBytes += chunk.length;
            if (fileBytes > maxFileBytes) {
              throw ApiHttpException(
                413,
                'payload_too_large',
                'Загруженный файл «$uniqueName» превышает допустимый размер '
                    '$maxFileBytes байт.',
              );
            }
            await raf.writeFrom(chunk);
          }
        } finally {
          await raf.close();
        }
        files.add(
          ApiUploadedFile(
            field: fieldName,
            fileName: uniqueName,
            path: path,
            sizeBytes: fileBytes,
          ),
        );
      } else {
        final builder = BytesBuilder(copy: false);
        var fieldBytes = 0;
        await for (final chunk in part) {
          fieldBytes += chunk.length;
          if (fieldBytes > maxFieldBytes) {
            throw ApiHttpException(
              413,
              'payload_too_large',
              'Поле формы «$fieldName» превышает допустимый размер '
                  '$maxFieldBytes байт.',
            );
          }
          builder.add(chunk);
        }
        final String text;
        try {
          text = utf8.decode(builder.takeBytes());
        } on FormatException {
          throw ApiHttpException(
            400,
            'invalid_multipart',
            'Поле формы «$fieldName» не является корректным UTF-8.',
          );
        }
        rawFields.putIfAbsent(fieldName, () => <String>[]).add(text);
      }
    }
    final fields = _expandFormFields(rawFields);
    return ApiMultipartResult(
      fields: fields,
      files: List<ApiUploadedFile>.unmodifiable(files),
      uploadDirectory: uploadDirectory,
    );
  } on Object {
    await _deleteDirectoryQuietly(uploadDirectory);
    rethrow;
  }
}

String _uniqueUploadName(String name, Set<String> usedLowerNames) {
  var candidate = name;
  var counter = 2;
  while (usedLowerNames.contains(candidate.toLowerCase())) {
    final extension = p.extension(name);
    final stem = extension.isEmpty
        ? name
        : name.substring(0, name.length - extension.length);
    candidate = '${stem}_$counter$extension';
    counter++;
  }
  usedLowerNames.add(candidate.toLowerCase());
  return candidate;
}

Map<String, Object?> _expandFormFields(Map<String, List<String>> rawFields) {
  final result = <String, Object?>{};
  final bracketPattern = RegExp(r'^([A-Za-z][A-Za-z0-9_]*)\[([^\[\]]+)\]$');
  final dottedPattern = RegExp(r'^([A-Za-z][A-Za-z0-9_]*)\.([A-Za-z0-9_]+)$');
  for (final entry in rawFields.entries) {
    final key = entry.key;
    final values = entry.value;
    final value = values.length == 1
        ? values.single
        : List<String>.unmodifiable(values);
    final nested =
        bracketPattern.firstMatch(key) ?? dottedPattern.firstMatch(key);
    if (nested == null) {
      result[key] = value;
      continue;
    }
    final base = nested.group(1)!;
    final sub = nested.group(2)!;
    final existing = result[base];
    final Map<String, Object?> map;
    if (existing == null) {
      map = <String, Object?>{};
    } else if (existing is Map<String, Object?>) {
      map = Map<String, Object?>.of(existing);
    } else {
      throw ApiHttpException(
        400,
        'invalid_multipart',
        'Поле формы «$base» задано одновременно как значение и как объект.',
      );
    }
    final previous = map[sub];
    if (previous == null) {
      map[sub] = value;
    } else {
      final merged = <Object?>[
        if (previous is List) ...previous else previous,
        if (value is List) ...value else value,
      ];
      map[sub] = merged;
    }
    result[base] = map;
  }
  return result;
}

List<String> _splitHeaderParameters(String input) {
  final segments = <String>[];
  final buffer = StringBuffer();
  var inQuotes = false;
  var escaped = false;
  for (final code in input.codeUnits) {
    if (escaped) {
      buffer.writeCharCode(code);
      escaped = false;
      continue;
    }
    if (code == 0x5C && inQuotes) {
      buffer.writeCharCode(code);
      escaped = true;
      continue;
    }
    if (code == 0x22) {
      inQuotes = !inQuotes;
      buffer.writeCharCode(code);
      continue;
    }
    if (code == 0x3B && !inQuotes) {
      segments.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.writeCharCode(code);
  }
  if (buffer.isNotEmpty) segments.add(buffer.toString());
  return segments;
}

String _unquoteHeaderValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length < 2 ||
      !trimmed.startsWith('"') ||
      !trimmed.endsWith('"')) {
    return trimmed;
  }
  final buffer = StringBuffer();
  var i = 1;
  final end = trimmed.length - 1;
  while (i < end) {
    final char = trimmed[i];
    if (char == r'\' && i + 1 < end) {
      final next = trimmed[i + 1];
      if (next == '"' || next == r'\') {
        buffer.write(next);
        i += 2;
        continue;
      }
    }
    buffer.write(char);
    i++;
  }
  return buffer.toString();
}

class _ContentDisposition {
  const _ContentDisposition({
    required this.type,
    required this.name,
    required this.filenamePresent,
    required this.filename,
  });

  final String type;
  final String? name;
  final bool filenamePresent;
  final String? filename;
}

_ContentDisposition? _parseContentDisposition(String header) {
  final segments = _splitHeaderParameters(header);
  if (segments.isEmpty) return null;
  final type = segments.first.trim();
  if (type.isEmpty) return null;
  String? name;
  String? filename;
  String? filenameStar;
  var filenamePresent = false;
  for (var i = 1; i < segments.length; i++) {
    final segment = segments[i];
    final eq = segment.indexOf('=');
    if (eq <= 0) continue;
    final key = segment.substring(0, eq).trim().toLowerCase();
    final rawValue = segment.substring(eq + 1).trim();
    if (key == 'name') {
      name = _unquoteHeaderValue(rawValue);
    } else if (key == 'filename') {
      filenamePresent = true;
      filename = _unquoteHeaderValue(rawValue);
    } else if (key == 'filename*') {
      filenamePresent = true;
      final decoded = _decodeRfc5987(rawValue);
      if (decoded != null) filenameStar = decoded;
    }
  }
  if (filenameStar != null) filename = filenameStar;
  return _ContentDisposition(
    type: type,
    name: name,
    filenamePresent: filenamePresent,
    filename: filename,
  );
}

String? _decodeRfc5987(String raw) {
  final value = _unquoteHeaderValue(raw);
  final match = RegExp(r"^([^']*)'([^']*)'(.*)$").firstMatch(value);
  final encoded = match == null ? value : match.group(3)!;
  try {
    return Uri.decodeComponent(encoded);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}

Future<void> _deleteDirectoryQuietly(Directory? directory) async {
  if (directory == null) return;
  try {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  } on Object catch (error) {
    AppLogger.debug(
      'api',
      'Не удалось удалить временные загрузки API: ${error.runtimeType}',
    );
  }
}
