import 'dart:io';
import 'dart:typed_data';

/// Ошибка чтения контейнера OLE Compound File Binary (CFB).
class CfbFormatException implements Exception {
  const CfbFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

const int _freeSect = 0xFFFFFFFF;
const int _endOfChain = 0xFFFFFFFE;
const int _noStream = 0xFFFFFFFF;
const int _maxRegularSector = 0xFFFFFFFA;

class _DirEntry {
  _DirEntry({
    required this.name,
    required this.objectType,
    required this.left,
    required this.right,
    required this.child,
    required this.startSector,
    required this.size,
  });

  final String name;

  /// 1 — storage, 2 — stream, 5 — root storage.
  final int objectType;
  final int left;
  final int right;
  final int child;
  final int startSector;
  final int size;
}

/// Минимальный ридер OLE Compound File Binary (MS-CFB), достаточный для
/// разбора Outlook MSG: заголовок 512 байт, сектора 512/4096, DIFAT/FAT,
/// directory entries (UTF-16LE), mini stream + miniFAT для потоков < cutoff.
///
/// Поддерживаются версии 3 (512 байт) и 4 (4096 байт). Все ошибки структуры
/// сообщаются через [CfbFormatException].
class CfbReader {
  CfbReader._(
    this._data,
    this._fat,
    this._miniFat,
    this._miniStream,
    this._streams, {
    required this.sectorSize,
    required this.miniSectorSize,
    required this.miniCutoff,
  });

  final Uint8List _data;
  final int sectorSize;
  final int miniSectorSize;
  final int miniCutoff;
  final Uint32List _fat;
  final Uint32List _miniFat;
  final Uint8List _miniStream;
  final Map<String, _DirEntry> _streams;

  /// Открывает CFB-контейнер из байтов.
  static CfbReader open(List<int> bytes) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (data.length < 512) {
      throw const CfbFormatException(
        'Файл MSG слишком мал: отсутствует заголовок OLE/CFB (512 байт).',
      );
    }
    const signature = <int>[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < signature.length; i++) {
      if (data[i] != signature[i]) {
        throw const CfbFormatException(
          'Неверная сигнатура файла MSG: ожидается OLE/CFB '
          '(D0 CF 11 E0 A1 B1 1A E1).',
        );
      }
    }
    final majorVersion = _u16(data, 0x1A);
    final byteOrder = _u16(data, 0x1C);
    if (byteOrder != 0xFFFE) {
      throw const CfbFormatException(
        'Повреждённый заголовок OLE/CFB: неверный порядок байтов.',
      );
    }
    if (majorVersion != 3 && majorVersion != 4) {
      throw CfbFormatException(
        'Неподдерживаемая версия OLE/CFB: $majorVersion (ожидается 3 или 4).',
      );
    }
    final sectorShift = _u16(data, 0x1E);
    if (sectorShift != 9 && sectorShift != 12) {
      throw CfbFormatException(
        'Повреждённый заголовок OLE/CFB: недопустимый размер сектора '
        '(shift=$sectorShift).',
      );
    }
    final sectorSize = 1 << sectorShift;
    final miniShift = _u16(data, 0x20);
    if (miniShift != 6) {
      throw CfbFormatException(
        'Повреждённый заголовок OLE/CFB: недопустимый размер мини-сектора '
        '(shift=$miniShift).',
      );
    }
    final miniSectorSize = 1 << miniShift;
    final numFatSectors = _u32(data, 0x2C);
    final firstDirSector = _u32(data, 0x30);
    var miniCutoff = _u32(data, 0x38);
    if (miniCutoff == 0) miniCutoff = 4096;
    final firstMiniFatSector = _u32(data, 0x3C);
    final numMiniFatSectors = _u32(data, 0x40);
    final firstDifatSector = _u32(data, 0x44);
    final numDifatSectors = _u32(data, 0x48);

    final maxSectors = data.length ~/ sectorSize + 2;
    if (numFatSectors > maxSectors ||
        numMiniFatSectors > maxSectors ||
        numDifatSectors > maxSectors) {
      throw const CfbFormatException(
        'Повреждённый заголовок OLE/CFB: слишком большое число служебных '
        'секторов.',
      );
    }

