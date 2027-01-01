import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../core/error/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/pdf/pdf_overlay_builder.dart';
import '../../core/process/cancellation.dart';
import '../../core/process/process_runner.dart';
import '../base_engine.dart';
import '../sidecar/sidecar_paths.dart';
import 'pdf_engine.dart';

/// PDF-движок Windows: MuPDF (`mutool.exe` 1.28.5) + QPDF (`qpdf.exe` 12.4+)
/// + чистый Dart (`pdf`/`image`) для вспомогательных слоёв.
class WindowsPdfEngine
    implements
        PdfEngine,
        PdfEngineCapabilities,
        PdfFormFillReporter,
        PdfNonEmbeddedFontsReporter {
  WindowsPdfEngine({
    required this.paths,
    this.runner = const ProcessRunner(),
    this.timeout = const Duration(minutes: 5),
  });

  final SidecarPaths paths;
  final ProcessRunner runner;
  final Duration timeout;

  String get _mutool => paths.executablePath('mutool.exe');
  String get _qpdf => paths.executablePath('qpdf.exe');

  @override
  String get id => 'pdf_studio';

  @override
  String get displayName => 'PDF-студия (MuPDF + QPDF)';

  @override
  EngineKind get kind => EngineKind.pdf;

  @override
  bool get isInstalled =>
      File(_mutool).existsSync() && File(_qpdf).existsSync();

  @override
  bool get redactionRasterizes => false;

  @override
  bool get supportsLinearize => true;

  @override
  Future<EngineHealth> probe() async {
    final missing = <String>[
      if (!File(_mutool).existsSync()) 'mutool.exe',
      if (!File(_qpdf).existsSync()) 'qpdf.exe',
    ];
    if (missing.isNotEmpty) {
      return EngineHealth.unavailable(
        id,
        message:
            'Не найдены бинарники: ${missing.join(', ')} (scripts/fetch_engines.ps1)',
      );
    }
    try {
      final mutool = await _run(_mutool, <String>['-v']);
      final qpdf = await _run(_qpdf, <String>['--version']);
      final mv = RegExp(r'mutool\s+([\d.]+)')
          .firstMatch(mutool.stdout)
          ?.group(1);
      final qv = RegExp(r'qpdf\s+version\s+([\d.]+)')
          .firstMatch(qpdf.stdout)
          ?.group(1);
      return EngineHealth(
        engineId: id,
        available: true,
        version: 'MuPDF ${mv ?? '?'} / QPDF ${qv ?? '?'}',
        path: _mutool,
        message: 'готов',
      );
    } on AppException catch (error) {
      return EngineHealth.unavailable(id, message: error.message);
    }
  }

  /* --------------------------------------------------------------- process */

  Future<ProcessResult> _run(
    String executable,
    List<String> arguments, {
    CancellationToken? cancel,
    List<int> allowedExitCodes = const <int>[0],
    Duration? timeoutOverride,
    int maxOutputBytes = 8 * 1024 * 1024,
  }) async {
    cancel?.throwIfCancelled();
    final result = await runner.run(
      ProcessRequest(
        executable: executable,
        arguments: arguments,
        timeout: timeoutOverride ?? timeout,
        maxOutputBytes: maxOutputBytes,
      ),
      cancel: cancel,
    );
    if (!allowedExitCodes.contains(result.exitCode)) {
      final tail = _tail(
        result.stderr.isNotEmpty ? result.stderr : result.stdout,
      );
      throw EngineException(
        'Команда ${p.basename(executable)} ${arguments.take(3).join(' ')}… '
        'завершилась с кодом ${result.exitCode}'
        '${tail.isEmpty ? '' : ': $tail'}',
        exitCode: result.exitCode,
      );
    }
    return result;
  }

  String _tail(String text, {int lines = 4}) {
    final all = text
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (all.isEmpty) return '';
    final start = all.length > lines ? all.length - lines : 0;
    return all.sublist(start).join(' | ');
  }

  Future<void> _requireFile(File file, [String label = 'Файл']) async {
    if (!await file.exists()) {
      throw EngineException('$label не найден: ${file.path}');
    }
  }

  Future<Directory> _makeWorkDir(File target, String label) async {
    await target.parent.create(recursive: true);
    final dir = Directory(
      p.join(
        target.parent.path,
        '.${p.basename(target.path)}.$label.${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _deleteDirQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      AppLogger.warn(
        'pdf',
        'Не удалось удалить временный каталог ${dir.path}: $error',
      );
    }
  }

  Future<void> _prepareTarget(File target) async {
    await target.parent.create(recursive: true);
    if (await target.exists()) await target.delete();
  }

  /* ------------------------------------------------------------------ info */

  @override
  Future<PdfInfo> info(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(file, 'PDF-файл');
    final version = await _readPdfVersion(file);
    final fileSize = await file.length();
    final pageRes = await _run(
      _qpdf,
      <String>[
        '--show-npages',
        if (password != null && password.isNotEmpty) '--password=$password',
        file.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 60),
    );
    final pageCount = int.tryParse(
      pageRes.stdout
          .trim()
          .split(RegExp(r'\s+'))
          .firstWhere((part) => int.tryParse(part) != null, orElse: () => ''),
    );
    if (pageCount == null || pageCount < 0) {
      throw const EngineException('Не удалось определить число страниц PDF.');
    }
    final encRes = await _run(
      _qpdf,
      <String>['--is-encrypted', file.path],
      cancel: cancel,
      allowedExitCodes: const <int>[0, 2, 3],
      timeoutOverride: const Duration(seconds: 30),
    );
    final metadata = await _readMetadata(file, password, cancel);
    return PdfInfo(
      pageCount: pageCount,
      encrypted: encRes.exitCode == 0,
      metadata: metadata,
      fileSize: fileSize,
      version: version,
    );
  }

  Future<String?> _readPdfVersion(File file) async {
    final raf = await file.open();
    try {
      final head = await raf.read(16);
      final text = latin1.decode(head, allowInvalid: true);
      return RegExp(r'%PDF-(\d+\.\d+)').firstMatch(text)?.group(1);
    } finally {
      await raf.close();
    }
  }

  Future<
    ({
      Map<String, String> metadata,
      String? xmp,
      int? pdfaPart,
      String? pdfaConformance,
    })
  >
  _readMetadataFull(
    File file,
    String? password,
    CancellationToken? cancel,
  ) async {
    final base = <String>[
      'show',
      if (password != null && password.isNotEmpty) ...<String>['-p', password],
    ];
    final infoRes = await _run(
      _mutool,
      <String>[...base, file.path, 'trailer/Info'],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 30),
    );
    final entries = <String, String>{};
    final refs = <String, String>{};
    for (final line in infoRes.stdout.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      final match = RegExp(r'^/([A-Za-z0-9]+)\s+(.*)$').firstMatch(trimmed);
      if (match == null) continue;
      final key = match.group(1)!;
      final raw = match.group(2)!.trim();
      final ref = RegExp(r'^(\d+)\s+\d+\s+R$').firstMatch(raw);
      if (ref != null) {
        refs[key] = ref.group(1)!;
      } else {
        final value = _decodePdfLiteralOrHex(raw);
        if (value != null) entries[key] = value;
      }
    }
    if (refs.isNotEmpty) {
      final numbers = refs.values.toSet().toList();
      final resolved = await _run(
        _mutool,
        <String>[...base, file.path, ...numbers],
        cancel: cancel,
        timeoutOverride: const Duration(seconds: 30),
      );
      final objects = <String, String>{};
      final objPattern = RegExp(
        r'^(\d+)\s+\d+\s+obj\s*\r?\n([\s\S]*?)\r?\nendobj',
        multiLine: true,
      );
      for (final m in objPattern.allMatches(resolved.stdout)) {
        final num = m.group(1)!;
        final body = m.group(2)!.trim();
        final value = _decodePdfLiteralOrHex(body);
        if (num.isNotEmpty && value != null) objects[num] = value;
      }
      for (final entry in refs.entries) {
        final value = objects[entry.value];
        if (value != null) entries[entry.key] = value;
      }
    }
    const wanted = <String, String>{
      'Title': 'title',
      'Author': 'author',
      'Subject': 'subject',
      'Keywords': 'keywords',
      'Creator': 'creator',
      'Producer': 'producer',
      'CreationDate': 'creationDate',
      'ModDate': 'modDate',
    };
    final result = <String, String>{};
    for (final entry in wanted.entries) {
      final value = entries[entry.key];
      if (value != null && value.trim().isNotEmpty) {
        result[entry.value] = value.trim();
      }
    }
    String? xmp;
    try {
      final xmpRes = await _run(
        _mutool,
        <String>[...base, '-b', file.path, 'trailer/Root/Metadata'],
        cancel: cancel,
        timeoutOverride: const Duration(seconds: 30),
        maxOutputBytes: 8 * 1024 * 1024,
      );
      final output = xmpRes.stdout.trim();
      if (output.isNotEmpty && output != 'null') xmp = output;
    } on CancelledException {
      rethrow;
    } on AppException {
      xmp = null;
    }
    int? pdfaPart;
    String? pdfaConformance;
    if (xmp != null) {
      final parsed = _parseXmpFields(xmp);
      for (final entry in parsed.fields.entries) {
        result.putIfAbsent(entry.key, () => entry.value);
      }
      pdfaPart = parsed.pdfaPart;
      pdfaConformance = parsed.pdfaConformance;
    }
    return (
      metadata: result,
      xmp: xmp,
      pdfaPart: pdfaPart,
      pdfaConformance: pdfaConformance,
    );
  }

  Future<Map<String, String>> _readMetadata(
    File file,
    String? password,
    CancellationToken? cancel,
  ) async {
    try {
      return (await _readMetadataFull(file, password, cancel)).metadata;
    } on CancelledException {
      rethrow;
    } on AppException catch (error) {
      AppLogger.debug('pdf', 'Метаданные недоступны: ${error.message}');
      return const <String, String>{};
    }
  }

  Future<void> _requirePasswordIfEncrypted(
    File file,
    String? password,
    CancellationToken? cancel,
  ) async {
    if (!await _isEncrypted(file, cancel)) return;
    final result = await runner.run(
      ProcessRequest(
        executable: _qpdf,
        arguments: <String>[
          '--show-npages',
          if (password != null && password.isNotEmpty) '--password=$password',
          file.path,
        ],
        timeout: const Duration(seconds: 30),
      ),
      cancel: cancel,
    );
    if (result.exitCode != 0) {
      throw const EngineException(
        'PDF защищён паролем: требуется корректный пароль или файл повреждён.',
      );
    }
  }

  @override
  Future<PdfMetadata> readMetadata(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    cancel?.throwIfCancelled();
    try {
      await _requirePasswordIfEncrypted(source, password, cancel);
      final full = await _readMetadataFull(source, password, cancel);
      return PdfMetadata.fromMap(
        full.metadata,
        hasXmp: full.xmp != null,
        pdfaPart: full.pdfaPart,
        pdfaConformance: full.pdfaConformance,
      );
    } on CancelledException {
      rethrow;
    } on AppException catch (error) {
      throw EngineException(
        'Не удалось прочитать метаданные PDF: ${error.message}',
        cause: error,
      );
    }
  }

  String? _decodePdfLiteralOrHex(String raw) {
    final text = raw.trim();
    if (text.startsWith('(') && text.endsWith(')')) {
      return _decodePdfBytes(
        _parsePdfLiteral(text.substring(1, text.length - 1)),
      );
    }
    if (text.startsWith('<') && text.endsWith('>')) {
      final hex = text
          .substring(1, text.length - 1)
          .replaceAll(RegExp(r'\s'), '');
      if (hex.length.isOdd) return null;
      final bytes = <int>[];
      for (var i = 0; i < hex.length; i += 2) {
        final value = int.tryParse(hex.substring(i, i + 2), radix: 16);
        if (value == null) return null;
        bytes.add(value);
      }
      return _decodePdfBytes(bytes);
    }
    if (text.startsWith('/')) return text.substring(1);
    return null;
  }

  List<int> _parsePdfLiteral(String content) {
    final out = <int>[];
    for (var i = 0; i < content.length; i++) {
      final code = content.codeUnitAt(i);
      if (code != 0x5C) {
        out.add(code & 0xFF);
        continue;
      }
      if (i + 1 >= content.length) break;
      final next = content.codeUnitAt(++i);
      switch (next) {
        case 0x6E:
          out.add(0x0A);
        case 0x72:
          out.add(0x0D);
        case 0x74:
          out.add(0x09);
        case 0x62:
          out.add(0x08);
        case 0x66:
          out.add(0x0C);
        case 0x28:
        case 0x29:
        case 0x5C:
          out.add(next);
        case 0x0D:
          if (i + 1 < content.length && content.codeUnitAt(i + 1) == 0x0A) {
            i++;
          }
        case 0x0A:
          break;
        default:
          if (next >= 0x30 && next <= 0x37) {
            var value = next - 0x30;
            var digits = 1;
            while (digits < 3 &&
                i + 1 < content.length &&
                content.codeUnitAt(i + 1) >= 0x30 &&
                content.codeUnitAt(i + 1) <= 0x37) {
              i++;
              digits++;
              value = value * 8 + (content.codeUnitAt(i) - 0x30);
            }
            out.add(value & 0xFF);
          } else {
            out.add(next & 0xFF);
          }
      }
    }
    return out;
  }

  String _decodePdfBytes(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes, allowInvalid: true);
    }
  }

  @override
  Future<List<PdfPageGeometry>> pageGeometries(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(file, 'PDF-файл');
    final res = await _run(
      _mutool,
      <String>[
        'pages',
        if (password != null && password.isNotEmpty) ...<String>[
          '-p',
          password,
        ],
        file.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 60),
    );
    final pages = <PdfPageGeometry>[];
    final pagePattern = RegExp(r'<page\b[^>]*>([\s\S]*?)</page>');
    for (final pageMatch in pagePattern.allMatches(res.stdout)) {
      final body = pageMatch.group(1)!;
      final media = _parseBox(body, 'MediaBox');
      final crop = _parseBox(body, 'CropBox');
      if (media == null && crop == null) {
        throw const EngineException(
          'Не удалось определить размеры страницы PDF.',
        );
      }
      final box = crop ?? media!;
      final mediaBox = media ?? box;
      final width = (box[2] - box[0]).abs();
      final height = (box[3] - box[1]).abs();
      final rotateMatch = RegExp(r'<Rotate\s+v="([^"]+)"').firstMatch(body);
      final rawRotation = int.tryParse(rotateMatch?.group(1) ?? '0') ?? 0;
      final rotation = ((rawRotation % 360) + 360) % 360;
      final swapped = rotation == 90 || rotation == 270;
      pages.add(
        PdfPageGeometry(
          width: swapped ? height : width,
          height: swapped ? width : height,
          rotation: rotation,
          mediaBox: mediaBox,
          cropBox: crop,
        ),
      );
    }
    if (pages.isEmpty) {
      throw const EngineException('В PDF не найдено ни одной страницы.');
    }
    return pages;
  }

  List<double>? _parseBox(String body, String name) {
    final match = RegExp('<$name\\s+([^/>]+)/?>').firstMatch(body);
    if (match == null) return null;
    final attrs = match.group(1)!;
    double? value(String key) {
      final m = RegExp('$key="([^"]+)"').firstMatch(attrs);
      return m == null ? null : double.tryParse(m.group(1)!);
    }

    final l = value('l');
    final b = value('b');
    final r = value('r');
    final t = value('t');
    if (l == null || b == null || r == null || t == null) return null;
    return <double>[l, b, r, t];
  }

  /* ------------------------------------------------------- render and text */

  @override
  Future<File> renderPage(
    File source,
    int pageIndex,
    File targetPng, {
    int dpi = 96,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (pageIndex < 0) {
      throw const EngineException('Некорректный индекс страницы PDF.');
    }
    if (dpi < 12 || dpi > 600) {
      throw const EngineException(
        'DPI рендера должен быть в диапазоне 12–600.',
      );
    }
    await _prepareTarget(targetPng);
    await _run(
      _mutool,
      <String>[
        'draw',
        '-q',
        if (password != null && password.isNotEmpty) ...<String>[
          '-p',
          password,
        ],
        '-r',
        '$dpi',
        '-c',
        'rgb',
        '-o',
        targetPng.path,
        source.path,
        '${pageIndex + 1}',
      ],
      cancel: cancel,
      timeoutOverride: const Duration(minutes: 2),
    );
    if (!await targetPng.exists() || await targetPng.length() == 0) {
      throw EngineException('Не удалось отрисовать страницу ${pageIndex + 1}.');
    }
    return targetPng;
  }

  @override
  Future<String> extractText(
    File source, {
    String? password,
    int? pageIndex,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final res = await _run(
      _mutool,
      <String>[
        'draw',
        '-q',
        '-F',
        'txt',
        if (password != null && password.isNotEmpty) ...<String>[
          '-p',
          password,
        ],
        source.path,
        if (pageIndex != null) '${pageIndex + 1}',
      ],
      cancel: cancel,
      timeoutOverride: const Duration(minutes: 2),
      maxOutputBytes: 64 * 1024 * 1024,
    );
    return res.stdout;
  }

  @override
  Future<PdfStructuredText> extractStructured(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final geometries = await pageGeometries(
      source,
      password: password,
      cancel: cancel,
    );
    final res = await _run(
      _mutool,
      <String>[
        'draw',
        '-q',
        '-F',
        'stext.json',
        if (password != null && password.isNotEmpty) ...<String>[
          '-p',
          password,
        ],
        source.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(minutes: 2),
      maxOutputBytes: 64 * 1024 * 1024,
    );
    final decoded = jsonDecode(res.stdout);
    if (decoded is! Map<String, dynamic>) {
      throw const EngineException(
        'Не удалось разобрать структурированный текст PDF.',
      );
    }
    final rawPages = decoded['pages'];
    if (rawPages is! List) {
      throw const EngineException('В ответе stext.json отсутствуют страницы.');
    }
    final pages = <PdfTextPage>[];
    for (var index = 0; index < rawPages.length; index++) {
      final rawPage = rawPages[index];
      final lines = <PdfTextLine>[];
      if (rawPage is Map) {
        final blocks = rawPage['blocks'];
        if (blocks is List) {
          for (final block in blocks) {
            if (block is! Map || block['type'] != 'text') continue;
            final rawLines = block['lines'];
            if (rawLines is! List) continue;
            for (final rawLine in rawLines) {
              if (rawLine is! Map) continue;
              final text = rawLine['text']?.toString() ?? '';
              if (text.isEmpty) continue;
              final bbox = rawLine['bbox'];
              if (bbox is! Map) continue;
              final font = rawLine['font'];
              lines.add(
                PdfTextLine(
                  pageIndex: index,
                  text: text,
                  x: (bbox['x'] as num?)?.toDouble() ?? 0,
                  y: (bbox['y'] as num?)?.toDouble() ?? 0,
                  width: (bbox['w'] as num?)?.toDouble() ?? 0,
                  height: (bbox['h'] as num?)?.toDouble() ?? 0,
                  fontSize: font is Map
                      ? (font['size'] as num?)?.toDouble()
                      : null,
                ),
              );
            }
          }
        }
      }
      final geometry = index < geometries.length
          ? geometries[index]
          : const PdfPageGeometry(width: 595, height: 842);
      pages.add(
        PdfTextPage(
          pageIndex: index,
          width: geometry.width,
          height: geometry.height,
          lines: lines,
        ),
      );
    }
    return PdfStructuredText(pages: pages);
  }

  @override
  Future<List<PdfOutlineItem>> outlines(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final res = await _run(
      _qpdf,
      <String>[
        '--json',
        '--json-key=outlines',
        if (password != null && password.isNotEmpty) '--password=$password',
        source.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 60),
      maxOutputBytes: 16 * 1024 * 1024,
    );
    final decoded = jsonDecode(res.stdout);
    if (decoded is! Map) return const <PdfOutlineItem>[];
    final raw = decoded['outlines'];
    if (raw is! List) return const <PdfOutlineItem>[];
    return _parseOutlines(raw);
  }

  List<PdfOutlineItem> _parseOutlines(List<dynamic> raw) {
    final result = <PdfOutlineItem>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final title = (item['title'] ?? '').toString().trim();
      final pos = item['destpageposfrom1'];
      final pageIndex = pos is num && pos.toInt() >= 1 ? pos.toInt() - 1 : null;
      final kidsRaw = item['kids'];
      final children = kidsRaw is List
          ? _parseOutlines(kidsRaw)
          : const <PdfOutlineItem>[];
      if (title.isNotEmpty) {
        result.add(
          PdfOutlineItem(
            title: title,
            pageIndex: pageIndex,
            children: children,
          ),
        );
      } else if (children.isNotEmpty) {
        result.addAll(children);
      }
    }
    return result;
  }

  /* ---------------------------------------------------------- merge/split */

  @override
  Future<File> merge(
    List<File> inputs,
    File target, {
    CancellationToken? cancel,
  }) async {
    if (inputs.isEmpty) {
      throw const EngineException('Не переданы PDF-файлы для объединения.');
    }
    for (final input in inputs) {
      await _requireFile(input, 'PDF-файл');
    }
    await _prepareTarget(target);
    final args = <String>['--empty', '--pages'];
    for (final input in inputs) {
      args.addAll(<String>[input.path, '1-z']);
    }
    args.addAll(<String>['--', target.path]);
    await _run(
      _qpdf,
      args,
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не создал объединённый PDF.');
    }
    return target;
  }

  @override
  Future<File> extractPages(
    File source,
    List<int> pages,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (pages.isEmpty) {
      throw const EngineException('Не выбран ни один раздел/страница PDF.');
    }
    if (pages.any((index) => index < 0)) {
      throw const EngineException(
        'Индекс страницы PDF не может быть отрицательным.',
      );
    }
    await _prepareTarget(target);
    final ranges = pages.map((index) => '${index + 1}').join(',');
    final args = <String>[
      if (password != null && password.isNotEmpty) '--password=$password',
      source.path,
      '--pages',
      '.',
      ranges,
      '--',
      target.path,
    ];
    await _run(
      _qpdf,
      args,
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не создал результат выборки страниц.');
    }
    return target;
  }

  @override
  Future<File> overlay(
    File base,
    File overlay,
    File target, {
    bool underlay = false,
    int? fromPage,
    int? toPage,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(base, 'Основной PDF');
    await _requireFile(overlay, 'Оверлей PDF');
    final baseCount = await _pageCount(base, password, cancel);
    final overlayCount = await _pageCount(overlay, null, cancel);
    if (overlayCount < 1) {
      throw const EngineException('PDF-оверлей не содержит страниц.');
    }
    final start = fromPage == null ? 1 : min(fromPage + 1, baseCount);
    final end = toPage == null ? baseCount : min(toPage + 1, baseCount);
    if (start > end || start > baseCount) {
      throw const EngineException('Диапазон страниц для наложения пуст.');
    }
    await _prepareTarget(target);
    final repeatRange = overlayCount == 1 ? '1' : '1-z';
    final args = <String>[
      if (password != null && password.isNotEmpty) '--password=$password',
      base.path,
      underlay ? '--underlay' : '--overlay',
      overlay.path,
      '--from=1-z',
      '--repeat=$repeatRange',
      '--to=$start-$end',
      '--',
      target.path,
    ];
    await _run(
      _qpdf,
      args,
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не создал PDF с наложением.');
    }
    return target;
  }

  Future<int> _pageCount(
    File file,
    String? password,
    CancellationToken? cancel,
  ) async {
    final res = await _run(
      _qpdf,
      <String>[
        '--show-npages',
        if (password != null && password.isNotEmpty) '--password=$password',
        file.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 60),
    );
    final count = int.tryParse(res.stdout.trim());
    if (count == null || count < 0) {
      throw const EngineException('Не удалось определить число страниц PDF.');
    }
    return count;
  }

  /* ------------------------------------------------------ encryption/info */

  @override
  Future<File> encrypt(
    File source,
    File target,
    PdfEncryptOptions options, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    await _prepareTarget(target);
    final user = options.userPassword ?? '';
    var owner = options.ownerPassword ?? '';
    if (owner.isEmpty) {
      // Случайный пароль владельца не даёт снять ограничения без пароля.
      final random = Random.secure();
      owner = List<String>.generate(
        24,
        (_) => random.nextInt(16).toRadixString(16),
      ).join();
    }
    final perms = options.permissions;
    final printOpt = !perms.print
        ? 'none'
        : (perms.printHighQuality ? 'full' : 'low');
    String modifyOpt;
    if (perms.modify) {
      modifyOpt = 'all';
    } else if (perms.annotate) {
      modifyOpt = 'annotate';
    } else if (perms.forms) {
      modifyOpt = 'form';
    } else if (perms.assemble) {
      modifyOpt = 'assembly';
    } else {
      modifyOpt = 'none';
    }
    final args = <String>[
      if (password != null && password.isNotEmpty) '--password=$password',
      '--encrypt',
      '--user-password=$user',
      '--owner-password=$owner',
      '--bits=256',
      '--print=$printOpt',
      '--modify=$modifyOpt',
      '--extract=${perms.copy ? 'y' : 'n'}',
      '--accessibility=${perms.accessibility ? 'y' : 'n'}',
      '--form=${perms.forms ? 'y' : 'n'}',
      '--annotate=${perms.annotate ? 'y' : 'n'}',
      '--assemble=${perms.assemble ? 'y' : 'n'}',
      '--',
      source.path,
      target.path,
    ];
    await _run(
      _qpdf,
      args,
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не создал зашифрованный PDF.');
    }
    return target;
  }

  @override
  Future<File> decrypt(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    await _prepareTarget(target);
    await _run(
      _qpdf,
      <String>[
        if (password != null && password.isNotEmpty) '--password=$password',
        '--decrypt',
        source.path,
        target.path,
      ],
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException(
        'Не удалось снять защиту PDF (неверный пароль или повреждённый файл).',
      );
    }
    return target;
  }

  @override
  Future<File> linearize(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    await _prepareTarget(target);
    await _run(
      _qpdf,
      <String>[
        if (password != null && password.isNotEmpty) '--password=$password',
        '--linearize',
        source.path,
        target.path,
      ],
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не создал линеаризованный PDF.');
    }
    return target;
  }

  @override
  Future<File> repair(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (p.equals(
      p.normalize(source.absolute.path),
      p.normalize(target.absolute.path),
    )) {
      throw const EngineException(
        'Восстановление не перезаписывает исходный PDF (используйте отдельный целевой файл).',
      );
    }
    await _prepareTarget(target);
    await _run(
      _qpdf,
      <String>[source.path, target.path],
      cancel: cancel,
      allowedExitCodes: const <int>[0, 3],
    );
    if (!await target.exists() || await target.length() == 0) {
      throw const EngineException('QPDF не смог восстановить PDF-файл.');
    }
    return target;
  }

  @override
  Future<bool> validate(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final res = await runner.run(
      ProcessRequest(
        executable: _qpdf,
        arguments: <String>[
          if (password != null && password.isNotEmpty) '--password=$password',
          '--check',
          source.path,
        ],
        timeout: const Duration(minutes: 3),
      ),
      cancel: cancel,
    );
    return res.exitCode == 0 || res.exitCode == 3;
  }

  @override
  Future<File> sanitizeMetadata(
    File source,
    File target, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final work = await _makeWorkDir(target, 'sanitize');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final removeAttachments = await _attachmentRemoveArgs(
        workingSource,
        null,
        cancel,
      );
      var cleanSource = workingSource;
      if (removeAttachments.isNotEmpty) {
        final noAtt = File(p.join(work.path, 'no_attachments.pdf'));
        await _run(
          _qpdf,
          <String>[...removeAttachments, workingSource.path, noAtt.path],
          cancel: cancel,
          allowedExitCodes: const <int>[0, 3],
        );
        if (!await noAtt.exists()) {
          throw const EngineException('Не удалось удалить вложения PDF.');
        }
        cleanSource = noAtt;
      }
      await _prepareTarget(target);
      final script =
          '''
var doc = new PDFDocument(${jsonEncode(_jsPath(cleanSource))});
doc.getTrailer().delete("Info");
var root = doc.getTrailer().get("Root");
root.delete("Metadata");
doc.save(${jsonEncode(_jsPath(target))}, "garbage=deduplicate,compress=yes");
''';
      await _runJs(work, 'sanitize.js', script, cancel: cancel);
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException('Не удалось очистить метаданные PDF.');
      }
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  static const Map<String, String> _infoFieldKeys = <String, String>{
    'title': 'Title',
    'author': 'Author',
    'subject': 'Subject',
    'keywords': 'Keywords',
    'creator': 'Creator',
    'producer': 'Producer',
    'creationDate': 'CreationDate',
    'modDate': 'ModDate',
  };

  String _xmlEscape(String value) {
    final cleaned = value.replaceAll(
      RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]'),
      '',
    );
    return cleaned
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  String _buildMetadataXmp(Map<String, String> metadata) {
    String? read(String key) {
      final value = metadata[key]?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final title = read('title');
    final author = read('author');
    final subject = read('subject');
    final keywords = read('keywords');
    final creator = read('creator');
    final producer = read('producer');
    final creationDate = read('creationDate');
    final modDate = read('modDate');
    final buffer = StringBuffer()
      ..write('<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>')
      ..write('<x:xmpmeta xmlns:x="adobe:ns:meta/">')
      ..write(
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">',
      )
      ..write(
        '<rdf:Description rdf:about="" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
        'xmlns:pdf="http://ns.adobe.com/pdf/1.3/">',
      );
    if (title != null) {
      buffer.write(
        '<dc:title><rdf:Alt><rdf:li xml:lang="x-default">'
        '${_xmlEscape(title)}</rdf:li></rdf:Alt></dc:title>',
      );
    }
    if (author != null) {
      buffer.write(
        '<dc:creator><rdf:Seq><rdf:li>${_xmlEscape(author)}</rdf:li>'
        '</rdf:Seq></dc:creator>',
      );
    }
    if (subject != null) {
      buffer.write(
        '<dc:description><rdf:Alt><rdf:li xml:lang="x-default">'
        '${_xmlEscape(subject)}</rdf:li></rdf:Alt></dc:description>',
      );
    }
    if (keywords != null) {
      buffer.write('<pdf:Keywords>${_xmlEscape(keywords)}</pdf:Keywords>');
    }
    if (creator != null) {
      buffer.write('<xmp:CreatorTool>${_xmlEscape(creator)}</xmp:CreatorTool>');
    }
    if (producer != null) {
      buffer.write('<pdf:Producer>${_xmlEscape(producer)}</pdf:Producer>');
    }
    if (creationDate != null) {
      buffer.write(
        '<xmp:CreateDate>${_xmlEscape(creationDate)}</xmp:CreateDate>',
      );
    }
    if (modDate != null) {
      buffer.write('<xmp:ModifyDate>${_xmlEscape(modDate)}</xmp:ModifyDate>');
    }
    buffer.write('</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>');
    return buffer.toString();
  }

  String _toAsciiXml(String xml) {
    final buffer = StringBuffer();
    for (final rune in xml.runes) {
      if (rune <= 0x7F) {
        buffer.writeCharCode(rune);
      } else {
        buffer.write('&#x${rune.toRadixString(16).toUpperCase()};');
      }
    }
    return buffer.toString();
  }

  static const String _xmpRdfNs = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
  static const String _xmpDcNs = 'http://purl.org/dc/elements/1.1/';
  static const String _xmpXmpNs = 'http://ns.adobe.com/xap/1.0/';
  static const String _xmpPdfNs = 'http://ns.adobe.com/pdf/1.3/';
  static const String _xmpPdfaNs = 'http://www.aiim.org/pdfa/ns/id/';
  static const String _xmpXmlNs = 'http://www.w3.org/XML/1998/namespace';

  static const Map<String, List<String>> _xmpFieldSpecs =
      <String, List<String>>{
        'title': <String>[_xmpDcNs, 'title'],
        'author': <String>[_xmpDcNs, 'creator'],
        'subject': <String>[_xmpDcNs, 'description'],
        'keywords': <String>[_xmpPdfNs, 'Keywords'],
        'creator': <String>[_xmpXmpNs, 'CreatorTool'],
        'producer': <String>[_xmpPdfNs, 'Producer'],
        'creationDate': <String>[_xmpXmpNs, 'CreateDate'],
        'modDate': <String>[_xmpXmpNs, 'ModifyDate'],
      };

  String? _xmpAttributeValue(
    XmlDocument document,
    String namespaceUri,
    String local,
  ) {
    for (final element in document.descendants.whereType<XmlElement>()) {
      for (final attribute in element.attributes) {
        if (attribute.name.local != local ||
            attribute.name.namespaceUri != namespaceUri) {
          continue;
        }
        final value = attribute.value.trim();
        if (value.isNotEmpty) return value;
      }
    }
    return null;
  }

  String? _xmpSimpleValue(
    XmlDocument document,
    String namespaceUri,
    String local,
  ) {
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local != local ||
          element.name.namespaceUri != namespaceUri) {
        continue;
      }
      final value = element.innerText.trim();
      if (value.isNotEmpty) return value;
    }
    return _xmpAttributeValue(document, namespaceUri, local);
  }

  String? _xmpLocalizedValue(
    XmlDocument document,
    String namespaceUri,
    String local,
  ) {
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local != local ||
          element.name.namespaceUri != namespaceUri) {
        continue;
      }
      String? fallback;
      for (final item in element.descendants.whereType<XmlElement>()) {
        if (item.name.local != 'li') continue;
        if (item.name.namespaceUri != null &&
            item.name.namespaceUri != _xmpRdfNs) {
          continue;
        }
        final text = item.innerText.trim();
        if (text.isEmpty) continue;
        for (final attribute in item.attributes) {
          final isLang =
              attribute.name.local == 'lang' &&
              (attribute.name.namespaceUri == _xmpXmlNs ||
                  attribute.name.qualified == 'xml:lang');
          if (isLang && attribute.value.trim().toLowerCase() == 'x-default') {
            return text;
          }
        }
        fallback ??= text;
      }
      if (fallback != null) return fallback;
      final plain = element.innerText.trim();
      if (plain.isNotEmpty) return plain;
    }
    return _xmpAttributeValue(document, namespaceUri, local);
  }

  String? _xmpSequenceValue(
    XmlDocument document,
    String namespaceUri,
    String local,
  ) {
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local != local ||
          element.name.namespaceUri != namespaceUri) {
        continue;
      }
      final values = <String>[];
      for (final item in element.descendants.whereType<XmlElement>()) {
        if (item.name.local != 'li') continue;
        if (item.name.namespaceUri != null &&
            item.name.namespaceUri != _xmpRdfNs) {
          continue;
        }
        final text = item.innerText.trim();
        if (text.isNotEmpty) values.add(text);
      }
      if (values.isNotEmpty) return values.join(', ');
      final plain = element.innerText.trim();
      if (plain.isNotEmpty) return plain;
    }
    return _xmpAttributeValue(document, namespaceUri, local);
  }

  ({Map<String, String> fields, int? pdfaPart, String? pdfaConformance})
  _parseXmpFields(String xml) {
    final fields = <String, String>{};
    int? pdfaPart;
    String? pdfaConformance;
    try {
      final document = XmlDocument.parse(xml);
      void put(String key, String? value) {
        if (value != null && value.trim().isNotEmpty) {
          fields[key] = value.trim();
        }
      }

      put('title', _xmpLocalizedValue(document, _xmpDcNs, 'title'));
      put('author', _xmpSequenceValue(document, _xmpDcNs, 'creator'));
      put('subject', _xmpLocalizedValue(document, _xmpDcNs, 'description'));
      put('keywords', _xmpSimpleValue(document, _xmpPdfNs, 'Keywords'));
      put('creator', _xmpSimpleValue(document, _xmpXmpNs, 'CreatorTool'));
      put('producer', _xmpSimpleValue(document, _xmpPdfNs, 'Producer'));
      put('creationDate', _xmpSimpleValue(document, _xmpXmpNs, 'CreateDate'));
      put('modDate', _xmpSimpleValue(document, _xmpXmpNs, 'ModifyDate'));
      String? rawPart;
      String? rawConformance;
      void readMarker(String local, String value) {
        final trimmed = value.trim();
        if (trimmed.isEmpty) return;
        if (local == 'part' && rawPart == null) rawPart = trimmed;
        if (local == 'conformance' && rawConformance == null) {
          rawConformance = trimmed;
        }
      }

      for (final element in document.descendants.whereType<XmlElement>()) {
        if (element.name.namespaceUri == _xmpPdfaNs) {
          readMarker(element.name.local, element.innerText);
        }
        for (final attribute in element.attributes) {
          if (attribute.name.namespaceUri == _xmpPdfaNs) {
            readMarker(attribute.name.local, attribute.value);
          }
        }
      }
      final partValue = rawPart;
      final confValue = rawConformance;
      if (partValue != null && RegExp(r'^[123]$').hasMatch(partValue)) {
        pdfaPart = int.tryParse(partValue);
      }
      if (confValue != null && RegExp(r'^[aAbBuU]$').hasMatch(confValue)) {
        pdfaConformance = confValue.toLowerCase();
      }
    } on XmlException catch (error) {
      AppLogger.debug('pdf', 'Не удалось разобрать XMP-метаданные: $error');
    }
    return (
      fields: fields,
      pdfaPart: pdfaPart,
      pdfaConformance: pdfaConformance,
    );
  }

  String _xmpPrefixForNamespace(String namespaceUri) {
    if (namespaceUri == _xmpDcNs) return 'dc';
    if (namespaceUri == _xmpXmpNs) return 'xmp';
    if (namespaceUri == _xmpPdfNs) return 'pdf';
    if (namespaceUri == _xmpRdfNs) return 'rdf';
    if (namespaceUri == _xmpPdfaNs) return 'pdfaid';
    return 'ns';
  }

  void _xmpEnsureNamespace(
    XmlElement element,
    String prefix,
    String namespaceUri,
  ) {
    final qualified = 'xmlns:$prefix';
    XmlNode? node = element;
    while (node != null) {
      if (node is XmlElement) {
        for (final attribute in node.attributes) {
          if (attribute.name.qualified == qualified) return;
        }
      }
      node = node.parent;
    }
    element.attributes.add(XmlAttribute(XmlName(qualified), namespaceUri));
  }

  XmlElement _xmpAltElement(
    String prefix,
    String local,
    String namespaceUri,
    String value,
  ) {
    final name = XmlName.parts(
      local,
      prefix: prefix,
      namespaceUri: namespaceUri,
    );
    return XmlElement(name, const <XmlAttribute>[], <XmlNode>[
      XmlElement(
        XmlName.parts('Alt', prefix: 'rdf', namespaceUri: _xmpRdfNs),
        const <XmlAttribute>[],
        <XmlNode>[
          XmlElement(
            XmlName.parts('li', prefix: 'rdf', namespaceUri: _xmpRdfNs),
            <XmlAttribute>[
              XmlAttribute(
                XmlName.parts('lang', prefix: 'xml', namespaceUri: _xmpXmlNs),
                'x-default',
              ),
            ],
            <XmlNode>[XmlText(value)],
          ),
        ],
      ),
    ]);
  }

  XmlElement _xmpSeqElement(String local, String namespaceUri, String value) {
    return XmlElement(
      XmlName.parts(local, prefix: 'dc', namespaceUri: namespaceUri),
      const <XmlAttribute>[],
      <XmlNode>[
        XmlElement(
          XmlName.parts('Seq', prefix: 'rdf', namespaceUri: _xmpRdfNs),
          const <XmlAttribute>[],
          <XmlNode>[
            XmlElement(
              XmlName.parts('li', prefix: 'rdf', namespaceUri: _xmpRdfNs),
              const <XmlAttribute>[],
              <XmlNode>[XmlText(value)],
            ),
          ],
        ),
      ],
    );
  }

  /// Вливает актуальные поля Info в существующий XMP-документ, сохраняя
  /// неизвестные свойства и маркеры `pdfaid:*` (PDF/A).
  String _mergeXmpXml(String existingXml, Map<String, String> merged) {
    XmlDocument document;
    try {
      document = XmlDocument.parse(existingXml);
    } on XmlException catch (error) {
      AppLogger.warn(
        'pdf',
        'Существующий XMP повреждён ($error); XMP пересобран из Info.',
      );
      return _buildMetadataXmp(merged);
    }
    XmlElement? rdf;
    for (final element in document.descendants.whereType<XmlElement>()) {
      if (element.name.local == 'RDF' &&
          (element.name.namespaceUri == _xmpRdfNs ||
              element.name.namespaceUri == null)) {
        rdf = element;
        break;
      }
    }
    if (rdf == null) {
      AppLogger.warn(
        'pdf',
        'В XMP отсутствует rdf:RDF; XMP пересобран из Info.',
      );
      return _buildMetadataXmp(merged);
    }
    XmlElement? description;
    for (final element in rdf.descendants.whereType<XmlElement>()) {
      if (element.name.local == 'Description' &&
          (element.name.namespaceUri == _xmpRdfNs ||
              element.name.namespaceUri == null)) {
        description = element;
        break;
      }
    }
    if (description == null) {
      description = XmlElement(
        XmlName.parts('Description', prefix: 'rdf', namespaceUri: _xmpRdfNs),
        <XmlAttribute>[
          XmlAttribute(
            XmlName.parts('about', prefix: 'rdf', namespaceUri: _xmpRdfNs),
            '',
          ),
        ],
      );
      rdf.children.add(description);
    }
    _xmpEnsureNamespace(description, 'rdf', _xmpRdfNs);

    for (final spec in _xmpFieldSpecs.values) {
      final namespaceUri = spec[0];
      final local = spec[1];
      final existingElements = document.descendants
          .whereType<XmlElement>()
          .where(
            (element) =>
                element.name.local == local &&
                element.name.namespaceUri == namespaceUri,
          )
          .toList(growable: false);
      for (final element in existingElements) {
        if (element.parent != null) element.remove();
      }
      for (final element in document.descendants.whereType<XmlElement>().toList(
        growable: false,
      )) {
        final existingAttributes = element.attributes
            .where(
              (attribute) =>
                  attribute.name.local == local &&
                  attribute.name.namespaceUri == namespaceUri,
            )
            .toList(growable: false);
        for (final attribute in existingAttributes) {
          attribute.remove();
        }
      }
    }

    for (final entry in merged.entries) {
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      final spec = _xmpFieldSpecs[entry.key];
      if (spec == null) continue;
      final namespaceUri = spec[0];
      final local = spec[1];
      final prefix = _xmpPrefixForNamespace(namespaceUri);
      _xmpEnsureNamespace(description, prefix, namespaceUri);
      final XmlElement property;
      if (entry.key == 'title' || entry.key == 'subject') {
        property = _xmpAltElement(prefix, local, namespaceUri, value);
      } else if (entry.key == 'author') {
        property = _xmpSeqElement(local, namespaceUri, value);
      } else {
        property = XmlElement(
          XmlName.parts(local, prefix: prefix, namespaceUri: namespaceUri),
          const <XmlAttribute>[],
          <XmlNode>[XmlText(value)],
        );
      }
      description.children.add(property);
    }
    return document.toXmlString();
  }

  @override
  Future<File> updateMetadata(
    File source,
    File target, {
    required PdfMetadataUpdate update,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (!update.hasAnyAction) {
      throw const EngineException('Не заданы изменения метаданных PDF.');
    }
    for (final entry in update.changedFields.entries) {
      if (entry.value.length > 4096) {
        throw EngineException(
          'Значение поля метаданных «${entry.key}» слишком длинное '
          '(максимум 4096 символов).',
        );
      }
    }
    onProgress?.call(0.1, 'Подготовка метаданных');
    final work = await _makeWorkDir(target, 'metadata');
    try {
      var workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      if (update.removeAttachments) {
        cancel?.throwIfCancelled();
        final removeArgs = await _attachmentRemoveArgs(
          workingSource,
          null,
          cancel,
        );
        if (removeArgs.isNotEmpty) {
          final withoutAttachments = File(
            p.join(work.path, 'no_attachments.pdf'),
          );
          await _run(
            _qpdf,
            <String>[
              ...removeArgs,
              workingSource.path,
              withoutAttachments.path,
            ],
            cancel: cancel,
            allowedExitCodes: const <int>[0, 3],
          );
          if (!await withoutAttachments.exists() ||
              await withoutAttachments.length() == 0) {
            throw const EngineException('Не удалось удалить вложения PDF.');
          }
          workingSource = withoutAttachments;
        }
      }
      onProgress?.call(0.45, 'Обновление Info и XMP');
      final full = update.touchesMetadata
          ? await _readMetadataFull(workingSource, null, cancel)
          : null;
      final current = full?.metadata ?? const <String, String>{};
      final existingXmp = full?.xmp;
      final merged = <String, String>{};
      if (update.touchesMetadata) {
        if (!update.stripAll) merged.addAll(current);
        for (final entry in update.changedFields.entries) {
          final value = entry.value.trim();
          if (value.isEmpty) {
            merged.remove(entry.key);
          } else {
            merged[entry.key] = value;
          }
        }
      }
      final sets = <String, String>{};
      final deletes = <String>[];
      if (update.touchesMetadata && !update.stripAll) {
        for (final entry in update.changedFields.entries) {
          final pdfKey = _infoFieldKeys[entry.key]!;
          final value = entry.value.trim();
          if (value.isEmpty) {
            deletes.add(pdfKey);
          } else {
            sets[pdfKey] = value;
          }
        }
      }
      final stripFields = <String, String>{};
      if (update.touchesMetadata && update.stripAll) {
        for (final entry in merged.entries) {
          stripFields[_infoFieldKeys[entry.key]!] = entry.value;
        }
      }
      String? xmpAscii;
      if (update.touchesMetadata) {
        String? xmpOut;
        if (update.stripAll) {
          if (merged.isNotEmpty) xmpOut = _buildMetadataXmp(merged);
        } else if (existingXmp != null && existingXmp.trim().isNotEmpty) {
          // Сохраняем существующий XMP (неизвестные свойства, pdfaid:* PDF/A)
          // и вливаем в него актуальные поля Info.
          xmpOut = _mergeXmpXml(existingXmp, merged);
        } else if (merged.isNotEmpty) {
          xmpOut = _buildMetadataXmp(merged);
        }
        if (xmpOut != null) xmpAscii = _toAsciiXml(xmpOut);
      }
      final script = StringBuffer()
        ..writeln(
          'var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});',
        )
        ..writeln('var trailer = doc.getTrailer();')
        ..writeln('var root = trailer.get("Root");');
      if (update.touchesMetadata) {
        if (update.stripAll) {
          script.writeln('trailer.delete("Info");');
          if (stripFields.isNotEmpty) {
            script.writeln('var newInfo = doc.newDictionary();');
            stripFields.forEach((key, value) {
              script.writeln(
                'newInfo.put(${jsonEncode(key)}, '
                'doc.newString(${jsonEncode(value)}));',
              );
            });
            script.writeln('trailer.put("Info", newInfo);');
          }
        } else if (deletes.isNotEmpty) {
          script
            ..writeln('var info = trailer.get("Info");')
            ..writeln(
              'if (info && !info.isDictionary()) '
              '{ trailer.delete("Info"); info = null; }',
            )
            ..writeln('if (info) {');
          for (final key in deletes) {
            script.writeln('  info.delete(${jsonEncode(key)});');
          }
          script.writeln('}');
          if (sets.isNotEmpty) {
            script.writeln(
              'if (!info) { info = doc.newDictionary(); '
              'trailer.put("Info", info); }',
            );
            sets.forEach((key, value) {
              script.writeln(
                'info.put(${jsonEncode(key)}, '
                'doc.newString(${jsonEncode(value)}));',
              );
            });
          }
        } else if (sets.isNotEmpty) {
          script
            ..writeln('var info = trailer.get("Info");')
            ..writeln(
              'if (info && !info.isDictionary()) '
              '{ trailer.delete("Info"); info = null; }',
            )
            ..writeln(
              'if (!info) { info = doc.newDictionary(); '
              'trailer.put("Info", info); }',
            );
          sets.forEach((key, value) {
            script.writeln(
              'info.put(${jsonEncode(key)}, '
              'doc.newString(${jsonEncode(value)}));',
            );
          });
        }
        if (xmpAscii != null) {
          script
            ..writeln(
              'var meta = doc.addStream(new Buffer(${jsonEncode(xmpAscii)}), '
              'doc.newDictionary());',
            )
            ..writeln('meta.put("Type", doc.newName("Metadata"));')
            ..writeln('meta.put("Subtype", doc.newName("XML"));')
            ..writeln('root.put("Metadata", meta);');
        } else {
          script.writeln('root.delete("Metadata");');
        }
      }
      script.writeln(
        'doc.save(${jsonEncode(_jsPath(target))}, '
        '"garbage=deduplicate,compress=yes");',
      );
      await _prepareTarget(target);
      cancel?.throwIfCancelled();
      await _runJs(
        work,
        'update_metadata.js',
        script.toString(),
        cancel: cancel,
      );
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException('Не удалось обновить метаданные PDF.');
      }
      onProgress?.call(1.0, 'Готово');
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  @override
  Future<File> flatten(
    File source,
    File target, {
    bool annotations = true,
    bool forms = true,
    bool removeAnnotations = false,
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final flattenAnnotations = annotations && !removeAnnotations;
    if (!flattenAnnotations && !forms && !removeAnnotations) {
      throw const EngineException(
        'Не выбрано действие: включите объединение аннотаций/форм '
        'или удаление аннотаций.',
      );
    }
    onProgress?.call(0.1, 'Подготовка документа');
    final work = await _makeWorkDir(target, 'flatten');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final out = File(p.join(work.path, 'flattened.pdf'));
      final script = StringBuffer()
        ..writeln(
          'var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});',
        );
      if (flattenAnnotations || forms) {
        script.writeln(
          'doc.bake(${flattenAnnotations ? 'true' : 'false'}, '
          '${forms ? 'true' : 'false'});',
        );
      }
      if (removeAnnotations) {
        script.writeln('''
for (var p = 0; p < doc.countPages(); p++) {
  var pageObj = doc.loadPage(p).getObject();
  var annots = pageObj.get("Annots");
  if (!annots) continue;
  var kept = doc.newArray();
  for (var i = 0; i < annots.length; i++) {
    var item = annots.get(i);
    var subtype = item.get("Subtype");
    if (subtype && String(subtype) === "/Widget") kept.push(item);
  }
  if (kept.length > 0) pageObj.put("Annots", kept);
  else pageObj.delete("Annots");
}
''');
      }
      script.writeln(
        'doc.save(${jsonEncode(_jsPath(out))}, '
        '"garbage=deduplicate,compress=yes");',
      );
      cancel?.throwIfCancelled();
      await _runJs(work, 'flatten.js', script.toString(), cancel: cancel);
      if (!await out.exists() || await out.length() == 0) {
        throw const EngineException(
          'Не удалось объединить аннотации/формы PDF.',
        );
      }
      await _prepareTarget(target);
      await out.copy(target.path);
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException(
          'Не удалось сохранить результат объединения PDF.',
        );
      }
      onProgress?.call(1.0, 'Готово');
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  /* ----------------------------------------------------------- compression */

  int _thresholdForDpi(int dpi) {
    if (dpi <= 72) return 150;
    if (dpi <= 150) return 200;
    return dpi + 60;
  }

  Future<File> _compressAttempt({
    required File source,
    required Directory workDir,
    required int quality,
    required int dpi,
    required String label,
    required bool linearize,
    required bool bitonalOptimize,
    String? password,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    final raw = File(p.join(workDir.path, 'raw_$label.pdf'));
    final out = File(p.join(workDir.path, 'out_$label.pdf'));
    final threshold = _thresholdForDpi(dpi);
    final subsample = '$threshold,$dpi';
    final mutoolArgs = <String>[
      'clean',
      if (password != null && password.isNotEmpty) ...<String>['-p', password],
      '-gggg',
      '-z',
      '-f',
      '-i',
      '-e',
      '100',
      '--recompress-images-when',
      'always',
      '--color-image-recompress-method',
      'jpeg:$quality',
      '--gray-image-recompress-method',
      'jpeg:$quality',
      '--color-image-subsample-method',
      'bicubic',
      '--gray-image-subsample-method',
      'bicubic',
      '--color-image-subsample-dpi',
      subsample,
      '--gray-image-subsample-dpi',
      subsample,
      if (bitonalOptimize) ...<String>[
        '--bitonal-image-recompress-method',
        'jbig2',
      ],
      source.path,
      raw.path,
    ];
    await _run(_mutool, mutoolArgs, cancel: cancel);
    if (!await raw.exists()) {
      throw const EngineException('MuPDF не создал промежуточный PDF.');
    }
    if (linearize) {
      await _run(
        _qpdf,
        <String>['--linearize', raw.path, out.path],
        cancel: cancel,
        allowedExitCodes: const <int>[0, 3],
      );
      if (!await out.exists()) return raw;
      return out;
    }
    return raw;
  }

  @override
  Future<PdfCompressOutcome> compress(
    File source,
    File target,
    PdfCompressOptions options, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final originalBytes = await source.length();
    final work = await _makeWorkDir(target, 'compress');
    final presetDpi =
        options.dpi ??
        switch (options.preset) {
          PdfCompressionPreset.screen => 72,
          PdfCompressionPreset.office => 150,
          PdfCompressionPreset.print => 300,
        };
    final presetQuality =
        options.jpegQuality ??
        switch (options.preset) {
          PdfCompressionPreset.screen => 55,
          PdfCompressionPreset.office => 75,
          PdfCompressionPreset.print => 88,
        };
    var attempts = 0;

    Future<File> attempt(int quality, int dpi) {
      attempts++;
      final label = 'a${attempts}_q${quality}_d$dpi';
      return _compressAttempt(
        source: source,
        workDir: work,
        quality: quality.clamp(20, 95),
        dpi: dpi.clamp(24, 600),
        label: label,
        linearize: options.linearize,
        bitonalOptimize: options.bitonalOptimize,
        password: password,
        cancel: cancel,
      );
    }

    try {
      final targetBytes = options.targetBytes;
      if (targetBytes == null) {
        onProgress?.call(0.2, 'Сжатие изображений и потоков');
        final out = await attempt(presetQuality, presetDpi);
        final size = await out.length();
        await _prepareTarget(target);
        await out.copy(target.path);
        onProgress?.call(1.0, 'Готово');
        return PdfCompressOutcome(
          file: target,
          originalBytes: originalBytes,
          outputBytes: size,
          attempts: attempts,
          quality: presetQuality,
          dpi: presetDpi,
          withinTarget: true,
        );
      }
      if (targetBytes < 1024) {
        throw const EngineException(
          'Целевой размер PDF должен быть не меньше 1 КБ.',
        );
      }
      onProgress?.call(
        0.05,
        'Подбор параметров до ${(targetBytes / 1024).round()} КБ',
      );
      final ladder = <int>{
        presetDpi,
        for (final d in <int>[
          300,
          260,
          220,
          190,
          150,
          130,
          110,
          96,
          84,
          72,
          60,
          48,
          40,
          32,
        ])
          if (d <= presetDpi) d,
      }.toList()..sort((a, b) => b.compareTo(a));
      File? bestFile;
      var bestSize = 0;
      var bestQuality = 0;
      var bestDpi = 0;
      var found = false;
      const minQuality = 20;
      const maxQuality = 92;
      for (final dpi in ladder) {
        cancel?.throwIfCancelled();
        if (attempts >= 26) break;
        final lowFile = await attempt(minQuality, dpi);
        final lowSize = await lowFile.length();
        if (lowSize > targetBytes) {
          onProgress?.call(
            (0.1 + attempts * 0.025).clamp(0.0, 0.9),
            'DPI $dpi: минимум качества не укладывается (${(lowSize / 1024).round()} КБ)',
          );
          continue;
        }
        var qLo = minQuality + 1;
        var qHi = maxQuality;
        var currentBestFile = lowFile;
        var currentBestSize = lowSize;
        var currentBestQuality = minQuality;
        while (qLo <= qHi) {
          cancel?.throwIfCancelled();
          if (attempts >= 28) break;
          final mid = (qLo + qHi) ~/ 2;
          final midFile = await attempt(mid, dpi);
          final midSize = await midFile.length();
          onProgress?.call(
            (attempts / 30).clamp(0.05, 0.92),
            'DPI $dpi, качество $mid: ${(midSize / 1024).round()} КБ',
          );
          if (midSize <= targetBytes) {
            currentBestFile = midFile;
            currentBestSize = midSize;
            currentBestQuality = mid;
            qLo = mid + 1;
          } else {
            qHi = mid - 1;
          }
        }
        if (currentBestSize > bestSize) {
          bestFile = currentBestFile;
          bestSize = currentBestSize;
          bestQuality = currentBestQuality;
          bestDpi = dpi;
        }
        found = true;
        if (bestSize >= (targetBytes * 0.95).floor()) break;
        break;
      }
      if (!found || bestFile == null) {
        throw EngineException(
          'Не удалось сжать PDF до ${(targetBytes / 1024).round()} КБ '
          '(даже минимальное качество и DPI превышают лимит).',
        );
      }
      await _prepareTarget(target);
      await bestFile.copy(target.path);
      final finalSize = await target.length();
      onProgress?.call(1.0, 'Готово');
      return PdfCompressOutcome(
        file: target,
        originalBytes: originalBytes,
        outputBytes: finalSize,
        attempts: attempts,
        quality: bestQuality,
        dpi: bestDpi,
        withinTarget:
            finalSize <= targetBytes &&
            finalSize >= (targetBytes * 0.95).floor(),
      );
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  /* ------------------------------------------------------------- redaction */

  @override
  Future<File> redact(
    File source,
    File target,
    List<PdfRedactionRegion> regions, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (regions.isEmpty) {
      return sanitizeMetadata(
        source,
        target,
        password: password,
        cancel: cancel,
      );
    }
    final geometries = await pageGeometries(
      source,
      password: password,
      cancel: cancel,
    );
    final byPage = <int, List<PdfRedactionRegion>>{};
    for (final raw in regions) {
      final region = raw.normalized();
      if (region.pageIndex < 0 || region.pageIndex >= geometries.length) {
        throw EngineException(
          'Страница редакции вне диапазона PDF: ${region.pageIndex + 1}.',
        );
      }
      if (region.right - region.left < 0.0005 ||
          region.bottom - region.top < 0.0005) {
        continue;
      }
      byPage
          .putIfAbsent(region.pageIndex, () => <PdfRedactionRegion>[])
          .add(region);
    }
    if (byPage.isEmpty) {
      return sanitizeMetadata(
        source,
        target,
        password: password,
        cancel: cancel,
      );
    }
    final work = await _makeWorkDir(target, 'redact');
    try {
      // Зашифрованный исходник сначала расшифровываем во временный файл.
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final workingGeometries = await pageGeometries(
        workingSource,
        cancel: cancel,
      );
      final pageRects = List<List<List<double>>?>.filled(
        geometries.length,
        null,
      );
      var regionCount = 0;
      for (final region in byPage.values.expand((list) => list)) {
        final geometry = workingGeometries[region.pageIndex];
        final rect = <double>[
          region.left * geometry.width,
          region.top * geometry.height,
          region.right * geometry.width,
          region.bottom * geometry.height,
        ];
        if (rect[2] - rect[0] < 1 || rect[3] - rect[1] < 1) continue;
        (pageRects[region.pageIndex] ??= <List<double>>[]).add(rect);
        regionCount++;
      }
      if (regionCount == 0) {
        return await sanitizeMetadata(workingSource, target, cancel: cancel);
      }
      onProgress?.call(0.15, 'Подготовка редакции');
      final redactedTemp = File(p.join(work.path, 'redacted.pdf'));
      final script =
          '''
var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});
var pageRects = ${jsonEncode(pageRects)};
for (var p = 0; p < pageRects.length; p++) {
  var rects = pageRects[p];
  if (!rects || rects.length === 0) continue;
  var page = doc.loadPage(p);
  for (var i = 0; i < rects.length; i++) {
    var annot = page.createAnnotation("Redact");
    annot.setRect(rects[i]);
  }
  page.applyRedactions(true);
}
doc.save(${jsonEncode(_jsPath(redactedTemp))}, "garbage=deduplicate,compress=yes");
''';
      cancel?.throwIfCancelled();
      await _runJs(work, 'redact.js', script, cancel: cancel);
      if (!await redactedTemp.exists() || await redactedTemp.length() == 0) {
        throw const EngineException('Не удалось применить редакцию PDF.');
      }
      onProgress?.call(0.8, 'Очистка метаданных');
      await sanitizeMetadata(redactedTemp, target, cancel: cancel);
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException('Не удалось собрать PDF после редакции.');
      }
      onProgress?.call(1.0, 'Готово');
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  /// Аргументы qpdf для удаления всех вложений (qpdf не принимает `*` при их отсутствии).
  Future<List<String>> _attachmentRemoveArgs(
    File file,
    String? password,
    CancellationToken? cancel,
  ) async {
    final res = await runner.run(
      ProcessRequest(
        executable: _qpdf,
        arguments: <String>[
          '--json',
          '--json-key=attachments',
          if (password != null && password.isNotEmpty) '--password=$password',
          file.path,
        ],
        timeout: const Duration(seconds: 60),
      ),
      cancel: cancel,
    );
    if (res.exitCode != 0 && res.exitCode != 3) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(res.stdout);
      if (decoded is Map) {
        final attachments = decoded['attachments'];
        if (attachments is Map) {
          return attachments.keys
              .map((key) => '--remove-attachment=$key')
              .toList(growable: false);
        }
      }
    } on FormatException catch (error) {
      AppLogger.debug('pdf', 'Не удалось разобрать список вложений: $error');
    }
    return const <String>[];
  }

  Future<bool> _isEncrypted(File file, CancellationToken? cancel) async {
    final res = await runner.run(
      ProcessRequest(
        executable: _qpdf,
        arguments: <String>['--is-encrypted', file.path],
        timeout: const Duration(seconds: 30),
      ),
      cancel: cancel,
    );
    return res.exitCode == 0;
  }

  /* ------------------------------------------------- JS / geometry helpers */

  Future<String> _runJs(
    Directory workDir,
    String name,
    String script, {
    CancellationToken? cancel,
  }) async {
    final file = File(p.join(workDir.path, name));
    await file.writeAsString(script, encoding: utf8, flush: true);
    final res = await _run(
      _mutool,
      <String>['run', file.path],
      cancel: cancel,
      timeoutOverride: const Duration(minutes: 4),
      maxOutputBytes: 32 * 1024 * 1024,
    );
    return res.stdout;
  }

  String _jsPath(File file) => file.absolute.path.replaceAll('\\', '/');

  String _jsNumber(double value) {
    if (value == value.roundToDouble()) return '${value.round()}';
    return value.toStringAsFixed(4);
  }

  Future<File> _decryptIfNeeded(
    File source,
    Directory workDir,
    String? password,
    CancellationToken? cancel,
  ) async {
    if (!await _isEncrypted(source, cancel)) return source;
    final decrypted = File(p.join(workDir.path, 'source_decrypted.pdf'));
    await decrypt(source, decrypted, password: password, cancel: cancel);
    return decrypted;
  }

  List<double> _effectiveBox(PdfPageGeometry geometry) {
    List<double>? media = geometry.mediaBox;
    if (media == null) {
      final swap = geometry.rotation == 90 || geometry.rotation == 270;
      final rawW = swap ? geometry.height : geometry.width;
      final rawH = swap ? geometry.width : geometry.height;
      media = <double>[0, 0, rawW, rawH];
    }
    final crop = geometry.cropBox;
    if (crop == null) return media;
    return <double>[
      max(min(crop[0], crop[2]), min(media[0], media[2])),
      max(min(crop[1], crop[3]), min(media[1], media[3])),
      min(max(crop[0], crop[2]), max(media[0], media[2])),
      min(max(crop[1], crop[3]), max(media[1], media[3])),
    ];
  }

  /// Переводит нормализованный прямоугольник в системе отображаемой страницы
  /// (0..1, начало — левый верхний угол) в координаты PDF user space.
  List<double> _displayRectToPdfRect(
    PdfPageGeometry geometry,
    int rotation,
    List<double> rect,
  ) {
    final box = _effectiveBox(geometry);
    final x0 = box[0];
    final y0 = box[1];
    final width = box[2] - box[0];
    final height = box[3] - box[1];
    final rot = ((rotation % 360) + 360) % 360;
    double bx(double dx, double dy) {
      switch (rot) {
        case 0:
          return dx;
        case 90:
          return dy;
        case 180:
          return 1 - dx;
        case 270:
          return 1 - dy;
        default:
          throw EngineException(
            'Неподдерживаемый угол поворота страницы: $rotation',
          );
      }
    }

    double by(double dx, double dy) {
      switch (rot) {
        case 0:
          return 1 - dy;
        case 90:
          return dx;
        case 180:
          return dy;
        case 270:
          return 1 - dx;
        default:
          throw EngineException(
            'Неподдерживаемый угол поворота страницы: $rotation',
          );
      }
    }

    final xs = <double>[];
    final ys = <double>[];
    for (final dx in <double>[rect[0], rect[2]]) {
      for (final dy in <double>[rect[1], rect[3]]) {
        xs.add(x0 + bx(dx, dy) * width);
        ys.add(y0 + by(dx, dy) * height);
      }
    }
    final minX = xs.reduce(min).clamp(box[0], box[2]).toDouble();
    final maxX = xs.reduce(max).clamp(box[0], box[2]).toDouble();
    final minY = ys.reduce(min).clamp(box[1], box[3]).toDouble();
    final maxY = ys.reduce(max).clamp(box[1], box[3]).toDouble();
    return <double>[minX, minY, maxX, maxY];
  }

  List<double> _rotateNormalizedRect(List<double> rect, int clockwiseDegrees) {
    final rot = ((clockwiseDegrees % 360) + 360) % 360;
    if (rot == 0) return List<double>.of(rect);
    final xs = <double>[];
    final ys = <double>[];
    for (final x in <double>[rect[0], rect[2]]) {
      for (final y in <double>[rect[1], rect[3]]) {
        switch (rot) {
          case 90:
            xs.add(1 - y);
            ys.add(x);
          case 180:
            xs.add(1 - x);
            ys.add(1 - y);
          case 270:
            xs.add(y);
            ys.add(1 - x);
        }
      }
    }
    return <double>[
      xs.reduce(min).clamp(0, 1).toDouble(),
      ys.reduce(min).clamp(0, 1).toDouble(),
      xs.reduce(max).clamp(0, 1).toDouble(),
      ys.reduce(max).clamp(0, 1).toDouble(),
    ];
  }

  List<double> _intersectRect(List<double> a, List<double> b) {
    final x0 = max(a[0], b[0]);
    final y0 = max(a[1], b[1]);
    final x1 = min(a[2], b[2]);
    final y1 = min(a[3], b[3]);
    if (x1 <= x0 || y1 <= y0) {
      throw const EngineException(
        'Область обрезки/редакции выходит за пределы страницы.',
      );
    }
    return <double>[x0, y0, x1, y1];
  }

  /// Автообрезка полей: находит ограничивающий прямоугольник контента на
  /// рендере 72 DPI (отличия от цвета углов) и возвращает его в долях 0..1.
  Future<List<double>> _autoTrimBBox(
    File source,
    int pageIndex,
    Directory workDir,
    String? password,
    CancellationToken? cancel,
  ) async {
    final png = File(p.join(workDir.path, 'autotrim_$pageIndex.png'));
    await renderPage(
      source,
      pageIndex,
      png,
      dpi: 72,
      password: password,
      cancel: cancel,
    );
    final image = img.decodePng(await png.readAsBytes());
    if (image == null || image.width < 4 || image.height < 4) {
      return const <double>[0, 0, 1, 1];
    }
    final corners = <img.Pixel>[
      image.getPixel(0, 0),
      image.getPixel(image.width - 1, 0),
      image.getPixel(0, image.height - 1),
      image.getPixel(image.width - 1, image.height - 1),
    ];
    final bgR = corners.map((c) => c.r.toDouble()).reduce((a, b) => a + b) / 4;
    final bgG = corners.map((c) => c.g.toDouble()).reduce((a, b) => a + b) / 4;
    final bgB = corners.map((c) => c.b.toDouble()).reduce((a, b) => a + b) / 4;
    var minX = image.width;
    var minY = image.height;
    var maxX = -1;
    var maxY = -1;
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final pixel = image.getPixel(x, y);
        final diff =
            (pixel.r - bgR).abs() +
            (pixel.g - bgG).abs() +
            (pixel.b - bgB).abs();
        if (diff > 42) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < minX || maxY < minY) {
      return const <double>[0, 0, 1, 1];
    }
    const padding = 6.0;
    final x0 = max(0.0, minX - padding) / image.width;
    final y0 = max(0.0, minY - padding) / image.height;
    final x1 = min(image.width.toDouble(), maxX + 1 + padding) / image.width;
    final y1 = min(image.height.toDouble(), maxY + 1 + padding) / image.height;
    if (x1 - x0 < 0.02 || y1 - y0 < 0.02) {
      return const <double>[0, 0, 1, 1];
    }
    return <double>[x0, y0, x1, y1];
  }

  String _jsWrapFunction() => r'''
function appendContents(buf, c) {
  if (!c) return;
  if (c.isArray()) {
    for (var i = 0; i < c.length; i++) appendContents(buf, c.get(i));
  } else {
    buf.writeBuffer(c.readStream());
    buf.write("\n");
  }
}
function wrapPage(doc, o, box, rot, tw, th) {
  var x0 = box[0], y0 = box[1], x1 = box[2], y1 = box[3];
  var W = x1 - x0, H = y1 - y0;
  if (W <= 0 || H <= 0) throw new Error("Bad crop box");
  var swap = (rot === 90 || rot === 270);
  var dw = swap ? H : W, dh = swap ? W : H;
  var s = Math.min(tw / dw, th / dh);
  var tx = (tw - dw * s) / 2, ty = (th - dh * s) / 2;
  var a, b, c, d, e, f;
  if (rot === 0) { a = s; b = 0; c = 0; d = s; e = tx - s * x0; f = th - ty - s * y1; }
  else if (rot === 90) { a = 0; b = -s; c = s; d = 0; e = tx - s * y0; f = th - ty + s * x0; }
  else if (rot === 180) { a = -s; b = 0; c = 0; d = -s; e = tx + s * x1; f = th - ty + s * y0; }
  else { a = 0; b = s; c = -s; d = 0; e = tx + s * y1; f = th - ty - s * x1; }
  var buf = new Buffer("q " + [a, b, c, d, e, f].join(" ") + " cm " + [x0, y0, W, H].join(" ") + " re W n\n");
  appendContents(buf, o.get("Contents"));
  buf.write("\nQ\n");
  o.put("Contents", doc.addStream(buf));
  o.put("MediaBox", [0, 0, tw, th]);
  o.delete("CropBox");
  o.delete("Rotate");
  o.delete("BleedBox");
  o.delete("TrimBox");
  o.delete("ArtBox");
}
''';

  /* ------------------------------------ page plan / forms / PDF-A (Stage 3) */

  @override
  Future<File> applyPagePlan(
    File source,
    File target,
    List<PdfPagePlanItem> plan, {
    String? password,
    CancellationToken? cancel,
    void Function(double fraction, String stage)? onProgress,
  }) async {
    await _requireFile(source, 'PDF-файл');
    if (plan.isEmpty) {
      throw const EngineException('План страниц пуст.');
    }
    final work = await _makeWorkDir(target, 'pageplan');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final geometries = await pageGeometries(workingSource, cancel: cancel);
      final ops = <Map<String, Object?>>[];
      final sourceIndices = <int>[];
      final blankCounts = <String, int>{};
      final blankSpecs =
          <String, ({double width, double height, PdfBackgroundStyle bg})>{};
      final autoTrimCache = <int, List<double>>{};
      for (final item in plan) {
        if (item.isBlank) {
          final width = item.blankSize.width;
          final height = item.blankSize.height;
          if (width <= 0 || height <= 0) {
            throw const EngineException('Некорректный размер пустой страницы.');
          }
          final key =
              '${_jsNumber(width)}x${_jsNumber(height)}:${item.background.name}';
          blankCounts[key] = (blankCounts[key] ?? 0) + 1;
          blankSpecs[key] = (width: width, height: height, bg: item.background);
          continue;
        }
        final srcIndex = item.sourcePage!;
        if (srcIndex < 0 || srcIndex >= geometries.length) {
          throw EngineException(
            'Страница ${srcIndex + 1} вне диапазона PDF (${geometries.length} стр.).',
          );
        }
        final rawExtra = item.rotation % 360;
        if (rawExtra % 90 != 0) {
          throw const EngineException(
            'Поворот страницы должен быть кратен 90°.',
          );
        }
        final extraRot = (rawExtra + 360) % 360;
        final geometry = geometries[srcIndex];
        final finalRot = (geometry.rotation + extraRot) % 360;
        final swapExtra = extraRot == 90 || extraRot == 270;
        final finalW = swapExtra ? geometry.height : geometry.width;
        final finalH = swapExtra ? geometry.width : geometry.height;
        var cropDisplay = const <double>[0, 0, 1, 1];
        if (item.autoTrim) {
          final bbox = autoTrimCache[srcIndex] ??= await _autoTrimBBox(
            workingSource,
            srcIndex,
            work,
            null,
            cancel,
          );
          cropDisplay = _intersectRect(
            cropDisplay,
            _rotateNormalizedRect(bbox, extraRot),
          );
        }
        final margins = item.crop;
        if (margins != null) {
          if (margins.left < 0 ||
              margins.top < 0 ||
              margins.right < 0 ||
              margins.bottom < 0) {
            throw const EngineException(
              'Поля обрезки не могут быть отрицательными.',
            );
          }
          final rect = <double>[
            (margins.left / finalW).clamp(0.0, 1.0).toDouble(),
            (margins.top / finalH).clamp(0.0, 1.0).toDouble(),
            (1 - margins.right / finalW).clamp(0.0, 1.0).toDouble(),
            (1 - margins.bottom / finalH).clamp(0.0, 1.0).toDouble(),
          ];
          cropDisplay = _intersectRect(cropDisplay, rect);
        }
        final cropped =
            cropDisplay[0] > 1e-6 ||
            cropDisplay[1] > 1e-6 ||
            cropDisplay[2] < 1 - 1e-6 ||
            cropDisplay[3] < 1 - 1e-6;
        final sourceBox = _effectiveBox(geometry);
        List<double>? cropPdf;
        if (cropped) {
          cropPdf = _displayRectToPdfRect(geometry, finalRot, cropDisplay);
          if (cropPdf[2] - cropPdf[0] < 2 || cropPdf[3] - cropPdf[1] < 2) {
            throw const EngineException(
              'Обрезка оставляет слишком маленькую область страницы.',
            );
          }
        }
        final effectiveBox = cropPdf == null
            ? sourceBox
            : _intersectRect(sourceBox, cropPdf);
        final op = <String, Object?>{'page': ops.length, 'rot': finalRot};
        final normalize = item.normalize;
        if (normalize != null) {
          if (normalize.width <= 0 || normalize.height <= 0) {
            throw const EngineException(
              'Некорректный целевой формат нормализации.',
            );
          }
          op['norm'] = <double>[normalize.width, normalize.height];
          op['box'] = effectiveBox;
        } else if (cropPdf != null) {
          op['crop'] = cropPdf;
        }
        ops.add(op);
        sourceIndices.add(srcIndex);
      }

      onProgress?.call(0.15, 'Подготовка страниц');
      File? transformed;
      if (ops.isNotEmpty) {
        final transformedFile = File(
          p.join(work.path, 'transformed_source.pdf'),
        );
        // Копируем каждую страницу в новый документ через graftPage:
        // rearrangePages переиспользует один объект страницы для дубликатов,
        // из-за чего индивидуальные CropBox/поворот/нормализация перезаписывают
        // друг друга (и qpdf ругается на повтор kid в дереве страниц).
        final script = StringBuffer()
          ..writeln(
            'var srcDoc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});',
          )
          ..writeln('var doc = new PDFDocument();')
          ..writeln('var sourcePages = [${sourceIndices.join(',')}];')
          ..writeln(
            'for (var i = 0; i < sourcePages.length; i++) { '
            'doc.graftPage(-1, srcDoc, sourcePages[i]); }',
          )
          ..writeln('var ops = [${ops.map(jsonEncode).join(',')}];')
          ..writeln(_jsWrapFunction())
          ..writeln('''
for (var i = 0; i < ops.length; i++) {
  var op = ops[i];
  var pg = doc.loadPage(op.page);
  var obj = pg.getObject();
  if (op.norm) {
    wrapPage(doc, obj, op.box, op.rot, op.norm[0], op.norm[1]);
  } else {
    obj.put("Rotate", op.rot);
    if (op.crop) obj.put("CropBox", op.crop);
  }
}
doc.save(${jsonEncode(_jsPath(transformedFile))}, "garbage=deduplicate,compress=yes");
''');
        cancel?.throwIfCancelled();
        await _runJs(work, 'apply_plan.js', script.toString(), cancel: cancel);
        if (!await transformedFile.exists() ||
            await transformedFile.length() == 0) {
          throw const EngineException('Не удалось применить план страниц PDF.');
        }
        transformed = transformedFile;
      }

      onProgress?.call(0.75, 'Сборка документа');
      final blankTemplates = <String, File>{};
      for (final entry in blankSpecs.entries) {
        final spec = entry.value;
        final bytes = await PdfOverlayBuilder.blankPdf(
          pageSize: PdfSize(spec.width, spec.height),
          count: blankCounts[entry.key]!,
          background: spec.bg.name,
        );
        final template = File(
          p.join(
            work.path,
            'blank_${entry.key.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_')}.pdf',
          ),
        );
        await template.writeAsBytes(bytes, flush: true);
        blankTemplates[entry.key] = template;
      }
      final blankCursor = <String, int>{};
      final args = <String>['--empty', '--pages'];
      var sourceCursor = 0;
      var planIndex = 0;
      while (planIndex < plan.length) {
        final item = plan[planIndex];
        if (item.isBlank) {
          final key =
              '${_jsNumber(item.blankSize.width)}x${_jsNumber(item.blankSize.height)}:${item.background.name}';
          final next = (blankCursor[key] ?? 0) + 1;
          blankCursor[key] = next;
          args.addAll(<String>[blankTemplates[key]!.path, '$next']);
          planIndex++;
        } else {
          final start = sourceCursor + 1;
          var end = start;
          planIndex++;
          sourceCursor++;
          while (planIndex < plan.length && !plan[planIndex].isBlank) {
            end++;
            sourceCursor++;
            planIndex++;
          }
          args.addAll(<String>[
            transformed!.path,
            start == end ? '$start' : '$start-$end',
          ]);
        }
      }
      args.addAll(<String>['--', target.path]);
      await _prepareTarget(target);
      await _run(
        _qpdf,
        args,
        cancel: cancel,
        allowedExitCodes: const <int>[0, 3],
      );
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException('Не удалось собрать PDF по плану страниц.');
      }
      onProgress?.call(1.0, 'Готово');
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  @override
  Future<File> convertToPdfA(
    File source,
    File target, {
    String conformance = '2b',
    File? iccProfile,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final conf = conformance.trim().toLowerCase();
    if (!RegExp(r'^[123][bu]$').hasMatch(conf)) {
      throw EngineException(
        'Некорректный профиль PDF/A: «$conformance» (ожидается 1b/2b/2u/3b).',
      );
    }
    if (iccProfile == null || !await iccProfile.exists()) {
      throw const EngineException(
        'Для экспорта PDF/A не найден ICC-профиль sRGB (assets/icc/sRGB2014.icc).',
      );
    }
    final work = await _makeWorkDir(target, 'pdfa');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      await _ensureFontsEmbedded(workingSource, cancel);
      final iccBytes = await iccProfile.readAsBytes();
      final part = conf[0];
      final xmp =
          '<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>'
          '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
          '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
          '<rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">'
          '<pdfaid:part>$part</pdfaid:part>'
          '<pdfaid:conformance>${conf[1]}</pdfaid:conformance>'
          '</rdf:Description></rdf:RDF></x:xmpmeta>'
          '<?xpacket end="w"?>';
      final writes = StringBuffer();
      for (final byte in iccBytes) {
        writes.writeln('iccBuf.writeByte(${byte & 0xFF});');
      }
      final out = File(p.join(work.path, 'pdfa.pdf'));
      final script =
          '''
var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});
var iccBuf = new Buffer(null);
$writes
var iccDict = doc.newDictionary();
var icc = doc.addStream(iccBuf, iccDict);
icc.put("N", 3);
var oi = doc.newDictionary();
oi.put("Type", doc.newName("OutputIntent"));
oi.put("S", doc.newName("GTS_PDFA1"));
oi.put("OutputConditionIdentifier", doc.newString("sRGB IEC61966-2.1"));
oi.put("Info", doc.newString("sRGB2014"));
oi.put("RegistryName", doc.newString("http://www.color.org"));
oi.put("DestOutputProfile", icc);
var intents = doc.newArray();
intents.push(oi);
var root = doc.getTrailer().get("Root");
root.put("OutputIntents", intents);
var metaBuf = new Buffer(${jsonEncode(xmp)});
var metaDict = doc.newDictionary();
var meta = doc.addStream(metaBuf, metaDict);
meta.put("Type", doc.newName("Metadata"));
meta.put("Subtype", doc.newName("XML"));
root.put("Metadata", meta);
doc.save(${jsonEncode(_jsPath(out))}, "garbage=deduplicate,compress=yes");
''';
      cancel?.throwIfCancelled();
      await _runJs(work, 'make_pdfa.js', script, cancel: cancel);
      if (!await out.exists() || await out.length() == 0) {
        throw const EngineException('Не удалось сформировать PDF/A.');
      }
      await _prepareTarget(target);
      await out.copy(target.path);
      return target;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  Future<List<String>> _findNonEmbeddedFonts(
    File file, {
    String? password,
    CancellationToken? cancel,
  }) async {
    final res = await _run(
      _mutool,
      <String>[
        'info',
        if (password != null && password.isNotEmpty) ...<String>[
          '-p',
          password,
        ],
        file.path,
      ],
      cancel: cancel,
      timeoutOverride: const Duration(seconds: 60),
    );
    final fontPattern = RegExp(
      r'\b(?:Type1|TrueType|Type0|CIDFont|Type1C|Type3)\b[^\r\n"]*"([^"]+)"',
    );
    final seen = <String>{};
    final result = <String>[];
    for (final match in fontPattern.allMatches(res.stdout)) {
      final name = match.group(1)?.trim() ?? '';
      if (name.isNotEmpty && !name.contains('+') && seen.add(name)) {
        result.add(name);
      }
    }
    return result;
  }

  @override
  Future<List<String>> nonEmbeddedFonts(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    cancel?.throwIfCancelled();
    return _findNonEmbeddedFonts(source, password: password, cancel: cancel);
  }

  Future<void> _ensureFontsEmbedded(
    File file,
    CancellationToken? cancel,
  ) async {
    final nonEmbedded = await _findNonEmbeddedFonts(file, cancel: cancel);
    if (nonEmbedded.isNotEmpty) {
      throw EngineException(
        'PDF/A: шрифт «${nonEmbedded.first}» не встроен в документ — экспорт '
        'PDF/A требует внедрённых шрифтов (пересоберите PDF из исходного '
        'документа).',
      );
    }
  }

  /// Читает поля AcroForm. Для radio-групп список допустимых значений
  /// (`options`) собирается из on-state имён в `/AP /N` всех виджетов группы
  /// (MuPDF `getOptions()` для radio обычно пуст).
  @override
  Future<List<PdfFormField>> formFields(
    File source, {
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final work = await _makeWorkDir(source, 'formfields');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final script =
          '''
var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});
var out = [];
function widgetOptions(w) {
  var opts = w.getOptions();
  if (opts && opts.length > 0) return opts;
  if (w.getFieldType() === "radiobutton") {
    var o = w.getObject();
    var ap = o ? o.get("AP") : null;
    if (ap && ap.resolve) ap = ap.resolve();
    var n = ap ? ap.get("N") : null;
    if (n && n.forEach) {
      var arr = [];
      n.forEach(function(v, k) {
        if (k && k !== "Off" && arr.indexOf(k) < 0) arr.push(k);
      });
      if (arr.length > 0) return arr;
    }
  }
  return [];
}
for (var i = 0; i < doc.countPages(); i++) {
  var page = doc.loadPage(i);
  var ws = page.getWidgets();
  for (var j = 0; j < ws.length; j++) {
    var w = ws[j];
    out.push({
      page: i,
      name: w.getName(),
      type: w.getFieldType(),
      value: w.getValue(),
      rect: w.getRect(),
      readonly: w.isReadOnly(),
      options: widgetOptions(w),
      flags: w.getFieldFlags()
    });
  }
}
print(JSON.stringify(out));
''';
      final stdout = await _runJs(
        work,
        'form_fields.js',
        script,
        cancel: cancel,
      );
      final decoded = jsonDecode(stdout.trim());
      if (decoded is! List) return const <PdfFormField>[];
      final grouped = <String, List<PdfFormField>>{};
      for (final raw in decoded) {
        if (raw is! Map) continue;
        final name = (raw['name'] ?? '').toString();
        if (name.isEmpty) continue;
        final jsType = (raw['type'] ?? '').toString().toLowerCase();
        final type = switch (jsType) {
          'text' => 'text',
          'checkbox' => 'checkbox',
          'combobox' || 'listbox' || 'choice' => 'choice',
          'radiobutton' || 'radio' => 'radio',
          'signature' => 'signature',
          'pushbutton' || 'button' => 'button',
          _ => jsType,
        };
        final rectRaw = raw['rect'];
        List<double>? rect;
        if (rectRaw is List && rectRaw.length >= 4) {
          final values = rectRaw
              .take(4)
              .map((e) => (e as num?)?.toDouble() ?? 0)
              .toList();
          rect = <double>[
            min(values[0], values[2]),
            min(values[1], values[3]),
            max(values[0], values[2]),
            max(values[1], values[3]),
          ];
        }
        final optionsRaw = raw['options'];
        final options = optionsRaw is List
            ? optionsRaw.map((e) => '$e').toList(growable: false)
            : const <String>[];
        grouped
            .putIfAbsent(name, () => <PdfFormField>[])
            .add(
              PdfFormField(
                name: name,
                type: type,
                value: raw['value']?.toString(),
                pageIndex: (raw['page'] as num?)?.toInt(),
                rect: rect,
                options: options,
                readOnly: raw['readonly'] == true,
              ),
            );
      }
      final fields = <PdfFormField>[];
      for (final entry in grouped.entries) {
        final items = entry.value;
        final first = items.first;
        if (items.length == 1) {
          fields.add(first);
          continue;
        }
        final mergedOptions = <String>[];
        for (final item in items) {
          for (final option in item.options) {
            if (!mergedOptions.contains(option)) mergedOptions.add(option);
          }
        }
        var value = first.value;
        if (value == null || value.isEmpty || value == 'Off') {
          for (final item in items) {
            final candidate = item.value;
            if (candidate != null &&
                candidate.isNotEmpty &&
                candidate != 'Off') {
              value = candidate;
              break;
            }
          }
        }
        fields.add(
          PdfFormField(
            name: first.name,
            type: first.type,
            value: value,
            pageIndex: first.pageIndex,
            rect: first.rect,
            options: List<String>.unmodifiable(mergedOptions),
            readOnly: items.any((item) => item.readOnly),
          ),
        );
      }
      fields.sort((a, b) {
        final byPage = (a.pageIndex ?? 0).compareTo(b.pageIndex ?? 0);
        if (byPage != 0) return byPage;
        final ay = a.rect?.isEmpty ?? true ? 0.0 : a.rect![1];
        final by = b.rect?.isEmpty ?? true ? 0.0 : b.rect![1];
        return ay.compareTo(by);
      });
      return fields;
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  @override
  Future<File> fillForm(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    final result = await _fillFormInternal(
      source,
      target,
      values,
      flatten: flatten,
      password: password,
      cancel: cancel,
    );
    return result.file;
  }

  @override
  Future<PdfFormFillResult> fillFormWithReport(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) => _fillFormInternal(
    source,
    target,
    values,
    flatten: flatten,
    password: password,
    cancel: cancel,
  );

  /// Заполняет AcroForm и возвращает отчёт по полям.
  ///
  /// Radio-группы: в MuPDF JS у `Widget` нет корректного setValue для
  /// `/FT /Btn` (setTextValue/setChoiceValue/toggle переписывают `/V` строкой
  /// и ломают внешний вид), поэтому выбор выполняется через низкоуровневые
  /// объекты виджета: on-state берётся из `/AP /N`, выставляются `/AS` у
  /// виджетов и `/V` (имя) у поля; при недопустимом значении поле попадает
  /// в unfilledFields/radioFields и не считается заполненным.
  Future<PdfFormFillResult> _fillFormInternal(
    File source,
    File target,
    Map<String, String> values, {
    bool flatten = true,
    String? password,
    CancellationToken? cancel,
  }) async {
    await _requireFile(source, 'PDF-файл');
    final work = await _makeWorkDir(target, 'fillform');
    try {
      final workingSource = await _decryptIfNeeded(
        source,
        work,
        password,
        cancel,
      );
      final filled = File(p.join(work.path, 'filled.pdf'));
      final valuesJson = jsonEncode(values);
      final script =
          '''
var doc = new PDFDocument(${jsonEncode(_jsPath(workingSource))});
var values = $valuesJson;
var filled = [];
var unfilled = [];
var reasons = {};
var radioUnfilled = [];
function markFilled(name) {
  if (filled.indexOf(name) < 0) filled.push(name);
}
function markUnfilled(name, reason) {
  if (filled.indexOf(name) >= 0) return;
  if (unfilled.indexOf(name) < 0) unfilled.push(name);
  reasons[name] = reason;
}
function trimStr(s) {
  var start = 0;
  var end = s.length;
  while (start < end && s.charCodeAt(start) <= 32) start++;
  while (end > start && s.charCodeAt(end - 1) <= 32) end--;
  return s.substring(start, end);
}
var groups = {};
var requested = [];
for (var k in values) {
  if (!Object.prototype.hasOwnProperty.call(values, k)) continue;
  requested.push(k);
  groups[k] = { type: null, widgets: [] };
}
for (var i = 0; i < doc.countPages(); i++) {
  var ws = doc.loadPage(i).getWidgets();
  for (var j = 0; j < ws.length; j++) {
    var w = ws[j];
    var name = w.getName();
    if (!groups[name]) continue;
    groups[name].widgets.push(w);
    if (groups[name].type === null) groups[name].type = w.getFieldType();
  }
}
function radioOnStates(w) {
  var res = [];
  var o = w.getObject();
  if (!o) return res;
  var ap = o.get("AP");
  if (ap && ap.resolve) ap = ap.resolve();
  var n = ap ? ap.get("N") : null;
  if (n && n.forEach) {
    n.forEach(function(v, k) {
      if (k && k !== "Off" && res.indexOf(k) < 0) res.push(k);
    });
  }
  return res;
}
for (var r = 0; r < requested.length; r++) {
  var name = requested[r];
  var g = groups[name];
  if (!g || g.widgets.length === 0) { markUnfilled(name, "missing"); continue; }
  var readonly = false;
  for (var wi = 0; wi < g.widgets.length; wi++) {
    if (g.widgets[wi].isReadOnly()) readonly = true;
  }
  if (readonly) { markUnfilled(name, "readonly"); continue; }
  var t = g.type;
  var val = String(values[name]);
  if (t === "text") {
    for (var wi = 0; wi < g.widgets.length; wi++) g.widgets[wi].setTextValue(val);
    markFilled(name);
  } else if (t === "checkbox") {
    var low = val.toLowerCase();
    var want = (low === "true" || low === "1" || low === "on" || low === "yes" || low === "да" || low === "/yes" || low === "x");
    for (var wi = 0; wi < g.widgets.length; wi++) {
      var w = g.widgets[wi];
      var cur = w.getValue();
      var on = !(cur === "Off" || cur === "/Off" || cur === "No" || cur === "" || cur === null || cur === undefined);
      if (on !== want) w.toggle();
    }
    markFilled(name);
  } else if (t === "combobox" || t === "listbox") {
    if (val !== "") {
      for (var wi = 0; wi < g.widgets.length; wi++) g.widgets[wi].setChoiceValue(val);
      markFilled(name);
    } else {
      markUnfilled(name, "empty");
    }
  } else if (t === "radiobutton") {
    var desired = trimStr(val);
    if (desired.charAt(0) === "/") desired = desired.substring(1);
    var desiredLower = desired.toLowerCase();
    var chosen = null;
    var chosenState = null;
    if (desired !== "") {
      for (var wi = 0; wi < g.widgets.length && chosen === null; wi++) {
        var states = radioOnStates(g.widgets[wi]);
        for (var si = 0; si < states.length; si++) {
          if (states[si].toLowerCase() === desiredLower) {
            chosen = g.widgets[wi];
            chosenState = states[si];
            break;
          }
        }
      }
    }
    if (chosen === null) {
      markUnfilled(name, "radio");
      if (radioUnfilled.indexOf(name) < 0) radioUnfilled.push(name);
      continue;
    }
    for (var wi = 0; wi < g.widgets.length; wi++) {
      var w = g.widgets[wi];
      var o = w.getObject();
      o.put("AS", doc.newName(w === chosen ? chosenState : "Off"));
    }
    var chosenObj = chosen.getObject();
    var parentObj = chosenObj.get("Parent");
    if (parentObj && parentObj.resolve) parentObj = parentObj.resolve();
    if (!parentObj) parentObj = chosenObj;
    parentObj.put("V", doc.newName(chosenState));
    markFilled(name);
  } else if (t === "signature" || t === "pushbutton" || t === "button") {
    markUnfilled(name, "unsupported");
  } else {
    markUnfilled(name, "unsupported");
  }
}
doc.save(${jsonEncode(_jsPath(filled))}, "garbage=deduplicate,compress=yes,appearance=all");
print("RESULT:" + JSON.stringify({filled: filled, unfilled: unfilled, radio: radioUnfilled, reasons: reasons}));
''';
      final stdout = await _runJs(work, 'fill_form.js', script, cancel: cancel);
      Map<String, Object?>? report;
      for (final line in stdout.split(RegExp(r'\r?\n'))) {
        if (!line.startsWith('RESULT:')) continue;
        final decoded = jsonDecode(line.substring('RESULT:'.length));
        if (decoded is Map) {
          report = <String, Object?>{
            for (final entry in decoded.entries) '${entry.key}': entry.value,
          };
        }
      }
      if (report == null) {
        throw const EngineException(
          'Не удалось получить отчёт о заполнении полей PDF-формы.',
        );
      }
      List<String> toStringList(Object? raw) {
        if (raw is! List) return const <String>[];
        return raw
            .map((item) => '$item'.trim())
            .where((item) => item.isNotEmpty)
            .toList(growable: false);
      }

      final filledFields = toStringList(report['filled']);
      final unfilledFields = toStringList(report['unfilled']);
      final radioFields = toStringList(report['radio']);
      if (!await filled.exists() || await filled.length() == 0) {
        throw const EngineException('Не удалось заполнить PDF-форму.');
      }
      await _prepareTarget(target);
      if (flatten) {
        await _run(
          _qpdf,
          <String>['--flatten-annotations=all', filled.path, target.path],
          cancel: cancel,
          allowedExitCodes: const <int>[0, 3],
        );
      } else {
        await filled.copy(target.path);
      }
      if (!await target.exists() || await target.length() == 0) {
        throw const EngineException(
          'Не удалось сохранить заполненную PDF-форму.',
        );
      }
      return PdfFormFillResult(
        file: target,
        filledFields: List<String>.unmodifiable(filledFields),
        unfilledFields: List<String>.unmodifiable(unfilledFields),
        radioFields: List<String>.unmodifiable(radioFields),
      );
    } finally {
      await _deleteDirQuietly(work);
    }
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    throw EngineException(
      'Операция «${request.operation}» не поддерживается типизированным PDF-движком.',
    );
  }

  @override
  Future<void> dispose() async {}
}
