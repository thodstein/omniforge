import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/archive/archive_engine.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/engines/media/media_engine.dart';
import 'package:omniforge/engines/office/office_models.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/engines/speech/whisper_engine.dart';
import 'package:path/path.dart' as p;

import '../support/fake_image_engine.dart';

/// Виды заданий Этапа 5, для которых тестовая очередь регистрирует обработчик.
const List<String> stage5JobKinds = <String>[
  'convert.file',
  'text.encoding',
  'media.extractAudio',
  'media.trim',
  'media.normalize',
  'media.compress',
  'media.frames',
  'media.cover',
  'speech.transcribe',
  'spreadsheet.diff',
  'spreadsheet.merge',
  'spreadsheet.mailMerge',
  'archive.create',
  'archive.extract',
];

/// Записанное в очередь задание (вид и входные параметры).
class Stage5EnqueuedJob {
  const Stage5EnqueuedJob(this.kind, this.input);

  final String kind;
  final Map<String, Object?> input;
}

/// Тестовая очередь: записывает `kind`/`input` при постановке и сразу
/// завершает задания без файловых операций.
class Stage5JobQueue extends JobQueueService {
  Stage5JobQueue({required super.database, required super.tempFileManager}) {
    for (final kind in stage5JobKinds) {
      registerHandler(kind, (context) async => const JobOutcome());
    }
  }

  final List<Stage5EnqueuedJob> enqueued = <Stage5EnqueuedJob>[];

  @override
  Future<String> enqueue(JobRequest request) async {
    final id = await super.enqueue(request);
    enqueued.add(
      Stage5EnqueuedJob(
        request.kind,
        Map<String, Object?>.unmodifiable(request.input),
      ),
    );
    return id;
  }
}

/// Тестовый sidecar-конвертер документов (LibreOffice/Pandoc/DjVuLibre).
class FakeDocumentConvertEngine implements DocumentConvertEngine {
  FakeDocumentConvertEngine({
    required this.id,
    required this.displayName,
    this.installed = true,
    this.unsupportedTargets = const <String>{},
    this.supportedTargets = const <String>{},
  });

  @override
  final String id;

  @override
  final String displayName;

  bool installed;
  final Set<String> unsupportedTargets;
  final Set<String> supportedTargets;

  @override
  EngineKind get kind => EngineKind.office;

  @override
  bool get isInstalled => installed;

  @override
  List<String> get supportedInputExtensions => const <String>[];

  @override
  List<String> get supportedTargetFormats =>
      supportedTargets.toList(growable: false);

  @override
  bool supportsTarget(String targetFormat) {
    final normalized = normalizeOfficeFormat(targetFormat);
    if (unsupportedTargets.contains(normalized)) return false;
    if (supportedTargets.isNotEmpty) {
      return supportedTargets.contains(normalized);
    }
    return true;
  }

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test-1.0',
    path: 'memory',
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
    throw EngineException(
      'Тестовый конвертер «$id» не выполняет файловые операции.',
    );
  }

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) async {
    return const EngineResult(exitCode: 0);
  }

  @override
  Future<void> dispose() async {}
}

/// Тестовый медиа-движок FFmpeg.
class FakeMediaEngine implements MediaEngine {
  FakeMediaEngine({this.installed = true});

  bool installed;

  @override
  String get id => 'ffmpeg';

  @override
  String get displayName => 'Тестовый FFmpeg';

  @override
  EngineKind get kind => EngineKind.media;

  @override
  bool get isInstalled => installed;

  Future<T> _fail<T>() async {
    throw const EngineException(
      'Тестовый медиа-движок не выполняет операции с файлами.',
    );
  }

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test-1.0',
    path: 'memory',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<MediaProbe> probeMedia(File file, {CancellationToken? cancel}) =>
      _fail<MediaProbe>();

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
  }) => _fail<File>();

  @override
  Future<File> extractAudio(
    File source,
    File target, {
    String? codec,
    int? bitrateKbps,
    bool copy = false,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) => _fail<File>();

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
  }) => _fail<File>();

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
  }) => _fail<File>();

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
  }) => _fail<MediaCompressResult>();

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
  }) => _fail<List<File>>();

  @override
  Future<File> extractCover(
    File source,
    File target, {
    CancellationToken? cancel,
  }) => _fail<File>();

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) => _fail<EngineResult>();

  @override
  Future<void> dispose() async {}
}

