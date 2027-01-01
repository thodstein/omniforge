import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/app.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/core/content/donor_content.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/app_paths.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/dashboard/dashboard_screen.dart';
import 'package:omniforge/features/dashboard/import_queue_controller.dart';
import 'package:omniforge/features/jobs/jobs_screen.dart';
import 'package:omniforge/features/tools/tools_home_screen.dart';
import 'package:path/path.dart' as p;

const String _testKey =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

class _FakeBiometrics implements BiometricAuthenticator {
  const _FakeBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
}

class _Harness {
  _Harness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.queue,
    required this.presets,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final JobQueueService queue;
  final List<FileConverterPreset> presets;

  static Future<_Harness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_redesign_',
    );
    final db = AppDatabase.memory(keyHex: _testKey);
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(database: db, tempFileManager: tempManager);
    queue.registerHandler('convert.file', (context) async {
      return const JobOutcome(bytesIn: 4, bytesOut: 2);
    });
    final xmlByPath = <String, String>{
      for (final path in FileConverterPresetCatalog.assetPaths)
        path: File(path).readAsStringSync(),
    };
    final presets = FileConverterPresetCatalog.parseAll(xmlByPath);
    return _Harness(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      queue: queue,
      presets: presets,
    );
  }

  AppPaths get paths => AppPaths.create(
    dataDir: Directory(p.join(sandbox.path, 'data')),
    systemTempDir: Directory(p.join(sandbox.path, 'tmp')),
  );

  Widget app(
    Widget child, {
    Future<List<FileConverterPreset>> Function()? presetsLoader,
  }) {
    final engineDir = Directory(p.join(sandbox.path, 'engines'));
    final modelDir = Directory(p.join(sandbox.path, 'models'));
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engineDir, modelsDir: modelDir),
        ),
        fileConverterPresetsProvider.overrideWith(
          (ref) async =>
              presetsLoader != null ? await presetsLoader() : presets,
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: <LocalizationsDelegate<dynamic>>[
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        home: Scaffold(body: child),
      ),
    );
  }

  /// Полное приложение OmniForge для проверки адаптивного каркаса.
  Widget fullApp() {
    final engineDir = Directory(p.join(sandbox.path, 'engines'));
    final modelDir = Directory(p.join(sandbox.path, 'models'));
    final keyStore = InMemoryKeyStore();
    return ProviderScope(
      overrides: [
        appPathsProvider.overrideWithValue(paths),
        keyStoreProvider.overrideWithValue(keyStore),
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        currentVersionProvider.overrideWithValue(
          const AppVersion(0, 1, 0, build: 1),
        ),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engineDir, modelsDir: modelDir),
        ),
        authServiceProvider.overrideWith(
          (ref) => AuthService(
            keyStore: keyStore,
            biometrics: const _FakeBiometrics(),
          ),
        ),
        httpClientProvider.overrideWithValue(
          MockClient((request) async => http.Response('offline', 503)),
        ),
      ],
      child: const OmniForgeApp(),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (find.byType(ScaffoldMessenger).evaluate().isNotEmpty) {
      for (final state in tester.stateList<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger),
      )) {
        if (state.mounted) state.removeCurrentSnackBar();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    for (var i = 0; i < 200 && queue.isBusy; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump(const Duration(milliseconds: 2));
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 20));
    queue.dispose();
    var closed = false;
    unawaited(
      db.close().then(
        (_) {
          closed = true;
        },
        onError: (Object error, StackTrace stackTrace) {
          closed = true;
        },
      ),
    );
    for (var i = 0; i < 100 && !closed; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 3));
      });
      await tester.pump(const Duration(milliseconds: 5));
    }
    await tester.runAsync(() async {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
      await Future<void>.delayed(const Duration(milliseconds: 8));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
  fail(reason);
}

Future<void> _removeSnackBars(WidgetTester tester) async {
  for (final state in tester.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    if (state.mounted) state.removeCurrentSnackBar();
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _addQueuePaths(WidgetTester tester, List<String> paths) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(Scaffold).first),
  );
  await tester.runAsync(
    () => container.read(importQueueProvider.notifier).addPaths(paths),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Рабочая область: компактный заголовок, пресеты, недавние, подборки, советы, форматы и палитра',
    (tester) async {
      _setSurface(tester, const Size(1000, 1700));
      final h = (await tester.runAsync(_Harness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.pumpWidget(h.app(const DashboardScreen()));
      await tester.pumpAndSettle();
      const ru = AppLocalizations(AppLocalizations.russian);

      expect(
        find.byKey(const ValueKey<String>('dashboard-hero')),
        findsOneWidget,
      );
      expect(find.text('Рабочая область'), findsOneWidget);
      expect(find.text('Добавить файлы'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('dashboard-choose-folder')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dashboard-open-formats')),
        findsOneWidget,
      );
      expect(find.text('Перетащите файлы или папки сюда'), findsOneWidget);
      expect(find.text('MP4 24 кадра/с'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('dashboard-drop-area')),
        findsOneWidget,
      );
      final applyMp4 = find.byKey(
        const ValueKey<String>('dashboard-preset-apply-to-mp4-24fps'),
      );
      expect(applyMp4, findsOneWidget);
      // Пустая очередь: кнопка применения пресета недоступна.
      expect(tester.widget<FilledButton>(applyMp4).onPressed, isNull);

      // С PDF без подходящих файлов пресет MP4 остаётся недоступен и не
      // создаёт заданий.
      final pdf = File(p.join(h.sandbox.path, 'doc.pdf'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await _addQueuePaths(tester, <String>[pdf.path]);
      expect(find.text('doc.pdf'), findsOneWidget);
      await tester.ensureVisible(applyMp4);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(applyMp4).onPressed, isNull);
      final emptyJobs = await tester.runAsync(h.db.recentJobs);
      expect(emptyJobs, isEmpty);
      // Добавление в очередь сохраняет файл в недавних.
      final recorded = await tester.runAsync(h.db.recentFiles);
      expect(recorded!.map((file) => file.path), contains(pdf.path));
      await _removeSnackBars(tester);

      // С подходящим файлом кнопка показывает количество и ставит convert.file
      // с параметрами из XML.
      final clip = File(p.join(h.sandbox.path, 'clip.mp4'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      await _addQueuePaths(tester, <String>[clip.path]);
      expect(find.text('clip.mp4'), findsOneWidget);
      await tester.ensureVisible(applyMp4);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(applyMp4).onPressed, isNotNull);
      expect(
        find.text(
          ru.tr(
            'dashboard.presets.applyCount',
            params: <String, String>{'count': '1'},
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(applyMp4);
      await tester.pump();
      var jobs = const <Job>[];
      for (var i = 0; i < 300; i++) {
        final loaded = await tester.runAsync(h.db.recentJobs);
        if (loaded != null && loaded.isNotEmpty) {
          jobs = loaded;
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
      expect(jobs, hasLength(1));
      final job = jobs.single;
      expect(job.kind, 'convert.file');
      final input = jsonDecode(job.inputJson) as Map<String, dynamic>;
      expect(input['source'], clip.path);
      expect(input['targetFormat'], 'mp4');
      expect(input['frameRate'], 24);
      expect(input['crf'], 21);
      expect(input['audioBitrateKbps'], 155);
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(SnackBar), findsOneWidget);
      await _removeSnackBars(tester);

      // Подборка открывает хаб с активным фильтром и позволяет его сбросить.
      final collection = find.byKey(
        const ValueKey<String>('dashboard-collection-pdf-suite'),
      );
      await tester.ensureVisible(collection);
      await tester.pumpAndSettle();
      await tester.tap(collection);
      await tester.pumpAndSettle();
      expect(find.byType(ToolsHomeScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('tools-collection-reset')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-pdf')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('tools-collection-reset')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('tool-card-images')),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.byType(ToolsHomeScreen))).pop();
      await tester.pumpAndSettle();

      // Совет переключается на следующий; атрибуция донора не показывается.
      final tipNext = find.byKey(const ValueKey<String>('dashboard-tip-next'));
      await tester.ensureVisible(tipNext);
      await tester.pumpAndSettle();
      expect(find.text(kDonorTips[0].bodyRu), findsOneWidget);
      expect(find.textContaining('Источник:'), findsNothing);
      await tester.tap(tipNext);
      await tester.pump();
      expect(find.text(kDonorTips[1].bodyRu), findsOneWidget);

      // Справочник форматов: поиск, фильтр семейства и пустое состояние.
      final formatsButton = find.byKey(
        const ValueKey<String>('dashboard-open-formats'),
      );
      await tester.ensureVisible(formatsButton);
      await tester.pumpAndSettle();
      await tester.tap(formatsButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        'svg',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-family-images')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsNothing,
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('format-catalog-search')),
        'zzz нет такого',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-catalog-reset')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('format-catalog-reset')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('format-family-documents')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('format-catalog-close')),
      );
      await tester.pumpAndSettle();

      // Кнопка палитры в компактном заголовке открывает командную палитру.
      final paletteButton = find.byKey(
        const ValueKey<String>('dashboard-open-palette'),
      );
      await tester.ensureVisible(paletteButton);
      await tester.pumpAndSettle();
      await tester.tap(paletteButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('command-palette-dialog')),
        findsNothing,
      );
    },
  );

  testWidgets('Пресеты: ошибка загрузки показывает повтор без падения', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1300));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.pumpWidget(
      h.app(
        const DashboardScreen(),
        presetsLoader: () async => throw StateError('нет ассета пресетов'),
      ),
    );
    await tester.pumpAndSettle();
    final retry = find.byKey(const ValueKey<String>('dashboard-presets-retry'));
    expect(retry, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('dashboard-presets-retry')),
      findsOneWidget,
    );
  });

  testWidgets('Задачи: изменение размера, папка результата и доля экономии', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1700));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final output = File(p.join(h.sandbox.path, 'result.pdf'))
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    await tester.runAsync(() async {
      await h.db.enqueueJob(
        id: 'job-done',
        kind: 'pdf.compress',
        inputJson: '["in.pdf"]',
      );
      await h.db.markJobRunning('job-done');
      await h.db.completeJob(
        'job-done',
        bytesIn: 2048,
        bytesOut: 1024,
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[output.path],
        }),
      );
    });
    await tester.pumpWidget(h.app(const JobsScreen()));
    await _waitFor(
      tester,
      () =>
          find.text('PDF: сжатие').evaluate().isNotEmpty &&
          find
              .byKey(const ValueKey<String>('jobs-stat-savings'))
              .evaluate()
              .isNotEmpty,
      reason: 'Задание или статистика не загрузились',
    );
    await tester.pump();

    // Доля экономии в статистике: (2048 − 1024) / 2048 = 50.0%.
    final savingsTile = find.byKey(const ValueKey<String>('jobs-stat-savings'));
    expect(savingsTile, findsOneWidget);
    final savingsTexts = tester
        .widgetList<Text>(
          find.descendant(of: savingsTile, matching: find.byType(Text)),
        )
        .map((widget) => widget.data ?? '')
        .toList(growable: false);
    expect(savingsTexts.last, '50.0%');

    // В меню действий доступны детали, папка, копирование и LAN Drop.
    await tester.tap(
      find.byKey(const ValueKey<String>('job-actions-job-done')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('job-open-folder-job-done')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('job-copy-paths-job-done')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('job-lan-drop-job-done')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('job-details-job-done')),
    );
    await tester.pump();
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('job-size-change'))
          .evaluate()
          .isNotEmpty,
      reason: 'Лист деталей задания не открылся',
    );
    await tester.pumpAndSettle();
    final sizeChange = find.byKey(const ValueKey<String>('job-size-change'));
    expect(sizeChange, findsOneWidget);
    expect(find.text('−50%'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('job-open-folder-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('job-copy-paths-button')),
      findsOneWidget,
    );
    Navigator.of(
      tester.element(
        find.byKey(const ValueKey<String>('job-open-folder-button')),
      ),
    ).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('Адаптивный каркас: NavigationBar на 430 и rail на 1000/1200', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1000));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.pumpWidget(h.fullApp());
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('dashboard-hero')),
      findsOneWidget,
    );

    await tester.tap(find.text('Инструменты'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('tools-search-field')),
      findsOneWidget,
    );

    tester.view.physicalSize = const Size(1000, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('command-palette-button')),
      findsOneWidget,
    );

    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('OmniForge'), findsOneWidget);
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('command-palette-button')),
      findsOneWidget,
    );
  });

  testWidgets('Оболочка: индикатор активных заданий и пауза из палитры', (
    tester,
  ) async {
    _setSurface(tester, const Size(1200, 900));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.runAsync(() async {
      h.queue.pause();
      await h.queue.enqueue(
        const JobRequest(
          kind: 'convert.file',
          input: <String, Object?>{'source': 'in.pdf', 'targetFormat': 'txt'},
        ),
      );
    });
    expect(h.queue.pendingCount, 1);

    await tester.pumpWidget(h.fullApp());
    await tester.pumpAndSettle();

    // Инициализируем провайдер очереди (как после запуска задания) и
    // переходим на вкладку «Задачи» — оболочка лениво подключает индикатор.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold).first),
    );
    container.read(jobQueueProvider);
    await tester.runAsync(() => container.read(jobQueueProvider.future));
    await tester.pump();
    await tester.tap(find.text('Задачи').last);
    await tester.pumpAndSettle();
    final rail = find.byType(NavigationRail);
    expect(rail, findsOneWidget);
    expect(
      find.descendant(of: rail, matching: find.byType(Badge)),
      findsWidgets,
    );
    expect(find.descendant(of: rail, matching: find.text('1')), findsWidgets);

    // В палитре доступно действие паузы/возобновления очереди.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey<String>('command-palette-action-queue-toggle-pause'),
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // После отмены задания индикатор исчезает.
    final pending = h.queue.pendingJobIds.single;
    await tester.runAsync(() => h.queue.cancel(pending));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: rail, matching: find.byType(Badge)),
      findsNothing,
    );
  });
}
