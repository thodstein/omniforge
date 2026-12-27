import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

/// Ошибка предполётной проверки/безопасного чтения ZIP-контейнера.
class ZipPreflightException implements Exception {
  const ZipPreflightException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Метаданные записи центрального каталога ZIP.
class ZipEntryInfo {
  const ZipEntryInfo({
    required this.name,
    required this.method,
    required this.flags,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.isDirectory,
  });

  final String name;
  final int method;
  final int flags;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final bool isDirectory;
}

/// Итог предполётной проверки ZIP по центральному каталогу.
class ZipPreflightResult {
  const ZipPreflightResult({
    required this.entryCount,
    required this.totalUncompressedBytes,
    required this.entries,
  });

  final int entryCount;
  final int totalUncompressedBytes;
  final List<ZipEntryInfo> entries;
}

const int _eocdSignature = 0x06054b50;
const int _centralSignature = 0x02014b50;
const int _localSignature = 0x04034b50;
const int _maxEocdComment = 0xFFFF;

int _u16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _u32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// Проверяет центральный каталог ZIP до распаковки: лимит числа записей,
/// суммарного распакованного размера, запрет symlink-записей, шифрования и
/// ZIP64. Защищает от ZIP-bomb (в паре с [readZipEntryLimited]).
ZipPreflightResult inspectZipBytes(
  Uint8List bytes, {
  int maxEntries = 512,
  int maxTotalUncompressedBytes = 64 * 1024 * 1024,
  bool rejectSymlinks = true,
}) {
  if (bytes.length < 22) {
    throw const ZipPreflightException('Файл слишком мал для ZIP-архива.');
  }
  final minPos = bytes.length - 22 - _maxEocdComment;
  final start = minPos < 0 ? 0 : minPos;
  var eocd = -1;
  for (var i = bytes.length - 22; i >= start; i--) {
    if (_u32(bytes, i) != _eocdSignature) continue;
    final commentLen = _u16(bytes, i + 20);
    if (i + 22 + commentLen == bytes.length) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) {
    throw const ZipPreflightException(
      'Не найден конец центрального каталога ZIP.',
    );
  }
  final disk = _u16(bytes, eocd + 4);
  final cdDisk = _u16(bytes, eocd + 6);
  final entriesDisk = _u16(bytes, eocd + 8);
  final entriesTotal = _u16(bytes, eocd + 10);
  final cdSize = _u32(bytes, eocd + 12);
  final cdOffset = _u32(bytes, eocd + 16);
  if (disk != 0 || cdDisk != 0 || entriesDisk != entriesTotal) {
    throw const ZipPreflightException(
      'Многотомные ZIP-архивы не поддерживаются.',
    );
  }
  if (entriesTotal == 0xFFFF ||
      cdSize == 0xFFFFFFFF ||
      cdOffset == 0xFFFFFFFF) {
    throw const ZipPreflightException(
      'ZIP64 не поддерживается для DOCX-шаблонов.',
    );
  }
  if (entriesTotal > maxEntries) {
    throw ZipPreflightException(
      'Слишком много частей в ZIP-архиве: $entriesTotal (лимит $maxEntries).',
    );
  }
  if (cdOffset < 0 || cdOffset + cdSize > bytes.length) {
    throw const ZipPreflightException(
      'Центральный каталог ZIP выходит за границы файла.',
    );
  }
  final cdEnd = cdOffset + cdSize;
  var pos = cdOffset;
  var totalUncompressed = 0;
  final entries = <ZipEntryInfo>[];
  while (pos < cdEnd) {
    if (pos + 46 > cdEnd) {
      throw const ZipPreflightException(
        'Повреждённая запись центрального каталога ZIP.',
      );
    }
    if (_u32(bytes, pos) != _centralSignature) {
      throw const ZipPreflightException(
        'Неверная сигнатура центрального каталога ZIP.',
      );
    }
    final versionMadeBy = _u16(bytes, pos + 4);
    final flags = _u16(bytes, pos + 8);
    final method = _u16(bytes, pos + 10);
    final compressedSize = _u32(bytes, pos + 20);
    final uncompressedSize = _u32(bytes, pos + 24);
    final nameLen = _u16(bytes, pos + 28);
    final extraLen = _u16(bytes, pos + 30);
    final commentLen = _u16(bytes, pos + 32);
    final externalAttrs = _u32(bytes, pos + 38);
    final localHeaderOffset = _u32(bytes, pos + 42);
    if (pos + 46 + nameLen + extraLen + commentLen > cdEnd) {
      throw const ZipPreflightException(
        'Обрезанная запись центрального каталога ZIP.',
      );
    }
    if (compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF) {
      throw const ZipPreflightException('ZIP64-записи не поддерживаются.');
    }
    if ((flags & 0x1) != 0) {
      throw const ZipPreflightException(
        'Зашифрованные записи ZIP не поддерживаются.',
      );
    }
    if (method != 0 && method != 8) {
      throw ZipPreflightException(
        'Неподдерживаемый метод сжатия ZIP: $method.',
      );
    }
    final nameBytes = Uint8List.sublistView(
      bytes,
      pos + 46,
      pos + 46 + nameLen,
    );
    final String name;
    if ((flags & 0x800) != 0) {
      name = utf8.decode(nameBytes, allowMalformed: true);
    } else {
      name = latin1.decode(nameBytes, allowInvalid: true);
    }
    final hostSystem = versionMadeBy >> 8;
    final unixMode = (externalAttrs >> 16) & 0xFFFF;
    if (rejectSymlinks &&
        (hostSystem == 3 || hostSystem == 19) &&
        (unixMode & 0xF000) == 0xA000) {
      throw ZipPreflightException(
        'ZIP содержит символическую ссылку ($name) — недопустимо.',
      );
    }
    final isDirectory =
        name.endsWith('/') ||
        name.endsWith('\\') ||
        (hostSystem == 0 && (externalAttrs & 0x10) != 0) ||
        (hostSystem == 3 && (unixMode & 0xF000) == 0x4000);
    totalUncompressed += uncompressedSize;
    if (totalUncompressed > maxTotalUncompressedBytes) {
      throw ZipPreflightException(
        'Суммарный распакованный размер ZIP превышает лимит '
        '${maxTotalUncompressedBytes ~/ (1024 * 1024)} МБ.',
      );
    }
    entries.add(
      ZipEntryInfo(
        name: name,
        method: method,
        flags: flags,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        localHeaderOffset: localHeaderOffset,
        isDirectory: isDirectory,
      ),
    );
    if (entries.length > maxEntries) {
      throw ZipPreflightException(
        'Слишком много частей в ZIP-архиве (лимит $maxEntries).',
      );
    }
    pos += 46 + nameLen + extraLen + commentLen;
  }
  if (entries.length != entriesTotal) {
    throw const ZipPreflightException(
      'Число записей центрального каталога ZIP не совпадает с EOCD.',
    );
  }
  return ZipPreflightResult(
    entryCount: entries.length,
    totalUncompressedBytes: totalUncompressed,
    entries: List<ZipEntryInfo>.unmodifiable(entries),
  );
}

/// Безопасно читает содержимое записи ZIP с жёстким лимитом выходных байт.
///
/// Распаковка deflate потоковая и прерывается сразу при превышении [maxBytes],
/// поэтому подделанный `uncompressedSize` в заголовке не приводит к OOM.
Future<Uint8List> readZipEntryLimited(
  Uint8List bytes,
  ZipEntryInfo entry, {
  required int maxBytes,
}) async {
  if (maxBytes < 0) {
    throw ArgumentError.value(maxBytes, 'maxBytes', 'Отрицательный лимит.');
  }
  if (entry.uncompressedSize > maxBytes) {
    throw ZipPreflightException(
      'Часть «${entry.name}» превышает лимит '
      '${maxBytes ~/ (1024 * 1024)} МБ.',
    );
  }
  if (entry.isDirectory) return Uint8List(0);
  final offset = entry.localHeaderOffset;
  if (offset < 0 || offset + 30 > bytes.length) {
    throw ZipPreflightException(
      'Локальный заголовок «${entry.name}» вне границ ZIP.',
    );
  }
  if (_u32(bytes, offset) != _localSignature) {
    throw ZipPreflightException(
      'Неверная сигнатура локального заголовка «${entry.name}».',
    );
  }
  final nameLen = _u16(bytes, offset + 26);
  final extraLen = _u16(bytes, offset + 28);
  final dataStart = offset + 30 + nameLen + extraLen;
  final dataEnd = dataStart + entry.compressedSize;
  if (dataStart < 0 || dataEnd > bytes.length || dataEnd < dataStart) {
    throw ZipPreflightException(
      'Данные записи «${entry.name}» выходят за границы ZIP.',
    );
  }
  final compressed = Uint8List.sublistView(bytes, dataStart, dataEnd);
  if (entry.method == 0) {
    if (compressed.length > maxBytes) {
      throw ZipPreflightException(
        'Часть «${entry.name}» превышает лимит '
        '${maxBytes ~/ (1024 * 1024)} МБ.',
      );
    }
    return Uint8List.fromList(compressed);
  }
  final builder = BytesBuilder(copy: false);
  var total = 0;
  try {
    final stream = ZLibDecoder(raw: true)
        .bind(Stream<List<int>>.value(compressed));
    await for (final chunk in stream) {
      total += chunk.length;
      if (total > maxBytes) {
        throw ZipPreflightException(
          'Распакованная часть «${entry.name}» превышает лимит '
          '${maxBytes ~/ (1024 * 1024)} МБ.',
        );
      }
      builder.add(chunk);
    }
  } on ZipPreflightException {
    rethrow;
  } on Object catch (error) {
    throw ZipPreflightException(
      'Не удалось распаковать часть «${entry.name}»: $error',
    );
  }
  return builder.takeBytes();
}
