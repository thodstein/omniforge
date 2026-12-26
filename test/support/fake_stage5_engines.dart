import 'dart:convert';
import 'dart:io';

import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/engines/archive/archive_engine.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/media/ffmpeg_arguments.dart';
import 'package:omniforge/engines/media/media_engine.dart';
import 'package:omniforge/engines/office/office_models.dart';
import 'package:omniforge/engines/speech/whisper_engine.dart';
import 'package:path/path.dart' as p;

/// Фейковый конвертер документов (LibreOffice/Pandoc/DjVuLibre) для тестов
/// обработчиков заданий Этапа 5: записывает маркер в целевой файл, не запускает
/// внешние процессы и фиксирует все вызовы.
class FakeDocumentConvertEngine implements DocumentConvertEngine {
  FakeDocumentConvertEngine({
    required this.id,
    this.installed = true,
    this.targetFormats = defaultTargets,
    this.failWith,
  });

  static const List<String> defaultTargets = <String>[
    'pdf',
    'docx',
    'doc',
    'odt',
    'ott',
    'rtf',
    'txt',
    'html',
    'fodt',
    'epub',
    'xlsx',
    'xls',
    'ods',
    'ots',
    'csv',
    'tsv',
    'pptx',
    'ppt',
    'odp',
  ];

  @override
  final String id;
  bool installed;
  List<String> targetFormats;
  Object? failWith;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  @override
  String get displayName => 'Тестовый конвертер $id';

  @override
  EngineKind get kind => EngineKind.office;

  @override
  bool get isInstalled => installed;

  @override
  List<String> get supportedInputExtensions => const <String>[
    'docx',
    'doc',
    'odt',
    'rtf',
    'txt',
    'html',
    'pptx',
    'xlsx',
    'djvu',
  ];

  @override
  List<String> get supportedTargetFormats => targetFormats;

