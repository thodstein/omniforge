import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/config/profile_codec.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/watch/watch_folder_providers.dart';
import 'package:omniforge/features/settings/profile_section.dart';
import 'package:path/path.dart' as p;

class _FakeWatchFolderService extends WatchFolderService {
  _FakeWatchFolderService({required super.database, required super.queue});

  int reloadCount = 0;

  @override
  Future<void> reload() async {
    reloadCount++;
  }

  @override
  Future<void> start() async {}

  @override
  Future<void> dispose() async {}
}

class _ProfileHarness {
  _ProfileHarness({
    required this.sandbox,
    required this.db,
    required this.queue,
    required this.service,
  });

  final Directory sandbox;
  final AppDatabase db;
  final JobQueueService queue;
  final _FakeWatchFolderService service;

  static Future<_ProfileHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_profile_ui_',
    );
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(database: db, tempFileManager: tempManager);
    final service = _FakeWatchFolderService(database: db, queue: queue);
    return _ProfileHarness(
      sandbox: sandbox,
      db: db,
      queue: queue,
      service: service,
    );
  }

  Widget app(ProfileSection section) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        currentVersionProvider.overrideWithValue(
          const AppVersion(0, 1, 0, build: 14),
        ),
        watchFolderServiceProvider.overrideWith(
          (ref) => Future<WatchFolderService>.value(service),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: section,
          ),
        ),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    queue.dispose();
    await tester.runAsync(() async {
      await db.close();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 300,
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

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pump();
}

Future<void> _dismissSnackBar(WidgetTester tester) async {
  if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
    for (final state in tester.stateList<ScaffoldMessengerState>(
      find.byType(ScaffoldMessenger),
    )) {
      if (state.mounted) state.removeCurrentSnackBar();
    }
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets(
    'экспорт: файл .omniforge-config.json без секретов, результат и снекбар',
    (tester) async {
      final h = await tester.runAsync(_ProfileHarness.create);
      addTearDown(() => h!.dispose(tester));
      final harness = h!;
      await tester.runAsync(() async {
        await harness.db.setSetting('ui.themeMode', 'dark');
        await harness.db.setSetting('api.token', 'super-secret-value');
        await harness.db.setSetting('security.requirePinOnStart', 'true');
        await harness.db.upsertPipeline(
          PipelinesCompanion.insert(
            id: 'p1',
            name: 'OCR в PDF',
            graphJson: '{"nodes":[{"id":"in","type":"input","operation":"input.files"},{"id":"out","type":"output","operation":"output.save"}],"edges":[{"from":"in","to":"out"}]}',
            createdAt: DateTime.now().millisecondsSinceEpoch,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      });

      String? savedName;
      String? savedPath;
      List<int>? savedBytes;
      final section = ProfileSection(
        saveFile: (fileName, bytes) async {
          savedName = fileName;
          savedBytes = bytes;
          final file = File(p.join(harness.sandbox.path, fileName));
          await file.writeAsBytes(bytes, flush: true);
          savedPath = file.path;
          return file.path;
        },
      );
      await tester.pumpWidget(harness.app(section));
      await tester.pump();

      expect(find.text('Профиль и перенос'), findsOneWidget);
      expect(find.textContaining('.omniforge-config.json'), findsWidgets);

      await _tapAsync(
        tester,
        find.byKey(const ValueKey('profile-export-button')),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey('profile-export-result'))
            .evaluate()
            .isNotEmpty,
        reason: 'Результат экспорта не появился',
      );
      await tester.pump();

      expect(savedName, isNotNull);
      expect(savedName, endsWith('.omniforge-config.json'));
      expect(savedBytes, isNotNull);
      expect(savedPath, isNotNull);
      final decoded = jsonDecode(utf8.decode(savedBytes!)) as Map;
      expect(decoded['format'], 'omniforge-profile');
      expect(decoded['version'], 1);
      expect(decoded['app_version'], '0.1.0');
      final settings = (decoded['settings'] as Map).cast<String, Object?>();
      expect(settings['ui.themeMode'], 'dark');
      expect(settings.containsKey('api.token'), isFalse);
      expect(settings.containsKey('security.requirePinOnStart'), isFalse);
      final pipelines = decoded['pipelines'] as List;
      expect(pipelines, hasLength(1));
      expect((pipelines.single as Map)['name'], 'OCR в PDF');

      expect(
        find.byKey(const ValueKey('profile-export-result')),
        findsOneWidget,
      );
      expect(find.textContaining('Профиль сохранён:'), findsWidgets);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets(
    'импорт: подтверждение, запись в БД, перезагрузка горячих папок, предупреждения',
    (tester) async {
      final h = await tester.runAsync(_ProfileHarness.create);
      addTearDown(() => h!.dispose(tester));
      final harness = h!;

      // Готовим корректный профиль отдельной БД через ProfileCodec.
      final sourceDb = AppDatabase.memory();
      late String profilePath;
      await tester.runAsync(() async {
        final now = DateTime.now().millisecondsSinceEpoch;
        await sourceDb.setSetting('ui.themeMode', 'light');
        await sourceDb.upsertPipeline(
          PipelinesCompanion.insert(
            id: 'p-import',
            name: 'Импортированный пайплайн',
            graphJson: '{"nodes":[{"id":"in","type":"input","operation":"input.files"},{"id":"out","type":"output","operation":"output.save"}],"edges":[{"from":"in","to":"out"}]}',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await sourceDb.upsertWatchFolder(
          WatchFoldersCompanion.insert(
            id: 'wf-import',
            sourceDir: r'C:\incoming',
            pipelineId: 'p-import',
            destDir: r'C:\done',
            enabled: const Value<bool>(true),
          ),
        );
        final map = await ProfileCodec.exportProfile(
          sourceDb,
          appVersion: '0.1.0',
        );
        map['legacy_field'] = 'old';
        profilePath = p.join(
          harness.sandbox.path,
          'incoming.omniforge-config.json',
        );
        await File(profilePath)
            .writeAsString(const JsonEncoder.withIndent('  ').convert(map));
        await sourceDb.close();
      });

      await tester.pumpWidget(
        harness.app(ProfileSection(pickFile: () async => profilePath)),
      );
      await tester.pump();

      await _tapAsync(
        tester,
        find.byKey(const ValueKey('profile-import-button')),
      );
      await _waitFor(
        tester,
        () => find.text('Импортировать профиль?').evaluate().isNotEmpty,
        reason: 'Диалог подтверждения не появился',
      );
      await tester.pump();
      expect(
        find.textContaining('заменят существующие записи'),
        findsOneWidget,
      );

      // Отмена диалога ничего не меняет.
      await _tapAsync(tester, find.widgetWithText(TextButton, 'Отмена'));
      await tester.pump();
      expect(await harness.db.listPipelines(), isEmpty);
      expect(harness.service.reloadCount, 0);

      // Повторный запуск и подтверждение.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('profile-import-button')),
      );
      await _waitFor(
        tester,
        () => find.text('Импортировать профиль?').evaluate().isNotEmpty,
        reason: 'Диалог подтверждения не появился (повтор)',
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.widgetWithText(FilledButton, 'Импортировать'),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey('profile-import-result'))
            .evaluate()
            .isNotEmpty,
        reason: 'Результат импорта не появился',
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      final pipelines = await harness.db.listPipelines();
      expect(pipelines.map((item) => item.id), contains('p-import'));
      expect(await harness.db.getSetting('ui.themeMode'), 'light');
      final folders = await harness.db.listWatchFolders();
      expect(folders.map((item) => item.id), contains('wf-import'));
      expect(harness.service.reloadCount, 1);

      expect(find.textContaining('Профиль импортирован:'), findsWidgets);
      expect(find.text('Результат импорта'), findsOneWidget);
      expect(find.text('Предупреждения (1)'), findsOneWidget);
      expect(find.textContaining('legacy_field'), findsWidgets);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets(
    'транзакционный импорт: ошибка в watch_folders откатывает БД и показывает ошибку',
    (tester) async {
      final h = await tester.runAsync(_ProfileHarness.create);
      addTearDown(() => h!.dispose(tester));
      final harness = h!;
      late String profilePath;
      await tester.runAsync(() async {
        await harness.db.setSetting('ui.themeMode', 'light');
        profilePath = p.join(
          harness.sandbox.path,
          'rollback.omniforge-config.json',
        );
        await File(profilePath).writeAsString(
          jsonEncode(<String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'settings': <String, Object?>{'ui.themeMode': 'dark'},
            'pipelines': <Object?>[
              <String, Object?>{
                'id': 'p-rollback-ui',
                'name': 'Откат',
                'graph_json': '{"nodes":[{"id":"in","type":"input","operation":"input.files"},{"id":"out","type":"output","operation":"output.save"}],"edges":[{"from":"in","to":"out"}]}',
              },
            ],
            'watch_folders': 'oops',
          }),
        );
      });

      await tester.pumpWidget(
        harness.app(ProfileSection(pickFile: () async => profilePath)),
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('profile-import-button')),
      );
      await _waitFor(
        tester,
        () => find.text('Импортировать профиль?').evaluate().isNotEmpty,
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.widgetWithText(FilledButton, 'Импортировать'),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey('profile-error-text'))
            .evaluate()
            .isNotEmpty,
        reason: 'Ошибка импорта не показана',
      );
      await tester.pump();

      expect(
        find.textContaining('Не удалось импортировать профиль:'),
        findsWidgets,
      );
      expect(await harness.db.getSetting('ui.themeMode'), 'light');
      expect(await harness.db.listPipelines(), isEmpty);
      expect(harness.service.reloadCount, 0);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets(
    'ошибка импорта: некорректный JSON показывается в секции и снекбаре',
    (tester) async {
      final h = await tester.runAsync(_ProfileHarness.create);
      addTearDown(() => h!.dispose(tester));
      final harness = h!;
      late String badPath;
      await tester.runAsync(() async {
        badPath = p.join(harness.sandbox.path, 'broken.omniforge-config.json');
        await File(badPath).writeAsString('{not valid json');
      });

      await tester.pumpWidget(
        harness.app(ProfileSection(pickFile: () async => badPath)),
      );
      await tester.pump();

      await _tapAsync(
        tester,
        find.byKey(const ValueKey('profile-import-button')),
      );
      await _waitFor(
        tester,
        () => find.text('Импортировать профиль?').evaluate().isNotEmpty,
      );
      await tester.pump();
      await _tapAsync(
        tester,
        find.widgetWithText(FilledButton, 'Импортировать'),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey('profile-error-text'))
            .evaluate()
            .isNotEmpty,
        reason: 'Ошибка импорта не показана',
      );
      await tester.pump();

      expect(
        find.textContaining('Не удалось импортировать профиль:'),
        findsWidgets,
      );
      expect(find.textContaining('некорректный JSON'), findsWidgets);
      expect(await harness.db.listPipelines(), isEmpty);
      expect(harness.service.reloadCount, 0);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('ошибка экспорта: сбой сохранения показывается пользователю', (
    tester,
  ) async {
    final h = await tester.runAsync(_ProfileHarness.create);
    addTearDown(() => h!.dispose(tester));
    final harness = h!;
    await tester.pumpWidget(
      harness.app(
        ProfileSection(
          saveFile: (fileName, bytes) async {
            throw const FileSystemException('Диск недоступен');
          },
        ),
      ),
    );
    await tester.pump();

    await _tapAsync(
      tester,
      find.byKey(const ValueKey('profile-export-button')),
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey('profile-error-text'))
          .evaluate()
          .isNotEmpty,
      reason: 'Ошибка экспорта не показана',
    );
    await tester.pump();
    expect(
      find.textContaining('Не удалось экспортировать профиль:'),
      findsWidgets,
    );
    expect(find.textContaining('Диск недоступен'), findsWidgets);
    expect(find.byKey(const ValueKey('profile-export-result')), findsNothing);
    await _dismissSnackBar(tester);
  });
}
