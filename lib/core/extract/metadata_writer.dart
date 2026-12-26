import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'requisites_extractor.dart';

/// Формирование и атомарная запись sidecar-файла `.omniforge.json` по
/// контракту `INTEGRATION_API.md` §3 (JSON Schema v1.0, UTF-8).
///
/// Обязательные поля контракта: `$schema`, `schema_version`, `job_id`,
/// `processed_at`, `pipeline_used`, `source`, `output`, `ocr`,
/// `extracted_entities`. Дополнительные поля из `extra` добавляются
/// аддитивно: ключи `source`, `output`, `ocr`, `extracted_entities`
/// (если значение — Map) объединяются с соответствующими секциями, остальные
/// ключи добавляются в корень; ключи `pipeline_used` и `processed_at` не
/// подменяют вычисленные значения (кроме `pipeline_used`, который можно задать
/// явно через `extra`).
abstract final class OmniforgeJsonBuilder {
  static const String schemaUrl =
      'https://omniforge.local/schemas/metadata-v1.json';
  static const String schemaVersion = '1.0';
  static const String _sidecarSuffix = '.omniforge.json';

  static const Set<String> _reservedExtraKeys = <String>{
    r'$schema',
    'schema_version',
    'job_id',
    'processed_at',
    'pipeline_used',
    'source',
    'output',
    'ocr',
    'extracted_entities',
  };

  /// Собирает JSON-карту sidecar-файла.
  ///
  /// Размер и SHA-256 исходного и выходного файлов вычисляются синхронно,
  /// если файлы существуют; при отсутствии файла соответствующие поля равны
  /// `null`. Время `processed_at` формируется в UTC с миллисекундами и `Z`.
  static Map<String, Object?> build({
    required String sourcePath,
    String? outputPath,
    String? jobId,
    required RequisitesResult requisites,
    String? ocrText,
    String? engine,
    String? language,
    double? confidence,
    Map<String, Object?>? extra,
  }) {
    final extraMap = extra == null
        ? const <String, Object?>{}
        : Map<String, Object?>.from(extra);

    final sourceInfo = _fileInfo(sourcePath);
    final sourceSection = <String, Object?>{
      'original_filename': p.basename(sourcePath),
      'original_size_bytes': sourceInfo?.sizeBytes,
      'original_sha256': sourceInfo?.sha256,
    };
    _mergeSection(sourceSection, extraMap['source']);

    final outputExtra = _mapOrEmpty(extraMap['output']);
    Map<String, Object?>? outputSection;
    if (outputPath != null) {
      outputSection = _buildOutputSection(outputPath);
      _mergeSection(outputSection, outputExtra);
    } else if (outputExtra.isNotEmpty) {
      outputSection = Map<String, Object?>.of(outputExtra);
    }

    final ocrSection = <String, Object?>{
      'engine': engine,
      'languages': _parseLanguages(language),
      'confidence_avg': confidence,
      'text_file_path': null,
      'has_tables': null,
      'full_text_snippet': _snippet(ocrText),
    };
    _mergeSection(ocrSection, extraMap['ocr']);

    final extractedSection = <String, Object?>{
      'dates_found': requisites.dates.map((date) => date.toJson()).toList(),
      'document_numbers': requisites.documentNumbers
          .map(
            (number) => <String, Object?>{
              'category': '${number.category}_number',
              'value': number.value,
              'context': number.context,
            },
          )
          .toList(),
      'detected_category': requisites.documentCategory,
      'keywords': requisites.keywords,
      'pii_redacted': false,
      'amounts': requisites.amounts.map((amount) => amount.toJson()).toList(),
      'vat_rate': requisites.vatRate,
      'vat_amount': requisites.vatAmount,
      'bank_details': requisites.bankDetails.toJson(),
      'organizations': requisites.organizations
          .map((organization) => organization.toJson())
          .toList(),
      'persons': requisites.persons.map((person) => person.toJson()).toList(),
      'entities': requisites.entities.map((entity) => entity.toJson()).toList(),
    };
    _mergeSection(extractedSection, extraMap['extracted_entities']);

    final resolvedJobId = jobId != null && jobId.trim().isNotEmpty
        ? jobId.trim()
        : 'job_${const Uuid().v4()}';
    final pipelineUsed = extraMap['pipeline_used'] is String
        ? (extraMap['pipeline_used']! as String).trim().isEmpty
              ? 'standard'
              : (extraMap['pipeline_used']! as String).trim()
        : 'standard';

    final result = <String, Object?>{
      r'$schema': schemaUrl,
      'schema_version': schemaVersion,
      'job_id': resolvedJobId,
      'processed_at': _utcNowIso(),
      'pipeline_used': pipelineUsed,
      'source': sourceSection,
      'output': outputSection,
      'ocr': ocrSection,
      'extracted_entities': extractedSection,
    };

    for (final entry in extraMap.entries) {
      if (_reservedExtraKeys.contains(entry.key)) continue;
      result[entry.key] = entry.value;
    }
    return result;
  }

