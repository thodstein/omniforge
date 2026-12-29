import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/mail/eml_parser.dart';
import 'package:omniforge/core/mail/mail_charset.dart';
import 'package:omniforge/core/mail/msg_parser.dart';

const int _freeSect = 0xFFFFFFFF;
const int _endOfChain = 0xFFFFFFFE;
const int _fatSect = 0xFFFFFFFD;
const int _noStream = 0xFFFFFFFF;

void _writeU16(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >> 8) & 0xFF;
}

void _writeU32(Uint8List data, int offset, int value) {
  data[offset] = value & 0xFF;
  data[offset + 1] = (value >> 8) & 0xFF;
  data[offset + 2] = (value >> 16) & 0xFF;
  data[offset + 3] = (value >> 24) & 0xFF;
}

Uint8List _u32ListBytes(List<int> values) {
  final out = Uint8List(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    _writeU32(out, i * 4, values[i]);
  }
  return out;
}

/// Минимальный генератор OLE/CFB (v3, сектор 512 байт, мини-сектор 64 байта)
/// для синтетических MSG в тестах.
///
/// [streams] — карта «путь → байты»; путь с `/` означает поток во вложенном
/// хранилище (один уровень вложенности, как в MSG).
Uint8List buildCfb(Map<String, List<int>> streams, {int miniCutoff = 4096}) {
  const sectorSize = 512;
  const miniSectorSize = 64;

  final storageOrder = <String>[];
  final storageChildren = <String, List<String>>{};
  final topItems = <String>[];
  final streamPaths = <String>[];
  for (final entry in streams.entries) {
    final path = entry.key;
    streamPaths.add(path);
    final slash = path.indexOf('/');
    if (slash < 0) {
      topItems.add('F:$path');
    } else {
      final storage = path.substring(0, slash);
      final child = path.substring(slash + 1);
      if (!storageChildren.containsKey(storage)) {
        storageOrder.add(storage);
        storageChildren[storage] = <String>[];
        topItems.add('S:$storage');
      }
      storageChildren[storage]!.add(child);
    }
  }

  // Мини-поток и miniFAT.
  final miniChunks = <Uint8List>[];
  final miniFat = <int>[];
  final startMini = <String, int>{};
  final startLargeIndex = <String, int>{};
  final largePaths = <String>[];
  final largeSectorCounts = <String, int>{};

  int align512(int value) =>
      ((value + sectorSize - 1) ~/ sectorSize) * sectorSize;

  for (final path in streamPaths) {
    final data = streams[path]!;
    final size = data.length;
    if (size == 0) {
      startMini[path] = _endOfChain;
      continue;
    }
    if (size < miniCutoff) {
      final count = (size + miniSectorSize - 1) ~/ miniSectorSize;
      final start = miniFat.length;
      for (var i = 0; i < count; i++) {
        miniFat.add(i == count - 1 ? _endOfChain : start + i + 1);
        final chunk = Uint8List(miniSectorSize);
        final from = i * miniSectorSize;
        final to = from + miniSectorSize > size ? size : from + miniSectorSize;
        chunk.setRange(0, to - from, data, from);
        miniChunks.add(chunk);
      }
      startMini[path] = start;
    } else {
      startLargeIndex[path] = largePaths.length;
      largePaths.add(path);
      largeSectorCounts[path] = (size + sectorSize - 1) ~/ sectorSize;
    }
  }
  final miniStreamBytes = BytesBuilder(copy: false);
  for (final chunk in miniChunks) {
    miniStreamBytes.add(chunk);
  }
  final miniStreamData = miniStreamBytes.takeBytes();
  final miniStreamLogicalSize = miniStreamData.length;
  final miniStreamSectors = miniStreamData.isEmpty
      ? 0
      : align512(miniStreamData.length) ~/ sectorSize;

  final miniFatData = miniFat.isEmpty
      ? Uint8List(0)
      : _u32ListBytes(<int>[
          ...miniFat,
          ...List<int>.filled(
            align512(miniFat.length * 4) ~/ 4 - miniFat.length,
            _freeSect,
          ),
        ]);
  final miniFatSectors = miniFatData.isEmpty
      ? 0
      : miniFatData.length ~/ sectorSize;

  // Каталог.
  final entryIds = <String, int>{};
  var nextId = 1;
  for (final item in topItems) {
    entryIds[item] = nextId++;
    if (item.startsWith('S:')) {
      final storage = item.substring(2);
      for (final child in storageChildren[storage]!) {
        entryIds['F:$storage/$child'] = nextId++;
      }
    }
  }
  final entryCount = nextId;
  final dirBytes = Uint8List(entryCount * 128);
  final dirSectorCount = (entryCount * 128 + sectorSize - 1) ~/ sectorSize;

  // Планирование секторов FAT (порядок: mini stream, miniFAT, крупные потоки,
  // каталог, затем FAT).
  var nextSector = 0;
  final chains = <List<int>>[];
  int allocateChain(int count, {int? fillStart}) {
    final start = fillStart ?? nextSector;
    if (fillStart == null) nextSector += count;
    chains.add(<int>[for (var i = 0; i < count; i++) start + i]);
    return start;
  }

  final miniStreamStart = miniStreamSectors > 0
      ? allocateChain(miniStreamSectors)
      : _endOfChain;
  final miniFatStart = miniFatSectors > 0
      ? allocateChain(miniFatSectors)
      : _endOfChain;
  final largeStarts = <String, int>{};
  for (final path in largePaths) {
    largeStarts[path] = allocateChain(largeSectorCounts[path]!);
  }
  final dirStart = allocateChain(dirSectorCount);
  final usedSectors = nextSector;
  var fatSectorCount = 1;
  while (usedSectors + fatSectorCount > fatSectorCount * 128) {
    fatSectorCount++;
  }
  final fatSectorIds = <int>[
    for (var i = 0; i < fatSectorCount; i++) usedSectors + i,
  ];
  final totalSectors = usedSectors + fatSectorCount;

  final fat = List<int>.filled(fatSectorCount * 128, _freeSect);
  for (final chain in chains) {
    for (var i = 0; i < chain.length; i++) {
      fat[chain[i]] = i == chain.length - 1 ? _endOfChain : chain[i + 1];
    }
  }
  for (final id in fatSectorIds) {
    fat[id] = _fatSect;
  }

  // Заполнение directory entries.
  void writeEntry({
    required int id,
    required String name,
    required int objectType,
    required int left,
    required int right,
    required int child,
    required int startSector,
    required int size,
  }) {
    final base = id * 128;
    var units = name.codeUnits;
    if (units.length > 31) units = units.sublist(0, 31);
    for (var i = 0; i < units.length; i++) {
      _writeU16(dirBytes, base + i * 2, units[i]);
    }
    _writeU16(dirBytes, base + units.length * 2, 0);
    _writeU16(dirBytes, base + 0x40, (units.length + 1) * 2);
    dirBytes[base + 0x42] = objectType;
    dirBytes[base + 0x43] = 1;
    _writeU32(dirBytes, base + 0x44, left);
    _writeU32(dirBytes, base + 0x48, right);
    _writeU32(dirBytes, base + 0x4C, child);
    _writeU32(dirBytes, base + 0x74, startSector);
    _writeU32(dirBytes, base + 0x78, size);
    _writeU32(dirBytes, base + 0x7C, 0);
  }

  int streamStart(String path) {
    if (startMini.containsKey(path) && !largeStarts.containsKey(path)) {
      return startMini[path]!;
    }
    return largeStarts[path] ?? _endOfChain;
  }

  _writeU32(
    dirBytes,
    0x4C,
    topItems.isEmpty ? _noStream : entryIds[topItems.first]!,
  );
  writeEntry(
    id: 0,
    name: 'Root Entry',
    objectType: 5,
    left: _noStream,
    right: _noStream,
    child: topItems.isEmpty ? _noStream : entryIds[topItems.first]!,
    startSector: miniStreamStart,
    size: miniStreamLogicalSize,
  );

  for (var i = 0; i < topItems.length; i++) {
    final item = topItems[i];
    final id = entryIds[item]!;
    final right = i + 1 < topItems.length
        ? entryIds[topItems[i + 1]]!
        : _noStream;
    if (item.startsWith('S:')) {
      final storage = item.substring(2);
      final children = storageChildren[storage]!;
      final childIds = <int>[
        for (final child in children) entryIds['F:$storage/$child']!,
      ];
      writeEntry(
        id: id,
        name: storage,
        objectType: 1,
        left: _noStream,
        right: right,
        child: childIds.isEmpty ? _noStream : childIds.first,
        startSector: 0,
        size: 0,
      );
      for (var c = 0; c < children.length; c++) {
        final childPath = '$storage/${children[c]}';
        final childId = childIds[c];
        final data = streams[childPath]!;
        writeEntry(
          id: childId,
          name: children[c],
          objectType: 2,
          left: _noStream,
          right: c + 1 < children.length ? childIds[c + 1] : _noStream,
          child: _noStream,
          startSector: streamStart(childPath),
          size: data.length,
        );
      }
    } else {
      final path = item.substring(2);
      final data = streams[path]!;
      writeEntry(
        id: id,
        name: path,
        objectType: 2,
        left: _noStream,
        right: right,
        child: _noStream,
        startSector: streamStart(path),
        size: data.length,
      );
    }
  }

  // Сборка секторов.
  final sectors = <Uint8List>[
    for (var i = 0; i < totalSectors; i++) Uint8List(sectorSize),
  ];
  void place(int start, Uint8List data) {
    var offset = start;
    for (var done = 0; done < data.length; done += sectorSize) {
      final end = done + sectorSize > data.length
          ? data.length
          : done + sectorSize;
      sectors[offset].setRange(0, end - done, data, done);
      offset++;
    }
  }

  if (miniStreamSectors > 0) place(miniStreamStart, miniStreamData);
  if (miniFatSectors > 0) place(miniFatStart, miniFatData);
  for (final path in largePaths) {
    final data = streams[path]!;
    place(largeStarts[path]!, Uint8List.fromList(data));
  }
  place(dirStart, dirBytes);
  for (var f = 0; f < fatSectorCount; f++) {
    final slice = fat.sublist(f * 128, (f + 1) * 128);
    sectors[fatSectorIds[f]].setRange(0, sectorSize, _u32ListBytes(slice));
  }

  final header = Uint8List(512);
  const signature = <int>[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
  header.setRange(0, 8, signature);
  _writeU16(header, 0x18, 0x003E);
  _writeU16(header, 0x1A, 3);
  _writeU16(header, 0x1C, 0xFFFE);
  _writeU16(header, 0x1E, 9);
  _writeU16(header, 0x20, 6);
  _writeU32(header, 0x2C, fatSectorCount);
  _writeU32(header, 0x30, dirStart);
  _writeU32(header, 0x38, miniCutoff);
  _writeU32(header, 0x3C, miniFatStart);
  _writeU32(header, 0x40, miniFatSectors);
  _writeU32(header, 0x44, _endOfChain);
  _writeU32(header, 0x48, 0);
  for (var i = 0; i < 109; i++) {
    _writeU32(
      header,
      0x4C + i * 4,
      i < fatSectorIds.length ? fatSectorIds[i] : _freeSect,
    );
  }

  final out = BytesBuilder(copy: false);
  out.add(header);
  for (final sector in sectors) {
    out.add(sector);
  }
  return out.takeBytes();
}

class _CfbTreeNode {
  _CfbTreeNode({required this.name, required this.isStorage});

  final String name;
  final bool isStorage;
  final List<_CfbTreeNode> children = <_CfbTreeNode>[];
  List<int>? data;
}

/// Генератор OLE/CFB с произвольной вложенностью хранилищ (для встроенных
/// MSG `AttachMethod=5` и вложенных писем). Путь с `/` — любой глубины.
Uint8List buildTreeCfb(
  Map<String, List<int>> streams, {
  int miniCutoff = 4096,
}) {
  const sectorSize = 512;
  const miniSectorSize = 64;
  final root = _CfbTreeNode(name: 'Root Entry', isStorage: true);
  for (final entry in streams.entries) {
    final segments = entry.key.split('/');
    var node = root;
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final isLeaf = i == segments.length - 1;
      _CfbTreeNode? child;
      for (final existing in node.children) {
        if (existing.name == segment) {
          child = existing;
          break;
        }
      }
      if (child == null) {
        child = _CfbTreeNode(name: segment, isStorage: !isLeaf);
        node.children.add(child);
      }
      node = child;
    }
    node.data = entry.value;
  }

  final allNodes = <_CfbTreeNode>[];
  final nodePaths = <_CfbTreeNode, String>{};
  void collect(_CfbTreeNode parent, String parentPath) {
    for (final child in parent.children) {
      final path = parentPath.isEmpty
          ? child.name
          : '$parentPath/${child.name}';
      allNodes.add(child);
      nodePaths[child] = path;
      if (child.isStorage) collect(child, path);
    }
  }

  collect(root, '');

  final miniChunks = <Uint8List>[];
  final miniFat = <int>[];
  final startMini = <String, int>{};
  final startLargeIndex = <String, int>{};
  final largePaths = <String>[];
  final largeSectorCounts = <String, int>{};

  int align512(int value) =>
      ((value + sectorSize - 1) ~/ sectorSize) * sectorSize;

  for (final entry in streams.entries) {
    final path = entry.key;
    final data = entry.value;
    final size = data.length;
    if (size == 0) {
      startMini[path] = _endOfChain;
      continue;
    }
    if (size < miniCutoff) {
      final count = (size + miniSectorSize - 1) ~/ miniSectorSize;
      final start = miniFat.length;
      for (var i = 0; i < count; i++) {
        miniFat.add(i == count - 1 ? _endOfChain : start + i + 1);
        final chunk = Uint8List(miniSectorSize);
        final from = i * miniSectorSize;
        final to = from + miniSectorSize > size ? size : from + miniSectorSize;
        chunk.setRange(0, to - from, data, from);
        miniChunks.add(chunk);
      }
      startMini[path] = start;
    } else {
      startLargeIndex[path] = largePaths.length;
      largePaths.add(path);
      largeSectorCounts[path] = (size + sectorSize - 1) ~/ sectorSize;
    }
  }
  final miniStreamBytes = BytesBuilder(copy: false);
  for (final chunk in miniChunks) {
    miniStreamBytes.add(chunk);
  }
  final miniStreamData = miniStreamBytes.takeBytes();
  final miniStreamLogicalSize = miniStreamData.length;
  final miniStreamSectors = miniStreamData.isEmpty
      ? 0
      : align512(miniStreamData.length) ~/ sectorSize;

  final miniFatData = miniFat.isEmpty
      ? Uint8List(0)
      : _u32ListBytes(<int>[
          ...miniFat,
          ...List<int>.filled(
            align512(miniFat.length * 4) ~/ 4 - miniFat.length,
            _freeSect,
          ),
        ]);
  final miniFatSectors = miniFatData.isEmpty
      ? 0
      : miniFatData.length ~/ sectorSize;

  final entryCount = allNodes.length + 1;
  final dirBytes = Uint8List(entryCount * 128);
  final dirSectorCount = (entryCount * 128 + sectorSize - 1) ~/ sectorSize;

  var nextSector = 0;
  final chains = <List<int>>[];
  int allocateChain(int count) {
    final start = nextSector;
    nextSector += count;
    chains.add(<int>[for (var i = 0; i < count; i++) start + i]);
    return start;
  }

  final miniStreamStart = miniStreamSectors > 0
      ? allocateChain(miniStreamSectors)
      : _endOfChain;
  final miniFatStart = miniFatSectors > 0
      ? allocateChain(miniFatSectors)
      : _endOfChain;
  final largeStarts = <String, int>{};
  for (final path in largePaths) {
    largeStarts[path] = allocateChain(largeSectorCounts[path]!);
  }
  final dirStart = allocateChain(dirSectorCount);
  final usedSectors = nextSector;
  var fatSectorCount = 1;
  while (usedSectors + fatSectorCount > fatSectorCount * 128) {
    fatSectorCount++;
  }
  final fatSectorIds = <int>[
    for (var i = 0; i < fatSectorCount; i++) usedSectors + i,
  ];
  final totalSectors = usedSectors + fatSectorCount;

  final fat = List<int>.filled(fatSectorCount * 128, _freeSect);
  for (final chain in chains) {
    for (var i = 0; i < chain.length; i++) {
      fat[chain[i]] = i == chain.length - 1 ? _endOfChain : chain[i + 1];
    }
  }
  for (final id in fatSectorIds) {
    fat[id] = _fatSect;
  }

  void writeEntry({
    required int id,
    required String name,
    required int objectType,
    required int left,
    required int right,
    required int child,
    required int startSector,
    required int size,
  }) {
    final base = id * 128;
    var units = name.codeUnits;
    if (units.length > 31) units = units.sublist(0, 31);
    for (var i = 0; i < units.length; i++) {
      _writeU16(dirBytes, base + i * 2, units[i]);
    }
    _writeU16(dirBytes, base + units.length * 2, 0);
    _writeU16(dirBytes, base + 0x40, (units.length + 1) * 2);
    dirBytes[base + 0x42] = objectType;
    dirBytes[base + 0x43] = 1;
    _writeU32(dirBytes, base + 0x44, left);
    _writeU32(dirBytes, base + 0x48, right);
    _writeU32(dirBytes, base + 0x4C, child);
    _writeU32(dirBytes, base + 0x74, startSector);
    _writeU32(dirBytes, base + 0x78, size);
    _writeU32(dirBytes, base + 0x7C, 0);
  }

  final ids = <_CfbTreeNode, int>{};
  for (var i = 0; i < allNodes.length; i++) {
    ids[allNodes[i]] = i + 1;
  }

  int firstChildId(_CfbTreeNode node) =>
      node.children.isEmpty ? _noStream : ids[node.children.first]!;

  int streamStart(String path) {
    if (startMini.containsKey(path) && !largeStarts.containsKey(path)) {
      return startMini[path]!;
    }
    return largeStarts[path] ?? _endOfChain;
  }

  writeEntry(
    id: 0,
    name: 'Root Entry',
    objectType: 5,
    left: _noStream,
    right: _noStream,
    child: firstChildId(root),
    startSector: miniStreamStart,
    size: miniStreamLogicalSize,
  );

  void writeNodes(_CfbTreeNode parent) {
    for (var i = 0; i < parent.children.length; i++) {
      final node = parent.children[i];
      final id = ids[node]!;
      final right = i + 1 < parent.children.length
          ? ids[parent.children[i + 1]]!
          : _noStream;
      if (node.isStorage) {
        writeEntry(
          id: id,
          name: node.name,
          objectType: 1,
          left: _noStream,
          right: right,
          child: firstChildId(node),
          startSector: 0,
          size: 0,
        );
        writeNodes(node);
      } else {
        final path = nodePaths[node]!;
        final data = streams[path]!;
        writeEntry(
          id: id,
          name: node.name,
          objectType: 2,
          left: _noStream,
          right: right,
          child: _noStream,
          startSector: streamStart(path),
          size: data.length,
        );
      }
    }
  }

  writeNodes(root);

  final sectors = <Uint8List>[
    for (var i = 0; i < totalSectors; i++) Uint8List(sectorSize),
  ];
  void place(int start, Uint8List data) {
    var offset = start;
    for (var done = 0; done < data.length; done += sectorSize) {
      final end = done + sectorSize > data.length
          ? data.length
          : done + sectorSize;
      sectors[offset].setRange(0, end - done, data, done);
      offset++;
    }
  }

  if (miniStreamSectors > 0) place(miniStreamStart, miniStreamData);
  if (miniFatSectors > 0) place(miniFatStart, miniFatData);
  for (final path in largePaths) {
    final data = streams[path]!;
    place(largeStarts[path]!, Uint8List.fromList(data));
  }
  place(dirStart, dirBytes);
  for (var f = 0; f < fatSectorCount; f++) {
    final slice = fat.sublist(f * 128, (f + 1) * 128);
    sectors[fatSectorIds[f]].setRange(0, sectorSize, _u32ListBytes(slice));
  }

  final header = Uint8List(512);
  const signature = <int>[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
  header.setRange(0, 8, signature);
  _writeU16(header, 0x18, 0x003E);
  _writeU16(header, 0x1A, 3);
  _writeU16(header, 0x1C, 0xFFFE);
  _writeU16(header, 0x1E, 9);
  _writeU16(header, 0x20, 6);
  _writeU32(header, 0x2C, fatSectorCount);
  _writeU32(header, 0x30, dirStart);
  _writeU32(header, 0x38, miniCutoff);
  _writeU32(header, 0x3C, miniFatStart);
  _writeU32(header, 0x40, miniFatSectors);
  _writeU32(header, 0x44, _endOfChain);
  _writeU32(header, 0x48, 0);
  for (var i = 0; i < 109; i++) {
    _writeU32(
      header,
      0x4C + i * 4,
      i < fatSectorIds.length ? fatSectorIds[i] : _freeSect,
    );
  }

  final out = BytesBuilder(copy: false);
  out.add(header);
  for (final sector in sectors) {
    out.add(sector);
  }
  return out.takeBytes();
}

int fileTimeUtc(DateTime utc) {
  final u = utc.toUtc();
  return u.microsecondsSinceEpoch * 10 + 116444736000000000;
}

List<int> utf16(String value) => MailCharset.encodeUtf16Le(value).toList();

List<int> cp1251Bytes(String text) {
  final out = <int>[];
  for (final rune in text.runes) {
    if (rune < 0x80) {
      out.add(rune);
    } else {
      final index = MailCharset.cp1251High.indexOf(rune);
      out.add(index >= 0 ? 0x80 + index : 0x3F);
    }
  }
  return out;
}

List<int> propertyStream(
  int headerSize,
  List<({int id, int type, List<int> value})> entries,
) {
  final out = Uint8List(headerSize + entries.length * 16);
  // Заголовок property stream остаётся нулевым.
  var offset = headerSize;
  for (final entry in entries) {
    final tag = (entry.type << 16) | entry.id;
    _writeU32(out, offset, tag);
    _writeU32(out, offset + 4, 0);
    final value = entry.value;
    final length = value.length > 8 ? 8 : value.length;
    out.setRange(offset + 8, offset + 8 + length, value);
    offset += 16;
  }
  return out;
}

List<int> le32(int value) {
  final out = Uint8List(4);
  _writeU32(out, 0, value);
  return out;
}

List<int> le64(int value) {
  final out = Uint8List(8);
  _writeU32(out, 0, value & 0xFFFFFFFF);
  _writeU32(out, 4, (value ~/ 0x100000000) & 0xFFFFFFFF);
  return out;
}

Uint8List buildSyntheticMsg() {
  final delivery = DateTime.utc(2026, 12, 27, 7, 15);
  final attachDate = DateTime.utc(2026, 12, 26, 12, 30);
  final largeData = List<int>.generate(5000, (i) => (i * 7 + 3) & 0xFF);
  final streams = <String, List<int>>{
    '__properties_version1.0': propertyStream(
      32,
      <({int id, int type, List<int> value})>[
        (id: 0x0E06, type: 0x0040, value: le64(fileTimeUtc(delivery))),
        (id: 0x3FDE, type: 0x0003, value: le32(1251)),
      ],
    ),
    '__substg1.0_0037001F': utf16('Отчёт за декабрь'),
    '__substg1.0_0C1A001F': utf16('Иван Петров'),
    '__substg1.0_5D01001F': utf16('ivan@example.ru'),
    '__substg1.0_1000001F': utf16('Здравствуйте!\nЭто тестовое письмо.'),
    '__substg1.0_10130102': utf8.encode(
      '<html><body><p>Привет <b>мир</b></p></body></html>',
    ),
    '__substg1.0_1035001F': utf16('<msg-123@example.ru>'),
    '__substg1.0_007D001F': utf16(
      'From: Иван Петров <ivan@example.ru>\r\n'
      'To: Мария Сидорова <maria@example.ru>\r\n'
      'Cc: Пётр Козлов <petr@example.ru>\r\n'
      'Subject: Отчёт за декабрь\r\n'
      'Date: Sun, 27 Dec 2026 10:15:00 +0300\r\n'
      'Message-ID: <msg-123@example.ru>\r\n'
      'In-Reply-To: <parent@example.ru>\r\n'
      'References: <root@example.ru> <parent@example.ru>\r\n',
    ),
    '__recip_version1.0_00000000/__properties_version1.0': propertyStream(
      8,
      <({int id, int type, List<int> value})>[
        (id: 0x0C15, type: 0x0003, value: le32(1)),
      ],
    ),
    '__recip_version1.0_00000000/__substg1.0_3001001F': utf16('Мария Сидорова'),
    '__recip_version1.0_00000000/__substg1.0_39FE001F': utf16(
      'maria@example.ru',
    ),
    '__recip_version1.0_00000001/__properties_version1.0': propertyStream(
      8,
      <({int id, int type, List<int> value})>[
        (id: 0x0C15, type: 0x0003, value: le32(2)),
      ],
    ),
    '__recip_version1.0_00000001/__substg1.0_3001001F': utf16('Пётр Козлов'),
    '__recip_version1.0_00000001/__substg1.0_3003001E': cp1251Bytes(
      'petr@example.ru',
    ),
    '__recip_version1.0_00000002/__properties_version1.0': propertyStream(
      8,
      <({int id, int type, List<int> value})>[
        (id: 0x0C15, type: 0x0003, value: le32(3)),
      ],
    ),
    '__recip_version1.0_00000002/__substg1.0_3001001F': utf16('Скрытый'),
    '__recip_version1.0_00000002/__substg1.0_39FE001F': utf16('bcc@example.ru'),
    '__attach_version1.0_00000000/__properties_version1.0': propertyStream(
      8,
      <({int id, int type, List<int> value})>[
        (id: 0x3008, type: 0x0040, value: le64(fileTimeUtc(attachDate))),
      ],
    ),
    '__attach_version1.0_00000000/__substg1.0_3707001F': utf16('Отчёт.pdf'),
    '__attach_version1.0_00000000/__substg1.0_370E001F': utf16(
      'application/pdf',
    ),
    '__attach_version1.0_00000000/__substg1.0_37010102': largeData,
    '__attach_version1.0_00000000/__substg1.0_3712001F': utf16('<cid-1>'),
    '__attach_version1.0_00000001/__substg1.0_3704001E': cp1251Bytes(
      'заметка.txt',
    ),
    '__attach_version1.0_00000001/__substg1.0_370E001E': cp1251Bytes(
      'text/plain',
    ),
    '__attach_version1.0_00000001/__substg1.0_37010102': utf8.encode('привет'),
    '__attach_version1.0_00000002/__substg1.0_3001001F': utf16('embedded'),
  };
  return buildCfb(streams);
}

List<int> compressRtfLiterals(List<int> raw) {
  final contents = <int>[];
  for (var i = 0; i < raw.length; i += 8) {
    contents.add(0);
    final end = i + 8 > raw.length ? raw.length : i + 8;
    contents.addAll(raw.sublist(i, end));
  }
  final out = Uint8List(16 + contents.length);
  _writeU32(out, 0, contents.length + 12);
  _writeU32(out, 4, raw.length);
  out.setRange(8, 12, ascii.encode('LZFu'));
  _writeU32(out, 12, 0);
  out.setRange(16, 16 + contents.length, contents);
  return out.toList();
}

String cp1251RtfEscape(String text) {
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    if (rune < 0x80) {
      buffer.writeCharCode(rune);
    } else {
      final index = MailCharset.cp1251High.indexOf(rune);
      final byte = index >= 0 ? 0x80 + index : 0x3F;
      buffer
        ..write(r"\'")
        ..write(byte.toRadixString(16).padLeft(2, '0'));
    }
  }
  return buffer.toString();
}