/// Тестовый архивный движок 7-Zip.
class FakeArchiveEngine implements ArchiveEngine {
  FakeArchiveEngine({this.installed = true, this.listResult, this.listError});

  bool installed;
  ArchiveListResult? listResult;
  Object? listError;
  final List<Map<String, Object?>> listCalls = <Map<String, Object?>>[];

  @override
  String get id => '7zip';

  @override
  String get displayName => 'Тестовый 7-Zip';

  @override
  EngineKind get kind => EngineKind.archive;

  @override
  bool get isInstalled => installed;

  Future<T> _fail<T>() async {
    throw const ArchiveException(
      'Тестовый архивный движок не выполняет операции с файлами.',
    );
  }

  @override
  Future<EngineHealth> probe() async => EngineHealth(
    engineId: id,
    available: installed,
    version: 'test-1.0',
    path: 'memory',
    message: installed ? 'готов' : 'не установлен',
  );

  @override
  Future<ArchiveListResult> listArchive(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    listCalls.add(<String, Object?>{
      'path': archive.path,
      'password': password,
    });
    final error = listError;
    if (error != null) throw error;
    return listResult ??
        ArchiveListResult(
          entries: const <ArchiveEntryInfo>[],
          formatType: 'zip',
        );
  }

  @override
  Future<List<ArchiveEntryInfo>> list(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) async {
    final result = await listArchive(
      archive,
      password: password,
      cancel: cancel,
    );
    return result.entries;
  }

  @override
  Future<ArchiveCreateResult> create(
    List<FileSystemEntity> inputs,
    File archive, {
    ArchiveCreateOptions options = const ArchiveCreateOptions(),
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) => _fail<ArchiveCreateResult>();

  @override
  Future<List<String>> extract(
    File archive,
    Directory outputDir, {
    List<String>? entries,
    String? password,
    bool overwrite = true,
    CancellationToken? cancel,
    void Function(double fraction, String? stage)? onProgress,
  }) => _fail<List<String>>();

  @override
  Future<bool> test(
    File archive, {
    String? password,
    CancellationToken? cancel,
  }) => _fail<bool>();

  @override
  Future<EngineResult> execute(
    EngineRequest request, {
    required CancellationToken cancel,
    void Function(EngineProgress progress)? onProgress,
  }) => _fail<EngineResult>();

  @override
  Future<void> dispose() async {}
}

/// Тестовый Whisper: доступность переключается без проверки файлов и модели.
class FakeWhisperEngine extends WhisperEngine {
  FakeWhisperEngine({
    required Directory enginesDir,
    required Directory modelsDir,
    this.installed = true,
  }) : super(
         paths: SidecarPaths(enginesDir: enginesDir, modelsDir: modelsDir),
       );

  bool installed;