    Uint8List readSector(int sectorId) {
      if (sectorId < 0 || sectorId > _maxRegularSector) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: недопустимый номер сектора $sectorId.',
        );
      }
      final offset = (sectorId + 1) * sectorSize;
      if (offset >= data.length) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: сектор $sectorId за пределами файла.',
        );
      }
      final available = data.length - offset;
      if (available >= sectorSize) {
        return Uint8List.sublistView(data, offset, offset + sectorSize);
      }
      final padded = Uint8List(sectorSize);
      padded.setRange(0, available, data, offset);
      return padded;
    }

    // DIFAT: 109 ссылок в заголовке + цепочка DIFAT-секторов.
    final fatSectorIds = <int>[];
    for (var i = 0; i < 109; i++) {
      final id = _u32(data, 0x4C + i * 4);
      if (id != _freeSect) fatSectorIds.add(id);
    }
    var difatSector = firstDifatSector;
    final difatLimit = numDifatSectors > 0 ? numDifatSectors : maxSectors;
    final difatSeen = <int>{};
    var difatCount = 0;
    final entriesPerSector = sectorSize ~/ 4;
    while (difatSector != _endOfChain &&
        difatSector != _freeSect &&
        difatCount < difatLimit &&
        fatSectorIds.length < numFatSectors) {
      if (!difatSeen.add(difatSector)) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: цикл в цепочке DIFAT.',
        );
      }
      final sector = readSector(difatSector);
      for (var i = 0; i < entriesPerSector - 1; i++) {
        final id = _u32(sector, i * 4);
        if (id != _freeSect) fatSectorIds.add(id);
      }
      difatSector = _u32(sector, (entriesPerSector - 1) * 4);
      difatCount++;
    }
    if (fatSectorIds.length < numFatSectors) {
      throw const CfbFormatException(
        'Повреждённый OLE/CFB: таблица FAT неполная.',
      );
    }
    final fatSectorCount = numFatSectors;
    final fat = Uint32List(fatSectorCount * entriesPerSector);
    for (var i = 0; i < fatSectorCount; i++) {
      final sector = readSector(fatSectorIds[i]);
      for (var j = 0; j < entriesPerSector; j++) {
        fat[i * entriesPerSector + j] = _u32(sector, j * 4);
      }
    }

    Uint8List readFatChain(int startSector, int? expectedSize) {
      if (expectedSize != null && expectedSize <= 0) return Uint8List(0);
      if (expectedSize != null && expectedSize > data.length * 2 + sectorSize) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: некорректный размер потока '
          '($expectedSize байт).',
        );
      }
      final out = BytesBuilder(copy: false);
      var sector = startSector;
      final visited = <int>{};
      final maxSteps = data.length ~/ sectorSize + 2;
      var steps = 0;
      while (sector != _endOfChain) {
        if (sector >= _maxRegularSector) {
          throw CfbFormatException(
            'Повреждённый OLE/CFB: недопустимая ссылка в цепочке FAT '
            '($sector).',
          );
        }
        if (sector >= fat.length) {
          throw CfbFormatException(
            'Повреждённый OLE/CFB: сектор $sector вне таблицы FAT.',
          );
        }
        if (!visited.add(sector)) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: цикл в цепочке секторов FAT.',
          );
        }
        if (++steps > maxSteps) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: слишком длинная цепочка секторов.',
          );
        }
        out.add(readSector(sector));
        sector = fat[sector];
        if (expectedSize != null && out.length >= expectedSize) break;
      }
      final result = out.takeBytes();
      if (expectedSize != null) {
        if (result.length < expectedSize) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: поток короче заявленного размера.',
          );
        }
        return Uint8List.sublistView(result, 0, expectedSize);
      }
      return result;
    }

    final directoryBytes = readFatChain(firstDirSector, null);
    final dirEntryCount = directoryBytes.length ~/ 128;
    if (dirEntryCount == 0) {
      throw const CfbFormatException('Повреждённый OLE/CFB: каталог пуст.');
    }
    final entries = <_DirEntry>[];
    for (var i = 0; i < dirEntryCount; i++) {
      final base = i * 128;
      final nameLength = _u16(directoryBytes, base + 0x40);
      final nameBytes = nameLength >= 2
          ? (nameLength > 64 ? 64 : nameLength) - 2
          : 0;
      final name = _decodeUtf16Le(directoryBytes, base, nameBytes);
      final objectType = directoryBytes[base + 0x42];
      var size = _u64(directoryBytes, base + 0x78);
      if (majorVersion == 3) {
        size = _u32(directoryBytes, base + 0x78);
      }
      entries.add(
        _DirEntry(
          name: name,
          objectType: objectType,
          left: _u32(directoryBytes, base + 0x44),
          right: _u32(directoryBytes, base + 0x48),
          child: _u32(directoryBytes, base + 0x4C),
          startSector: _u32(directoryBytes, base + 0x74),
          size: size,
        ),
      );
    }

    var rootIndex = 0;
    if (entries.isEmpty || entries[0].objectType != 5) {
      rootIndex = entries.indexWhere((e) => e.objectType == 5);
      if (rootIndex < 0) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: не найден корневой каталог.',
        );
      }
    }
    final root = entries[rootIndex];

    final streams = <String, _DirEntry>{};
    final visitedIds = <int>{};
    void walk(int id, String parentPath, int depth) {
      // Запас по глубине для вложенных MSG-хранилищ (AttachMethod=5);
      // от циклов защищает visitedIds.
      if (id == _noStream || id >= entries.length || depth > 256) return;
      if (!visitedIds.add(id)) return;
      final entry = entries[id];
      walk(entry.left, parentPath, depth + 1);
      final path = parentPath.isEmpty
          ? entry.name
          : '$parentPath/${entry.name}';
      if (entry.objectType == 2) {
        streams[path] = entry;
      } else if (entry.objectType == 1) {
        walk(entry.child, path, depth + 1);
      }
      walk(entry.right, parentPath, depth + 1);
    }

    walk(root.child, '', 0);

    // Мини-поток и miniFAT.
    var miniStream = Uint8List(0);
    if (root.size > 0) {
      miniStream = readFatChain(root.startSector, root.size);
    }
    final miniFatIds = <int>[];
    if (numMiniFatSectors > 0) {
      var sector = firstMiniFatSector;
      final seen = <int>{};
      for (var i = 0; i < numMiniFatSectors; i++) {
        if (sector >= _maxRegularSector || sector >= fat.length) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: цепочка miniFAT выходит за пределы файла.',
          );
        }
        if (!seen.add(sector)) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: цикл в цепочке miniFAT.',
          );
        }
        miniFatIds.add(sector);
        sector = fat[sector];
      }
    } else if (firstMiniFatSector != _endOfChain &&
        firstMiniFatSector != _freeSect) {
      var sector = firstMiniFatSector;
      final seen = <int>{};
      var steps = 0;
      while (sector != _endOfChain) {
        if (sector >= _maxRegularSector || sector >= fat.length) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: цепочка miniFAT выходит за пределы файла.',
          );
        }
        if (!seen.add(sector)) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: цикл в цепочке miniFAT.',
          );
        }
        miniFatIds.add(sector);
        sector = fat[sector];
        if (++steps > maxSectors) {
          throw const CfbFormatException(
            'Повреждённый OLE/CFB: слишком длинная цепочка miniFAT.',
          );
        }
      }
    }
    final miniFat = Uint32List(miniFatIds.length * entriesPerSector);
    for (var i = 0; i < miniFatIds.length; i++) {
      final sector = readSector(miniFatIds[i]);
      for (var j = 0; j < entriesPerSector; j++) {
        miniFat[i * entriesPerSector + j] = _u32(sector, j * 4);
      }
    }

    return CfbReader._(
      data,
      fat,
      miniFat,
      miniStream,
      streams,
      sectorSize: sectorSize,
      miniSectorSize: miniSectorSize,
      miniCutoff: miniCutoff,
    );
  }

  /// Открывает CFB-контейнер из файла.
  static Future<CfbReader> openFile(File file) async {
    final bytes = await file.readAsBytes();
    return open(bytes);
  }

  /// Пути всех потоков контейнера (через `/` от корня).
  List<String> listStreams() {
    final names = _streams.keys.toList(growable: false)..sort();
    return names;
  }

  /// Есть ли в контейнере поток с указанным путём.
  bool hasStream(String path) => _streams.containsKey(path);

  /// Читает поток или возвращает `null`, если его нет.
  Uint8List? tryReadStream(String path) {
    final entry = _streams[path];
    if (entry == null) return null;
    return _readEntry(entry);
  }

  /// Читает поток; отсутствие потока — ошибка [CfbFormatException].
  Uint8List readStream(String path) {
    final entry = _streams[path];
    if (entry == null) {
      throw CfbFormatException('В файле MSG отсутствует поток «$path».');
    }
    return _readEntry(entry);
  }

  Uint8List _readEntry(_DirEntry entry) {
    final size = entry.size;
    if (size <= 0) return Uint8List(0);
    if (size > _data.length * 2 + sectorSize) {
      throw CfbFormatException(
        'Повреждённый OLE/CFB: некорректный размер потока «${entry.name}» '
        '($size байт).',
      );
    }
    if (size < miniCutoff) {
      return _readMiniChain(entry.startSector, size);
    }
    return _readFatChainPublic(entry.startSector, size);
  }

  Uint8List _readFatChainPublic(int startSector, int size) {
    final out = BytesBuilder(copy: false);
    var sector = startSector;
    final visited = <int>{};
    final maxSteps = _data.length ~/ sectorSize + 2;
    var steps = 0;
    while (sector != _endOfChain && out.length < size) {
      if (sector >= _maxRegularSector) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: недопустимая ссылка в цепочке FAT '
          '($sector).',
        );
      }
      if (sector >= _fat.length) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: сектор $sector вне таблицы FAT.',
        );
      }
      if (!visited.add(sector)) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: цикл в цепочке секторов FAT.',
        );
      }
      if (++steps > maxSteps) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: слишком длинная цепочка секторов.',
        );
      }
      out.add(_readSectorById(sector));
      sector = _fat[sector];
    }
    final bytes = out.takeBytes();
    if (bytes.length < size) {
      throw const CfbFormatException(
        'Повреждённый OLE/CFB: поток короче заявленного размера.',
      );
    }
    return Uint8List.sublistView(bytes, 0, size);
  }

  Uint8List _readMiniChain(int startSector, int size) {
    if (_miniStream.isEmpty) {
      throw const CfbFormatException(
        'Повреждённый OLE/CFB: отсутствует мини-поток для малого потока.',
      );
    }
    final out = BytesBuilder(copy: false);
    var sector = startSector;
    final visited = <int>{};
    final maxSteps = _miniFat.length + 2;
    var steps = 0;
    while (sector != _endOfChain && out.length < size) {
      if (sector >= _maxRegularSector) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: недопустимая ссылка в miniFAT ($sector).',
        );
      }
      if (sector >= _miniFat.length) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: мини-сектор $sector вне miniFAT.',
        );
      }
      if (!visited.add(sector)) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: цикл в цепочке мини-секторов.',
        );
      }
      if (++steps > maxSteps) {
        throw const CfbFormatException(
          'Повреждённый OLE/CFB: слишком длинная цепочка мини-секторов.',
        );
      }
      final offset = sector * miniSectorSize;
      if (offset < 0 || offset >= _miniStream.length) {
        throw CfbFormatException(
          'Повреждённый OLE/CFB: мини-сектор $sector за пределами мини-потока.',
        );
      }
      final available = _miniStream.length - offset;
      if (available >= miniSectorSize) {
        out.add(
          Uint8List.sublistView(_miniStream, offset, offset + miniSectorSize),
        );
      } else {
        final padded = Uint8List(miniSectorSize);
        padded.setRange(0, available, _miniStream, offset);
        out.add(padded);
      }
      sector = _miniFat[sector];
    }
    final bytes = out.takeBytes();
    if (bytes.length < size) {
      throw const CfbFormatException(
        'Повреждённый OLE/CFB: мини-поток короче заявленного размера.',
      );
    }
    return Uint8List.sublistView(bytes, 0, size);
  }

  Uint8List _readSectorById(int sectorId) {
    final offset = (sectorId + 1) * sectorSize;
    if (offset < 0 || offset >= _data.length) {
      throw CfbFormatException(
        'Повреждённый OLE/CFB: сектор $sectorId за пределами файла.',
      );
    }
    final available = _data.length - offset;
    if (available >= sectorSize) {
      return Uint8List.sublistView(_data, offset, offset + sectorSize);
    }
    final padded = Uint8List(sectorSize);
    padded.setRange(0, available, _data, offset);
    return padded;
  }
}

int _u16(Uint8List data, int offset) {
  if (offset < 0 || offset + 2 > data.length) {
    throw const CfbFormatException('Повреждённый OLE/CFB: выход за границы.');
  }
  return data[offset] | (data[offset + 1] << 8);
}

int _u32(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) {
    throw const CfbFormatException('Повреждённый OLE/CFB: выход за границы.');
  }
  return data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);
}

int _u64(Uint8List data, int offset) {
  final low = _u32(data, offset);
  final high = _u32(data, offset + 4);
  return high * 0x100000000 + low;
}

String _decodeUtf16Le(Uint8List data, int offset, int byteLength) {
  final units = <int>[];
  final end = offset + byteLength;
  for (var i = offset; i + 1 < end; i += 2) {
    final unit = data[i] | (data[i + 1] << 8);
    if (unit == 0) break;
    units.add(unit);
  }
  return String.fromCharCodes(units);
}