/// Синтетический MSG с внешним письмом, обычным вложением и цепочкой
/// встроенных писем (`AttachMethod=5`) глубины [levels].
Uint8List buildMsgWithEmbedded({int levels = 1}) {
  final streams = <String, List<int>>{
    '__properties_version1.0': propertyStream(
      32,
      <({int id, int type, List<int> value})>[
        (id: 0x3FDE, type: 0x0003, value: le32(1251)),
      ],
    ),
    '__substg1.0_0037001F': utf16('Внешнее письмо'),
    '__substg1.0_0C1A001F': utf16('Внешний Отправитель'),
    '__substg1.0_5D01001F': utf16('outer@example.ru'),
    '__substg1.0_1000001F': utf16('Текст внешнего письма'),
    '__attach_version1.0_00000000/__substg1.0_3707001F': utf16('файл.txt'),
    '__attach_version1.0_00000000/__substg1.0_370E001F': utf16('text/plain'),
    '__attach_version1.0_00000000/__substg1.0_37010102': utf8.encode(
      'внешнее вложение',
    ),
  };
  var attachPath = '__attach_version1.0_00000001';
  for (var level = 1; level <= levels; level++) {
    streams['$attachPath/__properties_version1.0'] = propertyStream(
      8,
      <({int id, int type, List<int> value})>[
        (id: 0x3705, type: 0x0003, value: le32(5)),
        (
          id: 0x3008,
          type: 0x0040,
          value: le64(fileTimeUtc(DateTime.utc(2026, 12, 20 + level))),
        ),
      ],
    );
    streams['$attachPath/__substg1.0_3707001F'] = utf16('inner_$level.msg');
    streams['$attachPath/__substg1.0_3001001F'] = utf16(
      'Вложенное письмо $level',
    );
    streams['$attachPath/__substg1.0_370E001F'] = utf16('message/rfc822');
    final msgPrefix = '$attachPath/__substg1.0_3701000D';
    streams['$msgPrefix/__properties_version1.0'] = propertyStream(
      24,
      <({int id, int type, List<int> value})>[
        (
          id: 0x0E06,
          type: 0x0040,
          value: le64(fileTimeUtc(DateTime.utc(2026, 12, 21 + level))),
        ),
        (id: 0x3FDE, type: 0x0003, value: le32(1251)),
      ],
    );
    streams['$msgPrefix/__substg1.0_0037001F'] = utf16('Вложенная тема $level');
    streams['$msgPrefix/__substg1.0_0C1A001F'] = utf16('Внутренний $level');
    streams['$msgPrefix/__substg1.0_5D01001F'] = utf16(
      'inner$level@example.ru',
    );
    streams['$msgPrefix/__substg1.0_1000001F'] = utf16(
      'Текст вложенного письма $level',
    );
    streams['$msgPrefix/__recip_version1.0_00000000/__properties_version1.0'] =
        propertyStream(8, <({int id, int type, List<int> value})>[
          (id: 0x0C15, type: 0x0003, value: le32(1)),
        ]);
    streams['$msgPrefix/__recip_version1.0_00000000/__substg1.0_3001001F'] =
        utf16('Получатель $level');
    streams['$msgPrefix/__recip_version1.0_00000000/__substg1.0_39FE001F'] =
        utf16('to$level@example.ru');
    if (level == 1) {
      final innerAttach = '$msgPrefix/__attach_version1.0_00000000';
      streams['$innerAttach/__substg1.0_3707001F'] = utf16('inner-file.txt');
      streams['$innerAttach/__substg1.0_370E001F'] = utf16('text/plain');
      streams['$innerAttach/__substg1.0_37010102'] = utf8.encode(
        'внутреннее вложение',
      );
    }
    attachPath = '$msgPrefix/__attach_version1.0_00000001';
  }
  return buildTreeCfb(streams);
}

