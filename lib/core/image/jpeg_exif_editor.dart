import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../error/app_exception.dart';
import '../process/cancellation.dart';

/// Запрос на редактирование метаданных JPEG (EXIF).
///
/// `null` — оставить тег без изменений, пустая строка — удалить тег.
class ExifEditRequest {
  const ExifEditRequest({
    this.imageDescription,
    this.artist,
    this.copyright,
    this.software,
    this.dateTime,
    this.latitude,
    this.longitude,
    this.removeGps = false,
  });

  final String? imageDescription;
  final String? artist;
  final String? copyright;
  final String? software;
  final String? dateTime;

  /// Широта (−90…90). Задаётся только парой с [longitude].
  final double? latitude;

  /// Долгота (−180…180). Задаётся только парой с [latitude].
  final double? longitude;

  /// Полностью удалить GPS-блок (координаты) с затиранием старых байт.
  final bool removeGps;
}

/// Разобранные GPS-координаты для предзаполнения формы редактирования.
class ExifGps {
  const ExifGps({this.latitude, this.longitude});

  final double? latitude;
  final double? longitude;

  bool get hasCoordinates => latitude != null && longitude != null;
}

/// Десятичные градусы из значения `exif:GPSLatitude`/`exif:GPSLongitude`
/// (рациональная тройка `градусы/1,минуты/1,секунды/1` или десятичное число).
double? parseExifGpsDegrees(String? raw, String? reference) {
  if (raw == null) return null;
  final value = raw.trim();
  if (value.isEmpty) return null;
  final parts = value.split(',');
  double degrees;
  if (parts.length == 3) {
    final d = _parseRational(parts[0]);
    final m = _parseRational(parts[1]);
    final s = _parseRational(parts[2]);
    if (d == null || m == null || s == null) return null;
    degrees = d + m / 60.0 + s / 3600.0;
  } else {
    final parsed = double.tryParse(value.replaceAll(',', '.'));
    if (parsed == null) return null;
    degrees = parsed.abs();
  }
  final ref = reference?.trim().toUpperCase() ?? '';
  if (ref.startsWith('S') || ref.startsWith('W')) {
    return -degrees.abs();
  }
  return degrees.abs();
}

double? _parseRational(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final slash = trimmed.indexOf('/');
  if (slash < 0) return double.tryParse(trimmed);
  final numerator = double.tryParse(trimmed.substring(0, slash).trim());
  final denominator = double.tryParse(trimmed.substring(slash + 1).trim());
  if (numerator == null || denominator == null || denominator == 0) {
    return null;
  }
  return numerator / denominator;
}