  /// Атомарно записывает JSON в [file]:
  /// временный файл в том же каталоге → `rename`; UTF-8, отступ 2 пробела,
  /// кириллица без `\u`-экранирования, завершающий перевод строки.
  static Future<File> write(
    File file, {
    required String sourcePath,
    String? outputPath,
    String? jobId,
    required RequisitesResult requisites,
    String? ocrText,
    String? engine,
    String? language,
    double? confidence,
    Map<String, Object?>? extra,
  }) async {
    if (_samePath(file.path, sourcePath)) {
      throw ArgumentError.value(
        file.path,
        'file',
        'Нельзя записывать sidecar поверх исходного файла',
      );
    }
    final payload = build(
      sourcePath: sourcePath,
      outputPath: outputPath,
      jobId: jobId,
      requisites: requisites,
      ocrText: ocrText,
      engine: engine,
      language: language,
      confidence: confidence,
      extra: extra,
    );
    final contents = '${const JsonEncoder.withIndent('  ').convert(payload)}\n';

    final parent = file.parent;
    await parent.create(recursive: true);
    final temp = File(
      p.join(parent.path, '.${p.basename(file.path)}.tmp_${const Uuid().v4()}'),
    );
    try {
      await temp.writeAsString(contents, encoding: utf8, flush: true);
      try {
        await temp.rename(file.path);
      } on FileSystemException {
        // Windows не переименовывает поверх существующего файла.
        if (await file.exists()) {
          await file.delete();
        }
        await temp.rename(file.path);
      }
    } finally {
      if (await temp.exists()) {
        await temp.delete();
      }
    }
    return file;
  }

  /// Предлагает путь sidecar-файла `<basename>.omniforge.json` рядом с
  /// исходником или в [outputDir]. Исходный файл никогда не возвращается.
  static String suggestedSidecarPath(String sourcePath, {String? outputDir}) {
    final trimmedDir = outputDir?.trim();
    final directory = trimmedDir != null && trimmedDir.isNotEmpty
        ? trimmedDir
        : p.dirname(sourcePath);
    final fileName = '${p.basename(sourcePath)}$_sidecarSuffix';
    final candidate = directory == '.' || directory.isEmpty
        ? fileName
        : p.join(directory, fileName);
    if (_samePath(candidate, sourcePath)) {
      return directory == '.' || directory.isEmpty
          ? '${p.basename(sourcePath)}.sidecar$_sidecarSuffix'
          : p.join(
              directory,
              '${p.basename(sourcePath)}.sidecar$_sidecarSuffix',
            );
    }
    return candidate;
  }

  // --------------------------------------------------------------- секции

  static Map<String, Object?> _buildOutputSection(String outputPath) {
    final info = _fileInfo(outputPath);
    return <String, Object?>{
      'filename': p.basename(outputPath),
      'path': p.normalize(File(outputPath).absolute.path),
      'mime_type': _mimeTypeForPath(outputPath),
      'size_bytes': info?.sizeBytes,
      'sha256': info?.sha256,
      'page_count': null,
      'is_searchable_pdf': null,
      'is_pdfa': null,
    };
  }

  static void _mergeSection(Map<String, Object?> target, Object? extraSection) {
    if (extraSection is! Map) return;
    for (final entry in extraSection.entries) {
      target[entry.key.toString()] = entry.value;
    }
  }

  static Map<String, Object?> _mapOrEmpty(Object? value) {
    if (value is! Map) return const <String, Object?>{};
    return <String, Object?>{
      for (final entry in value.entries) entry.key.toString(): entry.value,
    };
  }

  static List<String> _parseLanguages(String? language) {
    if (language == null) return <String>[];
    final seen = <String>{};
    final result = <String>[];
    for (final part in language.split(RegExp(r'[,+/\\\s]+'))) {
      final normalized = part.trim().toLowerCase();
      if (normalized.isEmpty) continue;
      if (seen.add(normalized)) result.add(normalized);
    }
    return result;
  }

  static String? _snippet(String? text) {
    if (text == null) return null;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    const maxLength = 300;
    if (trimmed.runes.length <= maxLength) return trimmed;
    final prefix = String.fromCharCodes(trimmed.runes.take(maxLength));
    return '$prefix…';
  }

  static String _utcNowIso() {
    final now = DateTime.now().toUtc();
    final year = now.year.toString().padLeft(4, '0');
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    final second = now.second.toString().padLeft(2, '0');
    final millisecond = now.millisecond.toString().padLeft(3, '0');
    return '$year-$month-${day}T$hour:$minute:$second.${millisecond}Z';
  }

  static String _mimeTypeForPath(String path) {
    switch (p.extension(path).toLowerCase()) {
      case '.pdf':
        return 'application/pdf';
      case '.txt':
        return 'text/plain';
      case '.md':
        return 'text/markdown';
      case '.json':
        return 'application/json';
      case '.png':
        return 'image/png';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.webp':
        return 'image/webp';
      case '.tif':
      case '.tiff':
        return 'image/tiff';
      case '.bmp':
        return 'image/bmp';
      case '.docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case '.xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      default:
        return 'application/octet-stream';
    }
  }

  static _FileInfo? _fileInfo(String path) {
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      final bytes = file.readAsBytesSync();
      return _FileInfo(bytes.length, sha256.convert(bytes).toString());
    } on FileSystemException {
      return null;
    }
  }

  static bool _samePath(String first, String second) {
    final left = p.normalize(File(first).absolute.path);
    final right = p.normalize(File(second).absolute.path);
    return Platform.isWindows
        ? left.toLowerCase() == right.toLowerCase()
        : left == right;
  }
}

class _FileInfo {
  const _FileInfo(this.sizeBytes, this.sha256);

  final int sizeBytes;
  final String sha256;
}