  @override
  bool supportsTarget(String targetFormat) =>
      targetFormats.contains(normalizeOfficeFormat(targetFormat));

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<File> convert(
    File source,
    File target, {
    required String targetFormat,
    String? sourceFormat,
    String? inputFilter,
    String? outputFilter,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    calls.add(<String, Object?>{
      'source': source.path,
      'target': target.path,
      'targetFormat': targetFormat,
      'sourceFormat': sourceFormat,
      'inputFilter': inputFilter,
      'outputFilter': outputFilter,
    });
    cancel?.throwIfCancelled();
    if (failWith != null) throw failWith!;
    onProgress?.call(0.25, 'Конвертация');
    onProgress?.call(0.75, 'Запись результата');
    await target.parent.create(recursive: true);
    await target.writeAsBytes(
      utf8.encode('fake-convert:$id:$targetFormat:${p.basename(source.path)}'),
      flush: true,
    );
    cancel?.throwIfCancelled();
    return target;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) {
    throw const EngineException(
      'Тестовый конвертер документов не поддерживает execute.',
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Фейковый медиа-движок для тестов обработчиков заданий Этапа 5.
class FakeMediaEngine implements MediaEngine {
  FakeMediaEngine({
    this.installed = true,
    this.failure,
    this.compressActualBytes,
    this.compressAttempts = 2,
    this.framesEmpty = false,
  });

  bool installed;
  Object? failure;
  int? compressActualBytes;
  int compressAttempts;
  bool framesEmpty;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  void _record(String operation, Map<String, Object?> details) {
    calls.add(<String, Object?>{'operation': operation, ...details});
  }

  Future<File> _writeTarget(File target, String marker) async {
    await target.parent.create(recursive: true);
    await target.writeAsBytes(utf8.encode(marker), flush: true);
    return target;
  }

  @override
  String get id => 'fake_media';

  @override
  String get displayName => 'Тестовый медиа-движок';

  @override
  EngineKind get kind => EngineKind.media;

  @override
  bool get isInstalled => installed;

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<MediaProbe> probeMedia(File file, {CancellationToken? cancel}) async {
    _record('probeMedia', <String, Object?>{'source': file.path});
    cancel?.throwIfCancelled();
    return MediaProbe(
      formatName: 'mp4',
      duration: const Duration(seconds: 10),
      sizeBytes: await file.length(),
      streams: const <MediaStreamInfo>[
        MediaStreamInfo(
          index: 0,
          kind: MediaStreamKind.video,
          codecName: 'h264',
        ),
        MediaStreamInfo(
          index: 1,
          kind: MediaStreamKind.audio,
          codecName: 'aac',
        ),
      ],
    );
  }

  @override
  Future<File> convert(
    File source,
    File target, {
    String? videoCodec,
    String? audioCodec,
    int? crf,
    String? preset,
    int? audioBitrateKbps,
    int? width,
    int? height,
    bool copyVideo = false,
    bool copyAudio = false,
    Duration? start,
    Duration? duration,
    bool fastStart = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('convert', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'targetBasename': p.basename(target.path),
      'extension': spec.extension,
      'pseudoCodec': spec.pseudoCodec,
      'is3cx': spec.is3cx,
      'videoCodec': videoCodec,
      'audioCodec': audioCodec,
      'crf': crf,
      'preset': preset,
      'audioBitrateKbps': audioBitrateKbps,
      'width': width,
      'height': height,
      'copyVideo': copyVideo,
      'copyAudio': copyAudio,
      'startMs': start?.inMilliseconds,
      'durationMs': duration?.inMilliseconds,
      'fastStart': fastStart,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    onProgress?.call(0.5, 'Конвертация');
    await _writeTarget(target, 'fake-media:convert:${spec.extension}');
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> extractAudio(
    File source,
    File target, {
    String? codec,
    int? bitrateKbps,
    bool copy = false,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('extractAudio', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'targetBasename': p.basename(target.path),
      'extension': spec.extension,
      'codec': codec,
      'bitrateKbps': bitrateKbps,
      'copy': copy,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    onProgress?.call(0.5, 'Извлечение аудио');
    await _writeTarget(target, 'fake-media:extractAudio:${spec.extension}');
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> trim(
    File source,
    File target, {
    required Duration start,
    Duration? end,
    bool streamCopy = true,
    bool reencodeIfNeeded = true,
    String? videoCodec,
    String? audioCodec,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('trim', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'extension': spec.extension,
      'startMs': start.inMilliseconds,
      'endMs': end?.inMilliseconds,
      'streamCopy': streamCopy,
      'reencodeIfNeeded': reencodeIfNeeded,
      'videoCodec': videoCodec,
      'audioCodec': audioCodec,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    onProgress?.call(0.5, 'Обрезка');
    await _writeTarget(target, 'fake-media:trim:${spec.extension}');
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<File> normalizeLoudness(
    File source,
    File target, {
    double integratedLufs = -16.0,
    double truePeak = -1.5,
    double lra = 11.0,
    String? audioCodec,
    int? bitrateKbps,
    bool copyVideo = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('normalizeLoudness', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'extension': spec.extension,
      'integratedLufs': integratedLufs,
      'truePeak': truePeak,
      'lra': lra,
      'audioCodec': audioCodec,
      'bitrateKbps': bitrateKbps,
      'copyVideo': copyVideo,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    onProgress?.call(0.5, 'Нормализация');
    await _writeTarget(target, 'fake-media:normalize:${spec.extension}');
    onProgress?.call(1.0, 'Готово');
    return target;
  }

  @override
  Future<MediaCompressResult> compressToSize(
    File source,
    File target, {
    required int targetBytes,
    int? audioBitrateKbps = 96,
    bool twoPass = true,
    bool allowSinglePassFallback = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('compressToSize', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'extension': spec.extension,
      'targetBytes': targetBytes,
      'audioBitrateKbps': audioBitrateKbps,
      'twoPass': twoPass,
      'allowSinglePassFallback': allowSinglePassFallback,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    onProgress?.call(0.5, 'Сжатие');
    final written = await _writeTarget(
      target,
      'fake-media:compress:${spec.extension}',
    );
    final actualBytes = compressActualBytes ?? await written.length();
    onProgress?.call(1.0, 'Готово');
    return MediaCompressResult(
      file: target,
      targetBytes: targetBytes,
      actualBytes: actualBytes,
      videoBitrateKbps: spec.extension == 'mp3' ? null : 900,
      audioBitrateKbps: audioBitrateKbps,
      attempts: compressAttempts,
    );
  }

  @override
  Future<List<File>> extractFrames(
    File source,
    Directory outputDir, {
    int count = 4,
    Duration? start,
    Duration? end,
    int? width,
    String format = 'jpg',
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    final normalizedFormat = format.trim().toLowerCase();
    final effectiveFormat = normalizedFormat == 'jpeg'
        ? 'jpg'
        : normalizedFormat;
    _record('extractFrames', <String, Object?>{
      'source': source.path,
      'outputDir': outputDir.path,
      'count': count,
      'startMs': start?.inMilliseconds,
      'endMs': end?.inMilliseconds,
      'width': width,
      'format': format,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    await outputDir.create(recursive: true);
    if (framesEmpty) return const <File>[];
    final frames = <File>[];
    for (var i = 1; i <= count; i++) {
      final name = 'frame_${i.toString().padLeft(3, '0')}.$effectiveFormat';
      final file = File(p.join(outputDir.path, name));
      await file.writeAsBytes(utf8.encode('fake-frame-$i'), flush: true);
      frames.add(file);
      onProgress?.call(i / count, 'Кадр $i из $count');
    }
    return frames;
  }

  @override
  Future<File> extractCover(
    File source,
    File target, {
    CancellationToken? cancel,
  }) async {
    final spec = MediaTargetSpec.parse(target);
    _record('extractCover', <String, Object?>{
      'source': source.path,
      'target': target.path,
      'extension': spec.extension,
    });
    cancel?.throwIfCancelled();
    if (failure != null) throw failure!;
    await _writeTarget(target, 'fake-media:cover:${spec.extension}');
    return target;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) {
    throw const EngineException(
      'Тестовый медиа-движок не поддерживает execute.',
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Фейковый архивный движок для тестов обработчиков заданий Этапа 5.
class FakeArchiveEngine implements ArchiveEngine {
  FakeArchiveEngine({
    this.installed = true,
    this.volumeCount = 1,
    this.extractRelativePaths = const <String>[
      'docs/report.txt',
      'docs/nested/note.txt',
    ],
    this.extractWriteFiles = true,
    this.createError,
    this.extractError,
  });

  bool installed;
  int volumeCount;
  List<String> extractRelativePaths;
  bool extractWriteFiles;
  Object? createError;
  Object? extractError;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  void _record(String operation, Map<String, Object?> details) {
    calls.add(<String, Object?>{'operation': operation, ...details});
  }

  Future<File> _writeFile(File file, String content) async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(utf8.encode(content), flush: true);
    return file;
  }

  @override
  String get id => 'fake_archive';

  @override
  String get displayName => 'Тестовый архивный движок';

  @override
  EngineKind get kind => EngineKind.archive;

  @override
  bool get isInstalled => installed;

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<ArchiveListResult> listArchive(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('listArchive', <String, Object?>{'archive': archive.path});
    cancel?.throwIfCancelled();
    return const ArchiveListResult(entries: <ArchiveEntryInfo>[]);
  }

  @override
  Future<List<ArchiveEntryInfo>> list(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('list', <String, Object?>{'archive': archive.path});
    cancel?.throwIfCancelled();
    return const <ArchiveEntryInfo>[];
  }

  @override
  Future<ArchiveCreateResult> create(
    List<FileSystemEntity> inputs,
    File archive, {
    ArchiveCreateOptions options = const ArchiveCreateOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _record('create', <String, Object?>{
      'inputs': inputs.map((entity) => entity.path).toList(growable: false),
      'archive': archive.path,
      'format': options.format,
      'compressionLevel': options.compressionLevel,
      'password': options.password,
      'encryptHeaders': options.encryptHeaders,
      'splitVolumeBytes': options.splitVolumeBytes,
      'overwrite': options.overwrite,
    });
    cancel?.throwIfCancelled();
    if (createError != null) throw createError!;
    onProgress?.call(0.5, 'Создание архива');
    final files = <File>[];
    if (volumeCount <= 1) {
      files.add(
        await _writeFile(
          archive,
          'fake-archive:${options.format.cliType}:${inputs.length}',
        ),
      );
    } else {
      for (var i = 1; i <= volumeCount; i++) {
        final volume = File('${archive.path}.${i.toString().padLeft(3, '0')}');
        files.add(await _writeFile(volume, 'fake-volume:$i/$volumeCount'));
      }
    }
    onProgress?.call(1.0, 'Готово');
    return ArchiveCreateResult(
      files: files,
      format: options.format,
      volumeCount: files.length,
      encrypted: options.password != null,
      encryptHeaders: options.encryptHeaders,
    );
  }

  @override
  Future<List<String>> extract(
    File archive,
    Directory outputDir, {
    List<String>? entries,
    String? password,
    bool overwrite = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) async {
    _record('extract', <String, Object?>{
      'archive': archive.path,
      'outputDir': outputDir.path,
      'entries': entries,
      'password': password,
      'overwrite': overwrite,
    });
    cancel?.throwIfCancelled();
    if (extractError != null) throw extractError!;
    onProgress?.call(0.5, 'Распаковка');
    await outputDir.create(recursive: true);
    final paths = <String>[];
    for (final relative in extractRelativePaths) {
      final file = File(p.join(outputDir.path, relative));
      if (extractWriteFiles) {
        await _writeFile(file, 'fake-extracted:$relative');
      }
      paths.add(file.path);
    }
    onProgress?.call(1.0, 'Готово');
    return paths;
  }

  @override
  Future<bool> test(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    _record('test', <String, Object?>{'archive': archive.path});
    cancel?.throwIfCancelled();
    return true;
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) {
    throw const EngineException(
      'Тестовый архивный движок не поддерживает execute.',
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Фейковый движок Whisper: наследует [WhisperEngine], переопределяя
/// [isInstalled] и [transcribe], чтобы не запускать внешний процесс.
class FakeWhisperEngine extends WhisperEngine {
  FakeWhisperEngine({
    required super.paths,
    this.installed = true,
    this.result,
    this.transcribeError,
  });

  bool installed;
  WhisperResult? result;
  Object? transcribeError;
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  @override
  bool get isInstalled => installed;

  @override
  Future<WhisperResult> transcribe(
    File audio, {
    WhisperOptions options = const WhisperOptions(),
    Directory? workDir,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
    void Function(String stream, String line)? onLine,
  }) async {
    calls.add(<String, Object?>{
      'audio': audio.path,
      'language': options.language,
      'threads': options.threads,
      'translate': options.translate,
      'outputTxt': options.outputTxt,
      'outputSrt': options.outputSrt,
      'outputVtt': options.outputVtt,
      'workDir': workDir?.path,
    });
    cancel?.throwIfCancelled();
    if (transcribeError != null) throw transcribeError!;
    options.validate();
    onProgress?.call(0.4, 'Распознавание речи');
    final configured = result;
    if (configured != null) {
      onProgress?.call(1.0, 'Готово');
      return configured;
    }
    final base = workDir ?? audio.parent;
    await base.create(recursive: true);
    final stem = p.basenameWithoutExtension(audio.path);
    File? txtFile;
    File? srtFile;
    File? vttFile;
    if (options.outputTxt) {
      txtFile = File(p.join(base.path, '$stem.txt'));
      await txtFile.writeAsString('Тестовая расшифровка\n', flush: true);
    }
    if (options.outputSrt) {
      srtFile = File(p.join(base.path, '$stem.srt'));
      await srtFile.writeAsString(
        '1\n00:00:00,000 --> 00:00:02,000\nТестовая расшифровка\n',
        flush: true,
      );
    }
    if (options.outputVtt) {
      vttFile = File(p.join(base.path, '$stem.vtt'));
      await vttFile.writeAsString(
        'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nТестовая расшифровка\n',
        flush: true,
      );
    }
    onProgress?.call(1.0, 'Готово');
    return WhisperResult(
      text: 'Тестовая расшифровка',
      segments: const <WhisperSegment>[
        WhisperSegment(
          start: Duration.zero,
          end: Duration(seconds: 2),
          text: 'Тестовая расшифровка',
        ),
      ],
      txtFile: txtFile,
      srtFile: srtFile,
      vttFile: vttFile,
      language: options.normalizedLanguage == 'auto'
          ? 'ru'
          : options.normalizedLanguage,
      duration: const Duration(milliseconds: 1200),
    );
  }
}