void main() {
  group('CFB reader', () {
    test('читает мини-потоки, крупные потоки и хранилища', () {
      final small = utf8.encode('маленький поток');
      final big = List<int>.generate(4300, (i) => i & 0xFF);
      final exactly4096 = List<int>.generate(4096, (i) => (i * 3) & 0xFF);
      final exactly4095 = List<int>.generate(4095, (i) => (i * 5) & 0xFF);
      final bytes = buildCfb(<String, List<int>>{
        'small.txt': small,
        'big.bin': big,
        'border4096.bin': exactly4096,
        'border4095.bin': exactly4095,
        'empty.bin': <int>[],
        'storage/inner.dat': utf8.encode('вложенный'),
      });
      final cfb = CfbReader.open(bytes);
      final names = cfb.listStreams();
      expect(names, contains('small.txt'));
      expect(names, contains('storage/inner.dat'));
      expect(cfb.hasStream('big.bin'), isTrue);
      expect(cfb.readStream('small.txt'), small);
      expect(cfb.readStream('big.bin'), big);
      expect(cfb.readStream('border4096.bin'), exactly4096);
      expect(cfb.readStream('border4095.bin'), exactly4095);
      expect(cfb.readStream('empty.bin'), isEmpty);
      expect(utf8.decode(cfb.readStream('storage/inner.dat')), 'вложенный');
      expect(cfb.tryReadStream('nope'), isNull);
      expect(() => cfb.readStream('nope'), throwsA(isA<CfbFormatException>()));
    });
  });

  group('MSG parser', () {
    test('разбирает синтетический MSG: свойства, получатели, вложения', () {
      final bytes = buildSyntheticMsg();
      final msg = MsgParser.parseBytes(bytes);
      expect(msg.subject, 'Отчёт за декабрь');
      expect(msg.from!.name, 'Иван Петров');
      expect(msg.from!.email, 'ivan@example.ru');
      expect(msg.to.length, 1);
      expect(msg.to.single.name, 'Мария Сидорова');
      expect(msg.to.single.email, 'maria@example.ru');
      expect(msg.cc.length, 1);
      expect(msg.cc.single.name, 'Пётр Козлов');
      expect(msg.cc.single.email, 'petr@example.ru');
      expect(msg.bcc.length, 1);
      expect(msg.bcc.single.email, 'bcc@example.ru');
      expect(msg.date, DateTime.utc(2026, 12, 27, 7, 15));
      expect(msg.dateRaw, 'Sun, 27 Dec 2026 10:15:00 +0300');
      expect(msg.messageId, '<msg-123@example.ru>');
      expect(msg.inReplyTo, '<parent@example.ru>');
      expect(msg.references, <String>[
        '<root@example.ru>',
        '<parent@example.ru>',
      ]);
      expect(msg.textBody, 'Здравствуйте!\nЭто тестовое письмо.');
      expect(msg.htmlBody, contains('<p>Привет <b>мир</b></p>'));
      expect(msg.headers['subject'], <String>['Отчёт за декабрь']);

      expect(msg.attachments.length, 2);
      final first = msg.attachments[0];
      expect(first.filename, 'Отчёт.pdf');
      expect(first.contentType, 'application/pdf');
      expect(first.bytes.length, 5000);
      expect(first.size, 5000);
      expect(first.bytes[0], 3);
      expect(first.bytes[4999], ((4999 * 7 + 3) & 0xFF));
      expect(first.isInline, isTrue);
      expect(first.contentId, 'cid-1');
      expect(first.date, DateTime.utc(2026, 12, 26, 12, 30));

      final second = msg.attachments[1];
      expect(second.filename, 'заметка.txt');
      expect(second.contentType, 'text/plain');
      expect(utf8.decode(second.bytes), 'привет');
      expect(second.isInline, isFalse);
      expect(second.contentId, isNull);
      expect(second.date, isNull);
    });

    test('ANSI-свойства (001E), DisplayTo/DisplayCc и отсутствие 007D', () {
      final delivery = DateTime.utc(2024, 5, 1, 8, 0);
      final bytes = buildCfb(<String, List<int>>{
        '__properties_version1.0': propertyStream(
          32,
          <({int id, int type, List<int> value})>[
            (id: 0x0E06, type: 0x0040, value: le64(fileTimeUtc(delivery))),
            (id: 0x3FDE, type: 0x0003, value: le32(1251)),
          ],
        ),
        '__substg1.0_0037001E': cp1251Bytes('Тема ANSI'),
        '__substg1.0_0C1A001E': cp1251Bytes('Отправитель'),
        '__substg1.0_0C1F001E': cp1251Bytes('sender@example.ru'),
        '__substg1.0_0E04001F': utf16(
          'Мария Сидорова <maria@example.ru>; Пётр <petr@example.ru>',
        ),
        '__substg1.0_0E03001F': utf16('cc@example.ru'),
        '__substg1.0_1000001E': cp1251Bytes('Привет из ANSI'),
      });
      final msg = MsgParser.parseBytes(bytes);
      expect(msg.subject, 'Тема ANSI');
      expect(msg.from!.name, 'Отправитель');
      expect(msg.from!.email, 'sender@example.ru');
      expect(msg.to.map((a) => a.email).toList(), <String>[
        'maria@example.ru',
        'petr@example.ru',
      ]);
      expect(msg.to.first.name, 'Мария Сидорова');
      expect(msg.cc.single.email, 'cc@example.ru');
      expect(msg.bcc, isEmpty);
      expect(msg.date, delivery);
      expect(msg.dateRaw, isNull);
      expect(msg.textBody, 'Привет из ANSI');
      expect(msg.htmlBody, isNull);
      expect(msg.messageId, isNull);
      expect(msg.headers, isEmpty);
      expect(msg.attachments, isEmpty);
    });

    test('HTML-тело в 001F и дата из заголовков при отсутствии 0E06', () {
      final bytes = buildCfb(<String, List<int>>{
        '__substg1.0_0037001F': utf16('HTML only'),
        '__substg1.0_1013001F': utf16('<p>Только HTML</p>'),
        '__substg1.0_007D001F': utf16(
          'From: a@b.ru\r\n'
          'Date: Mon, 27 Dec 2026 10:15:00 +0300\r\n'
          'Message-ID: <hdr@example.ru>\r\n',
        ),
      });
      final msg = MsgParser.parseBytes(bytes);
      expect(msg.textBody, isNull);
      expect(msg.htmlBody, '<p>Только HTML</p>');
      expect(msg.from!.email, 'a@b.ru');
      expect(msg.date, DateTime.utc(2026, 12, 27, 7, 15));
      expect(msg.messageId, '<hdr@example.ru>');
    });

    test('ошибки: пустой файл, сигнатура, обрезанный заголовок, FAT', () {
      expect(
        () => MsgParser.parseBytes(const <int>[]),
        throwsA(isA<MsgParseException>()),
      );
      expect(
        () => MsgParser.parseBytes(List<int>.filled(600, 0xAB)),
        throwsA(isA<MsgParseException>()),
      );
      final valid = buildSyntheticMsg();
      final badSignature = Uint8List.fromList(valid);
      badSignature[0] = 0x00;
      expect(
        () => MsgParser.parseBytes(badSignature),
        throwsA(isA<MsgParseException>()),
      );
      expect(
        () => MsgParser.parseBytes(valid.sublist(0, 100)),
        throwsA(isA<MsgParseException>()),
      );
      final badShift = Uint8List.fromList(valid);
      badShift[0x1E] = 7;
      badShift[0x1F] = 0;
      expect(
        () => MsgParser.parseBytes(badShift),
        throwsA(isA<MsgParseException>()),
      );
      // Повреждённая директория: указываем на сектор за пределами файла.
      final badDir = Uint8List.fromList(valid);
      _writeU32(badDir, 0x30, 9999);
      expect(
        () => MsgParser.parseBytes(badDir),
        throwsA(isA<MsgParseException>()),
      );
      expect(
        () => CfbReader.open(valid.sublist(0, 200)),
        throwsA(isA<CfbFormatException>()),
      );
    });

    test('parseMsgFile читает файл и сообщает об отсутствии', () async {
      final dir = await Directory.systemTemp.createTemp('omniforge_msg_test_');
      try {
        final file = File('${dir.path}/mail.msg');
        await file.writeAsBytes(buildSyntheticMsg());
        final msg = await parseMsgFile(file);
        expect(msg.subject, 'Отчёт за декабрь');
        expect(msg.attachments.length, 2);

        await expectLater(
          parseMsgFile(File('${dir.path}/missing.msg')),
          throwsA(isA<MsgParseException>()),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('встроенное MSG (AttachMethod=5): разбор и вложение-письмо', () {
      final msg = MsgParser.parseBytes(buildMsgWithEmbedded());
      expect(msg.subject, 'Внешнее письмо');
      expect(msg.textBody, 'Текст внешнего письма');
      expect(msg.attachments.length, 2);

      final normal = msg.attachments[0];
      expect(normal.filename, 'файл.txt');
      expect(normal.contentType, 'text/plain');
      expect(utf8.decode(normal.bytes), 'внешнее вложение');
      expect(normal.isEmbeddedMessage, isFalse);

      final letter = msg.attachments[1];
      expect(letter.filename, 'inner_1.eml');
      expect(letter.contentType, 'message/rfc822');
      expect(letter.isEmbeddedMessage, isTrue);
      expect(letter.date, DateTime.utc(2026, 12, 21));
      expect(letter.size, letter.bytes.length);
      expect(letter.bytes, isNotEmpty);

      expect(msg.displayAttachments.length, 1);
      expect(msg.displayAttachments.single.filename, 'файл.txt');

      expect(msg.embeddedMessages.length, 1);
      final inner = msg.embeddedMessages.single;
      expect(inner.subject, 'Вложенная тема 1');
      expect(inner.from!.name, 'Внутренний 1');
      expect(inner.from!.email, 'inner1@example.ru');
      expect(inner.to.length, 1);
      expect(inner.to.single.name, 'Получатель 1');
      expect(inner.to.single.email, 'to1@example.ru');
      expect(inner.date, DateTime.utc(2026, 12, 22));
      expect(inner.textBody, 'Текст вложенного письма 1');
      expect(inner.htmlBody, isNull);
      expect(inner.bodyFromRtf, isFalse);
      expect(inner.embeddedMessages, isEmpty);
      expect(inner.attachments.length, 1);
      expect(inner.attachments.single.filename, 'inner-file.txt');
      expect(inner.attachments.single.contentType, 'text/plain');
      expect(
        utf8.decode(inner.attachments.single.bytes),
        'внутреннее вложение',
      );

      // Вложение-письмо является валидным EML (сериализация MSG → EML).
      final roundtrip = parseEmlBytes(letter.bytes);
      expect(roundtrip.subject, 'Вложенная тема 1');
      expect(roundtrip.from!.email, 'inner1@example.ru');
      expect(roundtrip.textBody, 'Текст вложенного письма 1');
      expect(roundtrip.attachments.length, 1);
      expect(roundtrip.attachments.single.filename, 'inner-file.txt');
      expect(
        utf8.decode(roundtrip.attachments.single.bytes),
        'внутреннее вложение',
      );
    });

    test('встроенный MSG: рекурсия двух уровней', () {
      final msg = MsgParser.parseBytes(buildMsgWithEmbedded(levels: 2));
      expect(msg.embeddedMessages.length, 1);
      final first = msg.embeddedMessages.single;
      expect(first.subject, 'Вложенная тема 1');
      expect(first.attachments.length, 2);
      expect(first.attachments[0].filename, 'inner-file.txt');
      expect(first.attachments[1].isEmbeddedMessage, isTrue);
      expect(first.attachments[1].filename, 'inner_2.eml');
      expect(first.displayAttachments.length, 1);
      expect(first.embeddedMessages.length, 1);
      final second = first.embeddedMessages.single;
      expect(second.subject, 'Вложенная тема 2');
      expect(second.textBody, 'Текст вложенного письма 2');
      expect(second.from!.email, 'inner2@example.ru');
      expect(second.embeddedMessages, isEmpty);
    });

    test('встроенный MSG: лимит глубины не ломает разбор', () {
      final msg = MsgParser.parseBytes(buildMsgWithEmbedded(levels: 7));
      var current = msg;
      var depth = 0;
      while (current.embeddedMessages.isNotEmpty) {
        depth++;
        expect(current.embeddedMessages.length, 1);
        current = current.embeddedMessages.single;
        expect(current.subject, 'Вложенная тема $depth');
      }
      expect(depth, 5);
      expect(current.subject, 'Вложенная тема 5');
      expect(current.attachments, isEmpty);
    });

    test('saveAttachments сохраняет встроенное MSG как .eml', () async {
      final dir = await Directory.systemTemp.createTemp('omniforge_msg_att_');
      try {
        final msg = MsgParser.parseBytes(buildMsgWithEmbedded());
        final files = await msg.saveAttachments(dir);
        expect(files.length, 2);
        final names = files.map((file) => file.uri.pathSegments.last).toList();
        expect(names, <String>['файл.txt', 'inner_1.eml']);
        expect(utf8.decode(files[0].readAsBytesSync()), 'внешнее вложение');
        final inner = parseEmlBytes(files[1].readAsBytesSync());
        expect(inner.subject, 'Вложенная тема 1');
        expect(inner.textBody, 'Текст вложенного письма 1');
        expect(inner.attachments.single.filename, 'inner-file.txt');
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('RTF-тело MSG (0x1009): запасное тело, HTML приоритетнее', () {
      final rtfText =
          r'{\rtf1\ansi\ansicpg1251\pard\plain\fs24 ' +
          cp1251RtfEscape('Привет из RTF') +
          r' \b ' +
          cp1251RtfEscape('жирно') +
          r'\b0\par}';
      final compressed = compressRtfLiterals(latin1.encode(rtfText));

      final onlyRtf = MsgParser.parseBytes(
        buildCfb(<String, List<int>>{
          '__substg1.0_0037001F': utf16('Только RTF'),
          '__substg1.0_10090102': compressed,
        }),
      );
      expect(onlyRtf.textBody, 'Привет из RTF жирно');
      expect(onlyRtf.htmlBody, contains('<strong>жирно</strong>'));
      expect(onlyRtf.bodyFromRtf, isTrue);

      final withHtml = MsgParser.parseBytes(
        buildCfb(<String, List<int>>{
          '__substg1.0_0037001F': utf16('HTML приоритет'),
          '__substg1.0_10130102': utf8.encode('<p>HTML приоритет</p>'),
          '__substg1.0_10090102': compressed,
        }),
      );
      expect(withHtml.htmlBody, '<p>HTML приоритет</p>');
      expect(withHtml.textBody, 'Привет из RTF жирно');
      expect(withHtml.bodyFromRtf, isTrue);

      final withPlain = MsgParser.parseBytes(
        buildCfb(<String, List<int>>{
          '__substg1.0_0037001F': utf16('Обычный текст'),
          '__substg1.0_1000001F': utf16('Обычный текст письма'),
          '__substg1.0_10090102': compressed,
        }),
      );
      expect(withPlain.textBody, 'Обычный текст письма');
      expect(withPlain.htmlBody, contains('<strong>жирно</strong>'));
      expect(withPlain.bodyFromRtf, isTrue);

      final brokenRtf = MsgParser.parseBytes(
        buildCfb(<String, List<int>>{
          '__substg1.0_0037001F': utf16('Битый RTF'),
          '__substg1.0_10090102': <int>[1, 2, 3, 4],
        }),
      );
      expect(brokenRtf.subject, 'Битый RTF');
      expect(brokenRtf.textBody, isNull);
      expect(brokenRtf.htmlBody, isNull);
      expect(brokenRtf.bodyFromRtf, isFalse);
    });
  });
}