/// Извлекает GPS-координаты из карты метаданных `identify`.
ExifGps parseExifGpsFromMetadata(Map<String, String> metadata) {
  String? find(String name) {
    final lower = name.toLowerCase();
    for (final entry in metadata.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  final lat = parseExifGpsDegrees(
    find('exif:GPSLatitude'),
    find('exif:GPSLatitudeRef'),
  );
  final lon = parseExifGpsDegrees(
    find('exif:GPSLongitude'),
    find('exif:GPSLongitudeRef'),
  );
  return ExifGps(
    latitude: lat != null && lon != null ? lat : null,
    longitude: lat != null && lon != null ? lon : null,
  );
}

/// Чистый Dart-редактор EXIF для JPEG: чтение/перезапись тегов IFD0 и GPS-блока
/// без перекодирования изображения.
///
/// Меняет только заголовочный сегмент APP1 (`Exif\0\0`), байты сжатого
/// изображения копируются потоково как есть. Старые значения изменённых тегов и
/// удалённого GPS-блока затираются нулями.
class JpegExifEditor {
  static const int _tagImageDescription = 0x010E;
  static const int _tagSoftware = 0x0131;
  static const int _tagDateTime = 0x0132;
  static const int _tagArtist = 0x013B;
  static const int _tagCopyright = 0x8298;
  static const int _tagGpsIfd = 0x8825;

  static const int _typeByte = 1;
  static const int _typeAscii = 2;
  static const int _typeShort = 3;
  static const int _typeLong = 4;
  static const int _typeRational = 5;
  static const int _typeUndefined = 7;
  static const int _typeSignedLong = 9;
  static const int _typeSignedRational = 10;

  static const Map<int, int> _typeSizes = <int, int>{
    _typeByte: 1,
    _typeAscii: 1,
    _typeShort: 2,
    _typeLong: 4,
    _typeRational: 8,
    _typeUndefined: 1,
    6: 1, // SBYTE
    8: 2, // SSHORT
    _typeSignedLong: 4,
    _typeSignedRational: 8,
    11: 4, // FLOAT
    12: 8, // DOUBLE
    13: 4, // IFD
  };

  /// Читает текстовые теги IFD0 JPEG (UTF-8), которые ImageMagick `identify`
  /// может искажать при печати управляющих байтов UTF-8 в Windows-консоли.
  static Map<String, String> readTextTags(File file) {
    if (!file.existsSync()) return const <String, String>{};
    try {
      final header = _readJpegHeader(file);
      final segment = header.exifSegment;
      if (segment == null || segment.length < 10) {
        return const <String, String>{};
      }
      final tiff = Uint8List.sublistView(segment, 10);
      final parsed = _parseTiff(tiff);
      const names = <int, String>{
        0x010E: 'ImageDescription',
        0x0131: 'Software',
        0x0132: 'DateTime',
        0x013B: 'Artist',
        0x8298: 'Copyright',
      };
      final result = <String, String>{};
      for (final entry in parsed.ifd0.entries) {
        final name = names[entry.tag];
        if (name == null || entry.type != _typeAscii) continue;
        final bytes = entry.data;
        var end = bytes.indexOf(0);
        if (end < 0) end = bytes.length;
        result['exif:$name'] = utf8.decode(
          bytes.sublist(0, end),
          allowMalformed: true,
        );
      }
      return result;
    } on Object {
      return const <String, String>{};
    }
  }

  /// Обновляет метаданные JPEG [source] и записывает результат в [target].
  /// Исходный файл не изменяется.
  static Future<File> updateMetadata(
    File source,
    File target, {
    required ExifEditRequest request,
    CancellationToken? cancel,
  }) async {
    if (!await source.exists()) {
      throw EngineException('Исходный файл не найден: ${source.path}');
    }
    if (request.latitude != null || request.longitude != null) {
      if (request.latitude == null || request.longitude == null) {
        throw const EngineException(
          'Широта и долгота должны быть заданы парой.',
        );
      }
      if (request.latitude!.abs() > 90 || request.longitude!.abs() > 180) {
        throw const EngineException(
          'Координаты вне диапазона: широта −90…90, долгота −180…180.',
        );
      }
    }
    final dateTime = request.dateTime;
    if (dateTime != null && dateTime.isNotEmpty) {
      final valid = RegExp(r'^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}$')
          .hasMatch(dateTime);
      if (!valid) {
        throw const EngineException(
          'Дата EXIF должна быть в формате ГГГГ:ММ:ДД ЧЧ:ММ:СС.',
        );
      }
    }

    final header = _readJpegHeader(source);
    final newSegment = _buildExifSegment(
      header.exifSegment,
      request,
      cancel: cancel,
    );
    target.parent.createSync(recursive: true);
    final outSegments = <Uint8List>[];
    for (var i = 0; i < header.segments.length; i++) {
      if (i == header.exifIndex) {
        outSegments.add(newSegment);
        continue;
      }
      if (header.dropIndices.contains(i)) continue;
      outSegments.add(header.segments[i]);
    }
    if (header.exifIndex < 0) {
      var insertAt = 0;
      while (insertAt < outSegments.length &&
          ((outSegments[insertAt][0] << 8) | outSegments[insertAt][1]) ==
              0xE0) {
        insertAt++;
      }
      outSegments.insert(insertAt, newSegment);
    }
    await _writeJpeg(
      source: source,
      target: target,
      segments: outSegments,
      sosOffset: header.sosOffset,
      cancel: cancel,
    );
    return target;
  }

  // ------------------------------------------------------------ JPEG header

  static _JpegHeader _readJpegHeader(File source) {
    final raf = source.openSync();
    try {
      final length = raf.lengthSync();
      if (length < 4) {
        throw const EngineException('Файл слишком мал для JPEG.');
      }
      final soi = _readAt(raf, 0, 2);
      if (soi[0] != 0xFF || soi[1] != 0xD8) {
        throw const EngineException(
          'Редактирование EXIF поддерживается только для JPEG-файлов.',
        );
      }
      final segments = <Uint8List>[];
      final dropIndices = <int>{};
      var position = 2;
      var sosOffset = -1;
      var exifIndex = -1;
      Uint8List? exifSegment;
      while (position + 2 <= length) {
        final first = _readAt(raf, position, 1)[0];
        if (first != 0xFF) {
          throw const EngineException(
            'Повреждённая структура JPEG: ожидался маркер 0xFF.',
          );
        }
        final markerStart = position;
        var byte = 0xFF;
        while (byte == 0xFF) {
          position++;
          if (position >= length) {
            throw const EngineException(
              'Повреждённый JPEG: неожиданный конец.',
            );
          }
          byte = _readAt(raf, position, 1)[0];
        }
        final marker = byte;
        final dataStart = position + 1;
        if (marker == 0xDA || marker == 0xD9) {
          sosOffset = markerStart;
          break;
        }
        if (marker == 0x00) {
          throw const EngineException('Повреждённый JPEG: маркер 0x00.');
        }
        if (marker >= 0xD0 && marker <= 0xD7) {
          segments.add(Uint8List.fromList(<int>[0xFF, marker]));
          position = dataStart;
          continue;
        }
        if (marker == 0x01) {
          segments.add(Uint8List.fromList(<int>[0xFF, 0x01]));
          position = dataStart;
          continue;
        }
        if (dataStart + 2 > length) {
          throw const EngineException('Повреждённый JPEG: обрыв сегмента.');
        }
        final lenBytes = _readAt(raf, dataStart, 2);
        final segmentLength = (lenBytes[0] << 8) | lenBytes[1];
        if (segmentLength < 2 || dataStart + segmentLength > length) {
          throw const EngineException(
            'Повреждённый JPEG: неверная длина сегмента.',
          );
        }
        final segment = _readAt(raf, markerStart, 2 + segmentLength);
        final index = segments.length;
        segments.add(segment);
        if (marker == 0xE1 &&
            segmentLength >= 8 &&
            segment.length >= 10 &&
            segment[4] == 0x45 && // E
            segment[5] == 0x78 && // x
            segment[6] == 0x69 && // i
            segment[7] == 0x66 && // f
            segment[8] == 0x00 &&
            segment[9] == 0x00) {
          if (exifIndex < 0) {
            exifIndex = index;
            exifSegment = segment;
          } else {
            // Дублирующий EXIF-сегмент может содержать старые значения.
            dropIndices.add(index);
          }
        } else if (marker == 0xE1 && _hasPrefix(segment, 4, _xmpPrefix)) {
          // XMP-копия метаданных: удаляем, чтобы не оставалось старых значений.
          dropIndices.add(index);
        } else if (marker == 0xE1 &&
            _hasPrefix(segment, 4, _xmpExtensionPrefix)) {
          dropIndices.add(index);
        } else if (marker == 0xED) {
          // Photoshop APP13 (IPTC/ресурсы) также может хранить старые подписи.
          dropIndices.add(index);
        }
        position = dataStart + segmentLength;
      }
      if (sosOffset < 0) {
        throw const EngineException(
          'Повреждённый JPEG: не найден сегмент начала сканирования (SOS).',
        );
      }
      return _JpegHeader(
        segments: segments,
        dropIndices: dropIndices,
        exifIndex: exifIndex,
        exifSegment: exifSegment,
        sosOffset: sosOffset,
      );
    } finally {
      raf.closeSync();
    }
  }

  static const List<int> _xmpPrefix = <int>[
    0x68,
    0x74,
    0x74,
    0x70,
    0x3A,
    0x2F,
    0x2F,
    0x6E,
    0x73,
    0x2E,
    0x61,
    0x64,
    0x6F,
    0x62,
    0x65,
    0x2E,
    0x63,
    0x6F,
    0x6D,
    0x2F,
    0x78,
    0x61,
    0x70,
    0x2F,
    0x31,
    0x2E,
    0x30,
    0x2F,
    0x00,
  ];
  static const List<int> _xmpExtensionPrefix = <int>[
    0x68,
    0x74,
    0x74,
    0x70,
    0x3A,
    0x2F,
    0x2F,
    0x6E,
    0x73,
    0x2E,
    0x61,
    0x64,
    0x6F,
    0x62,
    0x65,
    0x2E,
    0x63,
    0x6F,
    0x6D,
    0x2F,
    0x78,
    0x6D,
    0x70,
    0x2F,
    0x65,
    0x78,
    0x74,
    0x65,
    0x6E,
    0x73,
    0x69,
    0x6F,
    0x6E,
    0x2F,
    0x00,
  ];

  static bool _hasPrefix(Uint8List data, int offset, List<int> prefix) {
    if (offset + prefix.length > data.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[offset + i] != prefix[i]) return false;
    }
    return true;
  }

  static Uint8List _readAt(RandomAccessFile raf, int offset, int length) {
    raf.setPositionSync(offset);
    final data = raf.readSync(length);
    if (data.length != length) {
      throw const EngineException(
        'Повреждённый JPEG: неожиданный конец файла.',
      );
    }
    return data;
  }

  static Future<void> _writeJpeg({
    required File source,
    required File target,
    required List<Uint8List> segments,
    required int sosOffset,
    CancellationToken? cancel,
  }) async {
    final sink = target.openWrite();
    try {
      sink.add(<int>[0xFF, 0xD8]);
      for (final segment in segments) {
        cancel?.throwIfCancelled();
        sink.add(segment);
      }
      await for (final chunk in source.openRead(sosOffset)) {
        cancel?.throwIfCancelled();
        sink.add(chunk);
      }
      await sink.flush();
    } finally {
      try {
        await sink.close();
      } on Object {
        // Ошибка закрытия не должна маскировать исходную причину сбоя записи.
      }
    }
  }

  // ------------------------------------------------------------ EXIF segment

  static Uint8List _buildExifSegment(
    Uint8List? existingSegment,
    ExifEditRequest request, {
    CancellationToken? cancel,
  }) {
    Uint8List? originalTiff;
    if (existingSegment != null) {
      originalTiff = Uint8List.sublistView(existingSegment, 10);
    }
    _ParsedTiff? parsed;
    if (originalTiff != null) {
      parsed = _parseTiff(originalTiff);
    }
    final little = parsed?.little ?? true;
    final base = originalTiff == null
        ? Uint8List(8)
        : Uint8List.fromList(originalTiff);
    if (originalTiff == null) {
      // Новый минимальный TIFF-заголовок (little-endian, magic 42).
      base[0] = 0x49;
      base[1] = 0x49;
      base[2] = 0x2A;
      base[3] = 0x00;
    }

    final zeroRanges = <_ByteRange>[];
    if (parsed != null) {
      zeroRanges.add(_ByteRange(parsed.ifd0.offset, parsed.ifd0.totalSize));
    }

    // Карта редактируемых ASCII-тегов IFD0.
    final edits = <int, String?>{
      if (request.imageDescription != null)
        _tagImageDescription: request.imageDescription,
      if (request.artist != null) _tagArtist: request.artist,
      if (request.copyright != null) _tagCopyright: request.copyright,
      if (request.software != null) _tagSoftware: request.software,
      if (request.dateTime != null) _tagDateTime: request.dateTime,
    };

    final newEntries = <_BuildEntry>[];
    _ParsedEntry? oldGpsPointer;
    if (parsed != null) {
      for (final entry in parsed.ifd0.entries) {
        if (entry.tag == _tagGpsIfd) {
          oldGpsPointer = entry;
          continue;
        }
        if (edits.containsKey(entry.tag)) {
          if (entry.externalOffset != null) {
            zeroRanges.add(
              _ByteRange(
                entry.externalOffset!,
                _typeSizes[entry.type]! * entry.count,
              ),
            );
          }
          continue;
        }
        newEntries.add(_BuildEntry.fromParsed(entry));
      }
    }
    for (final edit in edits.entries) {
      final value = edit.value;
      if (value == null || value.isEmpty) continue;
      newEntries.add(_BuildEntry.ascii(edit.key, value));
    }

    _ParsedIfd? oldGpsIfd;
    if (oldGpsPointer != null && parsed != null) {
      try {
        final offset = _readU32(oldGpsPointer.rawField, 0, little);
        oldGpsIfd = _parseIfd(parsed.bytes, offset, little);
      } on Object catch (error) {
        throw EngineException(
          'Повреждённый GPS-блок EXIF: ${error is AppException ? error.message : error}',
        );
      }
    }

    final wantsCoords = request.latitude != null && request.longitude != null;
    final rebuildGps = request.removeGps || wantsCoords;
    List<_BuildEntry>? newGpsEntries;
    if (rebuildGps) {
      if (oldGpsIfd != null) {
        zeroRanges.add(_ByteRange(oldGpsIfd.offset, oldGpsIfd.totalSize));
        for (final entry in oldGpsIfd.entries) {
          if (entry.externalOffset != null) {
            zeroRanges.add(
              _ByteRange(
                entry.externalOffset!,
                _typeSizes[entry.type]! * entry.count,
              ),
            );
          }
        }
      }
      if (wantsCoords) {
        newGpsEntries = _buildGpsEntries(
          oldGpsIfd,
          latitude: request.latitude!,
          longitude: request.longitude!,
          little: little,
        );
      }
    } else if (oldGpsPointer != null) {
      newEntries.add(_BuildEntry.fromParsed(oldGpsPointer));
    }

    cancel?.throwIfCancelled();

    // Затираем старые значения изменённых тегов и удалённый GPS-блок.
    for (final range in zeroRanges) {
      final start = range.offset.clamp(0, base.length);
      final end = (range.offset + range.length).clamp(0, base.length);
      for (var i = start; i < end; i++) {
        base[i] = 0;
      }
    }

    var baseLength = base.length;
    if (baseLength.isOdd) {
      final padded = Uint8List(baseLength + 1)..setRange(0, baseLength, base);
      baseLength += 1;
      // Переходим на дополненный массив.
      final workingBase = padded;
      return _finishTiff(
        base: workingBase,
        entries: newEntries,
        gpsEntries: newGpsEntries,
        nextIfdOffset: parsed?.ifd0.nextOffset ?? 0,
        little: little,
      );
    }
    return _finishTiff(
      base: base,
      entries: newEntries,
      gpsEntries: newGpsEntries,
      nextIfdOffset: parsed?.ifd0.nextOffset ?? 0,
      little: little,
    );
  }

  static Uint8List _finishTiff({
    required Uint8List base,
    required List<_BuildEntry> entries,
    required List<_BuildEntry>? gpsEntries,
    required int nextIfdOffset,
    required bool little,
  }) {
    final newIfd0Offset = base.length;
    _BuildEntry? gpsPointer;
    final entriesWithPointer = List<_BuildEntry>.of(entries);
    if (gpsEntries != null) {
      gpsPointer = _BuildEntry(
        tag: _tagGpsIfd,
        type: _typeLong,
        count: 1,
        rawField: List<int>.filled(4, 0),
      );
      entriesWithPointer.add(gpsPointer);
    }
    entriesWithPointer.sort((a, b) => a.tag.compareTo(b.tag));
    final ifd0BlockSize = _ifdBlockSize(entriesWithPointer);
    var gpsOffset = newIfd0Offset + ifd0BlockSize;
    if (gpsOffset.isOdd) gpsOffset += 1;
    final gpsBlock = gpsEntries == null
        ? Uint8List(0)
        : _serializeIfd(
            entries: gpsEntries,
            nextOffset: 0,
            startOffset: gpsOffset,
            little: little,
          );
    if (gpsPointer != null) {
      gpsPointer.rawField = _u32Bytes(gpsOffset, little);
    }
    final ifd0Block = _serializeIfd(
      entries: entriesWithPointer,
      nextOffset: nextIfdOffset,
      startOffset: newIfd0Offset,
      little: little,
    );
    final padding = gpsOffset - (newIfd0Offset + ifd0BlockSize);
    final tiff = Uint8List(
      newIfd0Offset + ifd0Block.length + padding + gpsBlock.length,
    );
    tiff.setRange(0, base.length, base);
    tiff.setRange(newIfd0Offset, newIfd0Offset + ifd0Block.length, ifd0Block);
    tiff.setRange(
      newIfd0Offset + ifd0Block.length + padding,
      tiff.length,
      gpsBlock,
    );
    // Обновляем смещение IFD0 в заголовке TIFF.
    _writeU32(tiff, 4, newIfd0Offset, little);
    if (tiff.length > 65527) {
      throw const EngineException(
        'Обновлённый блок EXIF превышает допустимый размер JPEG (64 КБ).',
      );
    }
    final segment = Uint8List(4 + 6 + tiff.length);
    segment[0] = 0xFF;
    segment[1] = 0xE1;
    final segmentLength = 2 + 6 + tiff.length;
    segment[2] = (segmentLength >> 8) & 0xFF;
    segment[3] = segmentLength & 0xFF;
    segment[4] = 0x45; // E
    segment[5] = 0x78; // x
    segment[6] = 0x69; // i
    segment[7] = 0x66; // f
    segment[8] = 0x00;
    segment[9] = 0x00;
    segment.setRange(10, segment.length, tiff);
    return segment;
  }

  static int _ifdBlockSize(List<_BuildEntry> entries) {
    var size = 2 + 12 * entries.length + 4;
    for (final entry in entries) {
      if (entry.rawField != null) continue;
      final data = entry.data;
      if (data != null && data.length > 4) {
        size += _padEven(data.length);
      }
    }
    return size;
  }

  static Uint8List _serializeIfd({
    required List<_BuildEntry> entries,
    required int nextOffset,
    required int startOffset,
    required bool little,
  }) {
    final sorted = List<_BuildEntry>.of(entries)
      ..sort((a, b) => a.tag.compareTo(b.tag));
    final headerSize = 2 + 12 * sorted.length + 4;
    final header = Uint8List(headerSize);
    _writeU16(header, 0, sorted.length, little);
    final external = <Uint8List>[];
    var relativeDataOffset = headerSize;
    for (var i = 0; i < sorted.length; i++) {
      final entry = sorted[i];
      final offset = 2 + i * 12;
      _writeU16(header, offset, entry.tag, little);
      _writeU16(header, offset + 2, entry.type, little);
      _writeU32(header, offset + 4, entry.count, little);
      List<int> field;
      if (entry.rawField != null) {
        field = entry.rawField!;
      } else {
        final data = entry.data ?? const <int>[];
        if (data.length <= 4) {
          field = List<int>.filled(4, 0);
          field.setRange(0, data.length, data);
        } else {
          if (relativeDataOffset.isOdd) {
            relativeDataOffset += 1;
          }
          final absoluteOffset = startOffset + relativeDataOffset;
          field = _u32Bytes(absoluteOffset, little);
          final chunk = Uint8List(_padEven(data.length));
          chunk.setRange(0, data.length, data);
          external.add(chunk);
          relativeDataOffset += chunk.length;
        }
      }
      header.setRange(offset + 8, offset + 12, field);
    }
    _writeU32(header, 2 + 12 * sorted.length, nextOffset, little);
    if (relativeDataOffset <= headerSize) return header;
    final total = Uint8List(relativeDataOffset);
    total.setRange(0, headerSize, header);
    var cursor = headerSize;
    for (final chunk in external) {
      total.setRange(cursor, cursor + chunk.length, chunk);
      cursor += chunk.length;
    }
    return total;
  }

  // ------------------------------------------------------------ GPS entries

  static List<_BuildEntry> _buildGpsEntries(
    _ParsedIfd? oldGps, {
    required double latitude,
    required double longitude,
    required bool little,
  }) {
    final map = <int, _BuildEntry>{};
    if (oldGps != null) {
      for (final entry in oldGps.entries) {
        if (entry.tag <= 0x0004) continue;
        map[entry.tag] = _BuildEntry.fromParsed(entry);
      }
    }
    map[0x0000] = _BuildEntry(
      tag: 0x0000,
      type: _typeByte,
      count: 4,
      rawField: <int>[2, 3, 0, 0],
    );
    map[0x0001] = _BuildEntry.ascii(0x0001, latitude < 0 ? 'S' : 'N');
    map[0x0002] = _BuildEntry(
      tag: 0x0002,
      type: _typeRational,
      count: 3,
      data: _gpsDmsRational(latitude.abs(), little),
    );
    map[0x0003] = _BuildEntry.ascii(0x0003, longitude < 0 ? 'W' : 'E');
    map[0x0004] = _BuildEntry(
      tag: 0x0004,
      type: _typeRational,
      count: 3,
      data: _gpsDmsRational(longitude.abs(), little),
    );
    final list = map.values.toList()..sort((a, b) => a.tag.compareTo(b.tag));
    return list;
  }

  static Uint8List _gpsDmsRational(double absoluteDegrees, bool little) {
    var degrees = absoluteDegrees.floor();
    final minutesFull = (absoluteDegrees - degrees) * 60.0;
    var minutes = minutesFull.floor();
    var secondsScaled = ((minutesFull - minutes) * 60.0 * 10000).round();
    if (secondsScaled >= 600000) {
      secondsScaled -= 600000;
      minutes++;
    }
    if (minutes >= 60) {
      minutes -= 60;
      degrees++;
    }
    final bytes = Uint8List(24);
    _writeU32(bytes, 0, degrees, little);
    _writeU32(bytes, 4, 1, little);
    _writeU32(bytes, 8, minutes, little);
    _writeU32(bytes, 12, 1, little);
    _writeU32(bytes, 16, secondsScaled, little);
    _writeU32(bytes, 20, 10000, little);
    return bytes;
  }

  // ------------------------------------------------------------ TIFF parsing

  static _ParsedTiff _parseTiff(Uint8List bytes) {
    if (bytes.length < 8) {
      throw const EngineException(
        'Повреждённый блок EXIF: TIFF-заголовок слишком мал.',
      );
    }
    final little = bytes[0] == 0x49 && bytes[1] == 0x49;
    final big = bytes[0] == 0x4D && bytes[1] == 0x4D;
    if (!little && !big) {
      throw const EngineException(
        'Повреждённый блок EXIF: неизвестный порядок байт.',
      );
    }
    if (_readU16(bytes, 2, little) != 42) {
      throw const EngineException(
        'Повреждённый блок EXIF: неверная сигнатура TIFF.',
      );
    }
    final ifd0Offset = _readU32(bytes, 4, little);
    final ifd0 = _parseIfd(bytes, ifd0Offset, little);
    return _ParsedTiff(bytes: bytes, ifd0: ifd0, little: little);
  }

  static _ParsedIfd _parseIfd(Uint8List bytes, int offset, bool little) {
    if (offset < 0 || offset + 2 > bytes.length) {
      throw const EngineException('Повреждённый блок EXIF: IFD вне границ.');
    }
    final count = _readU16(bytes, offset, little);
    final totalSize = 2 + 12 * count + 4;
    if (offset + totalSize > bytes.length) {
      throw const EngineException(
        'Повреждённый блок EXIF: обрезана таблица IFD.',
      );
    }
    final entries = <_ParsedEntry>[];
    for (var i = 0; i < count; i++) {
      final entryOffset = offset + 2 + i * 12;
      final tag = _readU16(bytes, entryOffset, little);
      final type = _readU16(bytes, entryOffset + 2, little);
      final entryCount = _readU32(bytes, entryOffset + 4, little);
      final typeSize = _typeSizes[type];
      if (typeSize == null) {
        throw EngineException(
          'Повреждённый блок EXIF: тип $type не поддерживается.',
        );
      }
      final dataLength = typeSize * entryCount;
      if (dataLength < 0 || dataLength > 16 * 1024 * 1024) {
        throw const EngineException(
          'Повреждённый блок EXIF: недопустимый размер тега.',
        );
      }
      final rawField = List<int>.from(
        bytes.sublist(entryOffset + 8, entryOffset + 12),
      );
      int? externalOffset;
      Uint8List data;
      if (dataLength <= 4) {
        data = Uint8List.fromList(rawField.sublist(0, dataLength));
      } else {
        externalOffset = _readU32(rawField, 0, little);
        if (externalOffset + dataLength > bytes.length) {
          throw const EngineException(
            'Повреждённый блок EXIF: данные тега вне границ.',
          );
        }
        data = Uint8List.fromList(
          bytes.sublist(externalOffset, externalOffset + dataLength),
        );
      }
      entries.add(
        _ParsedEntry(
          tag: tag,
          type: type,
          count: entryCount,
          rawField: rawField,
          data: data,
          externalOffset: externalOffset,
        ),
      );
    }
    final nextOffset = _readU32(bytes, offset + 2 + 12 * count, little);
    return _ParsedIfd(
      offset: offset,
      totalSize: totalSize,
      entries: entries,
      nextOffset: nextOffset,
    );
  }

  // ------------------------------------------------------------ byte helpers

  static int _padEven(int value) => value.isOdd ? value + 1 : value;

  static int _readU16(List<int> bytes, int offset, bool little) {
    if (offset + 2 > bytes.length) return 0;
    return little
        ? bytes[offset] | (bytes[offset + 1] << 8)
        : (bytes[offset] << 8) | bytes[offset + 1];
  }

  static int _readU32(List<int> bytes, int offset, bool little) {
    if (offset + 4 > bytes.length) return 0;
    return little
        ? bytes[offset] |
              (bytes[offset + 1] << 8) |
              (bytes[offset + 2] << 16) |
              (bytes[offset + 3] << 24)
        : (bytes[offset] << 24) |
              (bytes[offset + 1] << 16) |
              (bytes[offset + 2] << 8) |
              bytes[offset + 3];
  }

  static void _writeU16(Uint8List bytes, int offset, int value, bool little) {
    if (little) {
      bytes[offset] = value & 0xFF;
      bytes[offset + 1] = (value >> 8) & 0xFF;
    } else {
      bytes[offset] = (value >> 8) & 0xFF;
      bytes[offset + 1] = value & 0xFF;
    }
  }

  static void _writeU32(Uint8List bytes, int offset, int value, bool little) {
    if (little) {
      bytes[offset] = value & 0xFF;
      bytes[offset + 1] = (value >> 8) & 0xFF;
      bytes[offset + 2] = (value >> 16) & 0xFF;
      bytes[offset + 3] = (value >> 24) & 0xFF;
    } else {
      bytes[offset] = (value >> 24) & 0xFF;
      bytes[offset + 1] = (value >> 16) & 0xFF;
      bytes[offset + 2] = (value >> 8) & 0xFF;
      bytes[offset + 3] = value & 0xFF;
    }
  }

  static List<int> _u32Bytes(int value, bool little) {
    final data = Uint8List(4);
    _writeU32(data, 0, value, little);
    return data;
  }
}

class _JpegHeader {
  const _JpegHeader({
    required this.segments,
    required this.dropIndices,
    required this.exifIndex,
    required this.exifSegment,
    required this.sosOffset,
  });

  final List<Uint8List> segments;
  final Set<int> dropIndices;
  final int exifIndex;
  final Uint8List? exifSegment;
  final int sosOffset;
}

class _ByteRange {
  const _ByteRange(this.offset, this.length);

  final int offset;
  final int length;
}

class _ParsedTiff {
  const _ParsedTiff({
    required this.bytes,
    required this.ifd0,
    required this.little,
  });

  final Uint8List bytes;
  final _ParsedIfd ifd0;
  final bool little;
}

class _ParsedIfd {
  const _ParsedIfd({
    required this.offset,
    required this.totalSize,
    required this.entries,
    required this.nextOffset,
  });

  final int offset;
  final int totalSize;
  final List<_ParsedEntry> entries;
  final int nextOffset;
}

class _ParsedEntry {
  const _ParsedEntry({
    required this.tag,
    required this.type,
    required this.count,
    required this.rawField,
    required this.data,
    required this.externalOffset,
  });

  final int tag;
  final int type;
  final int count;
  final List<int> rawField;
  final Uint8List data;
  final int? externalOffset;
}

class _BuildEntry {
  _BuildEntry({
    required this.tag,
    required this.type,
    required this.count,
    this.rawField,
    this.data,
  });

  factory _BuildEntry.fromParsed(_ParsedEntry entry) {
    final dataLength = JpegExifEditor._typeSizes[entry.type]! * entry.count;
    if (dataLength <= 4) {
      return _BuildEntry(
        tag: entry.tag,
        type: entry.type,
        count: entry.count,
        rawField: List<int>.of(entry.rawField),
      );
    }
    return _BuildEntry(
      tag: entry.tag,
      type: entry.type,
      count: entry.count,
      data: Uint8List.fromList(entry.data),
    );
  }

  factory _BuildEntry.ascii(int tag, String value) {
    final bytes = <int>[...utf8.encode(value), 0];
    if (bytes.length <= 4) {
      final field = List<int>.filled(4, 0);
      field.setRange(0, bytes.length, bytes);
      return _BuildEntry(
        tag: tag,
        type: JpegExifEditor._typeAscii,
        count: bytes.length,
        rawField: field,
      );
    }
    return _BuildEntry(
      tag: tag,
      type: JpegExifEditor._typeAscii,
      count: bytes.length,
      data: Uint8List.fromList(bytes),
    );
  }

  final int tag;
  final int type;
  final int count;

  /// Готовое 4-байтовое поле значения (inline-значение или смещение).
  List<int>? rawField;

  /// Данные значения (для значений > 4 байт размещаются в хвосте IFD).
  Uint8List? data;
}