  @override
  bool get isInstalled => installed;
}

/// Общая обвязка widget-тестов Этапа 5: временный sandbox, in-memory Drift,
/// подменённые движки и записывающая очередь заданий.
class Stage5Harness {
  Stage5Harness._({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.libreOffice,
    required this.pandoc,
    required this.djvu,
    required this.media,
    required this.image,
    required this.archive,
    required this.whisper,
    required this.queue,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final FakeDocumentConvertEngine libreOffice;
  final FakeDocumentConvertEngine pandoc;
  final FakeDocumentConvertEngine djvu;
  final FakeMediaEngine media;
  final FakeImageEngine image;
  final FakeArchiveEngine archive;
  final FakeWhisperEngine whisper;
  final Stage5JobQueue queue;

  List<Stage5EnqueuedJob> get enqueued => queue.enqueued;

  static Future<Stage5Harness> create({
    bool libreOfficeInstalled = true,
    bool pandocInstalled = true,
    bool djvuInstalled = true,
    bool mediaInstalled = true,
    bool archiveInstalled = true,
    bool whisperInstalled = true,
    ArchiveListResult? listResult,
    Object? listError,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_stage5_ui_',
    );
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = Stage5JobQueue(database: db, tempFileManager: tempManager);
    return Stage5Harness._(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      libreOffice: FakeDocumentConvertEngine(
        id: 'libreoffice',
        displayName: 'LibreOffice',
        installed: libreOfficeInstalled,
      ),
      pandoc: FakeDocumentConvertEngine(
        id: 'pandoc',
        displayName: 'Pandoc',
        installed: pandocInstalled,
      ),
      djvu: FakeDocumentConvertEngine(
        id: 'djvulibre',
        displayName: 'DjVuLibre',
        installed: djvuInstalled,
      ),
      media: FakeMediaEngine(installed: mediaInstalled),
      image: FakeImageEngine(installed: mediaInstalled),
      archive: FakeArchiveEngine(
        installed: archiveInstalled,
        listResult: listResult,
        listError: listError,
      ),
      whisper: FakeWhisperEngine(
        enginesDir: Directory(p.join(sandbox.path, 'engines')),
        modelsDir: Directory(p.join(sandbox.path, 'models')),
        installed: whisperInstalled,
      ),
      queue: queue,
    );
  }

  Future<File> writeFile(String name, {String contents = 'data'}) async {
    final file = File(p.join(sandbox.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsString(contents, flush: true);
    return file;
  }

  Future<Directory> createFolder(String name) async {
    final directory = Directory(p.join(sandbox.path, name));
    await directory.create(recursive: true);
    return directory;
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        libreOfficeEngineProvider.overrideWithValue(libreOffice),
        pandocEngineProvider.overrideWithValue(pandoc),
        djvuEngineProvider.overrideWithValue(djvu),
        mediaEngineProvider.overrideWithValue(media),
        imageEngineProvider.overrideWithValue(image),
        archiveEngineProvider.overrideWithValue(archive),
        whisperEngineProvider.overrideWithValue(whisper),
        jobQueueProvider.overrideWith((ref) async => queue),
      ],
      child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    // Даём SnackBar-таймерам и Drift завершить отложенные задачи.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 300 && queue.isBusy; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump(const Duration(milliseconds: 2));
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pump(const Duration(milliseconds: 30));
    queue.dispose();
    await tester.runAsync(() async {
      await db.close();
    });
    await tester.pump(const Duration(milliseconds: 10));
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  }
}

void stage5SetSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> stage5PumpAsync(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 12));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
}

Future<void> stage5WaitForText(
  WidgetTester tester,
  String text, {
  int attempts = 250,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (find.textContaining(text).evaluate().isNotEmpty) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail('Текст «$text» не появился');
}

Future<void> stage5WaitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 250,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail(reason);
}

Future<void> stage5Tap(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 60,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
  });
  await tester.pump();
}

Finder stage5Field(String label) {
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );
}

Finder stage5Dropdown(String label) {
  return find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField &&
        widget.decoration.labelText == label,
  );
}

Future<void> stage5WaitForEnqueued(
  WidgetTester tester,
  Stage5Harness harness,
  int count,
) async {
  await stage5WaitFor(
    tester,
    () => harness.enqueued.length == count,
    reason: 'Ожидалось заданий в очереди: $count',
  );
  await stage5WaitFor(
    tester,
    () => find.text('Постановка в очередь…').evaluate().isEmpty,
    reason: 'Постановка в очередь не завершилась',
  );
  await stage5PumpAsync(tester, rounds: 2);
}

Future<void> stage5DismissSnackBar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<void> stage5EnterText(
  WidgetTester tester,
  String label,
  String text,
) async {
  final field = stage5Field(label);
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pump();
}

Future<void> stage5TapText(WidgetTester tester, String text) async {
  final finder = find.text(text);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Future<void> stage5SelectDropdown(
  WidgetTester tester,
  String label,
  String optionText,
) async {
  final dropdown = stage5Dropdown(label);
  await tester.ensureVisible(dropdown);
  await tester.pump();
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  final option = find.text(optionText).last;
  if (find.text(optionText).evaluate().isEmpty) {
    fail(
      'Опция «$optionText» не найдена. Тексты: '
      '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).where((t) => t != null).toList()}',
    );
  }
  await tester.ensureVisible(option);
  await tester.pump();
  await tester.tap(option);
  await tester.pumpAndSettle();
}

FilledButton stage5FilledButton(WidgetTester tester, String label) {
  return tester.widget<FilledButton>(
    find.ancestor(of: find.text(label), matching: find.byType(FilledButton)),
  );
}
