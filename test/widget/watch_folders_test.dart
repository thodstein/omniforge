import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/watch/watch_folder_providers.dart';
import 'package:omniforge/features/settings/watch_folders_section.dart';
import 'package:path/path.dart' as p;

class _FakeWatchFolderService extends WatchFolderService {
  _FakeWatchFolderService({required super.database, required super.queue});

  int reloadCount = 0;
  Object? reloadError;
  String? lastErrorOverride;
  List<WatchFolderStatus> statusesOverride = const <WatchFolderStatus>[];

  @override
  List<WatchFolderStatus> get statuses => statusesOverride;

  @override
  String? get lastError => lastErrorOverride;

  @override
  WatchFolderStatus? statusFor(String id) {
    for (final status in statusesOverride) {
      if (status.id == id) return status;
    }
    return null;
  }

  @override
  Future<void> reload() async {
    reloadCount++;
    final error = reloadError;
    if (error != null) throw error;
  }

  @override
  Future<void> start() async {}

  @override
  Future<void> dispose() async {}
}

class _WatchHarness {
  _WatchHarness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.queue,
    required this.service,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final JobQueueService queue;
  final _FakeWatchFolderService service;

  static Future<_WatchHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_watch_ui_',
    );
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue = JobQueueService(database: db, tempFileManager: tempManager);
    final service = _FakeWatchFolderService(database: db, queue: queue);
    return _WatchHarness(
      sandbox: sandbox,
      db: db,
      tempManager: tempManager,
      queue: queue,
      service: service,
    );
  }

  Widget app(
    Widget child, {
    Future<WatchFolderService> Function()? serviceBuilder,
  }) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        watchFolderServiceProvider.overrideWith(
          (ref) => serviceBuilder == null
              ? Future<WatchFolderService>.value(service)
              : serviceBuilder(),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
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

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 250,
}) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

Future<void> _tapAsync(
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

Finder _field(String label) {
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );
}

Finder _dropdown(String label) {
  return find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButtonFormField &&
        widget.decoration.labelText == label,
  );
}

Future<void> _enterText(WidgetTester tester, String label, String text) async {
  final field = _field(label);
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pump();
}

Future<void> _selectPipeline(WidgetTester tester, String optionText) async {
  final dropdown = _dropdown('Пайплайн');
  await tester.ensureVisible(dropdown);
  await tester.pump();
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  final option = find.text(optionText).last;
  await tester.ensureVisible(option);
  await tester.pump();
  await tester.tap(option);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Горячие папки: пустое состояние, добавление, статусы, переключение, правка и удаление',
    (tester) async {
      _setSurface(tester, const Size(900, 1800));
      final h = (await tester.runAsync(_WatchHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.runAsync(() async {
        await h.db.savePipeline(
          id: 'ocr-pdf',
          name: 'OCR в PDF',
          graphJson: '{"nodes":[],"edges":[]}',
        );
      });

      await tester.pumpWidget(h.app(const WatchFoldersSection()));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await _waitForText(tester, 'Правил пока нет');
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('debounce 1500 мс'), findsOneWidget);
      expect(find.text('Добавить правило'), findsNWidgets(2));

      // Добавление правила.
      await _tapAsync(tester, find.text('Добавить правило').first);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await _enterText(tester, 'Исходная папка', r'C:\incoming');
      await _enterText(tester, 'Папка результатов', r'C:\results');
      await _enterText(
        tester,
        'Фильтр расширений (через запятую или *)',
        'pdf, png',
      );
      await _enterText(tester, 'Стабилизация файла, мс (100–60000)', '1000');
      await _selectPipeline(tester, 'OCR в PDF');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _waitForText(tester, 'Правило горячей папки сохранено');
      await _waitFor(
        tester,
        () => find.text(r'C:\incoming → C:\results').evaluate().isNotEmpty,
        reason: 'Добавленное правило не отображается',
      );
      expect(h.service.reloadCount, 1);
      final rules = await tester.runAsync(() => h.db.listWatchFolders());
      expect(rules, hasLength(1));
      final rule = rules!.single;
      expect(rule.id, isNotEmpty);
      expect(rule.sourceDir, r'C:\incoming');
      expect(rule.destDir, r'C:\results');
      expect(rule.pipelineId, 'ocr-pdf');
      expect(rule.extensionFilter, 'pdf, png');
      expect(rule.settleMs, 1000);
      expect(rule.enabled, isTrue);
      expect(rule.lastEventAt, isNull);
      expect(find.textContaining('Пайплайн: OCR в PDF'), findsOneWidget);
      expect(find.textContaining('Фильтр: pdf, png'), findsOneWidget);
      expect(find.textContaining('debounce 1000 мс'), findsWidgets);
      await _dismissSnackBar(tester);

      // Переключение enabled (выключение).
      await _tapAsync(tester, find.byType(Switch));
      await _waitFor(
        tester,
        () => find.text('Выключено').evaluate().isNotEmpty,
        reason: 'Статус «Выключено» не появился',
      );
      expect(h.service.reloadCount, 2);
      final disabled = await tester.runAsync(() => h.db.listWatchFolders());
      expect(disabled!.single.enabled, isFalse);
      expect(disabled.single.id, rule.id);
      expect(
        find.textContaining('Правило горячей папки сохранено'),
        findsNothing,
      );

      // Включение с ошибкой статуса из сервиса.
      h.service.statusesOverride = <WatchFolderStatus>[
        WatchFolderStatus(
          id: rule.id,
          sourceDir: rule.sourceDir,
          destDir: rule.destDir,
          pipelineId: rule.pipelineId,
          active: false,
          error: 'Нет доступа к папке',
        ),
      ];
      await _tapAsync(tester, find.byType(Switch));
      await _waitForText(tester, 'Ошибка: Нет доступа к папке');
      expect(h.service.reloadCount, 3);
      final enabled = await tester.runAsync(() => h.db.listWatchFolders());
      expect(enabled!.single.enabled, isTrue);
      await _dismissSnackBar(tester);

      // Редактирование: валидация settleMs и сохранение изменений.
      await _tapAsync(tester, find.byTooltip('Изменить правило'));
      await tester.pumpAndSettle();
      expect(find.text('Изменить правило'), findsWidgets);
      await _enterText(tester, 'Стабилизация файла, мс (100–60000)', '50');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await tester.pump();
      expect(
        find.text('Стабилизация должна быть целым числом от 100 до 60000 мс.'),
        findsOneWidget,
      );
      await _enterText(tester, 'Стабилизация файла, мс (100–60000)', '2500');
      await _enterText(tester, 'Исходная папка', r'C:\incoming2');
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Сохранить'),
        ),
      );
      await _waitFor(
        tester,
        () => find.byType(AlertDialog).evaluate().isEmpty,
        reason: 'Диалог редактирования не закрылся',
      );
      await _waitFor(
        tester,
        () => find.text(r'C:\incoming2 → C:\results').evaluate().isNotEmpty,
        reason: 'Изменённое правило не отображается',
      );
      expect(h.service.reloadCount, 4);
      final edited = await tester.runAsync(() => h.db.listWatchFolders());
      expect(edited!.single.id, rule.id);
      expect(edited.single.sourceDir, r'C:\incoming2');
      expect(edited.single.settleMs, 2500);
      expect(edited.single.lastEventAt, isNull);
      await _dismissSnackBar(tester);

      // Удаление с подтверждением.
      await _tapAsync(tester, find.byTooltip('Удалить правило'));
      await tester.pumpAndSettle();
      expect(find.text('Удалить правило?'), findsOneWidget);
      await _tapAsync(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Удалить'),
        ),
      );
      await _waitForText(tester, 'Правило горячей папки удалено');
      await _waitForText(tester, 'Правил пока нет');
      expect(h.service.reloadCount, 5);
      final afterDelete = await tester.runAsync(() => h.db.listWatchFolders());
      expect(afterDelete, isEmpty);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('Горячие папки: валидация путей, схемы и выбора пайплайна', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1800));
    final h = (await tester.runAsync(_WatchHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.runAsync(() async {
      await h.db.savePipeline(
        id: 'p1',
        name: 'Пайплайн один',
        graphJson: '{"nodes":[],"edges":[]}',
      );
    });

    await tester.pumpWidget(h.app(const WatchFoldersSection()));
    await _waitForText(tester, 'Правил пока нет');
    await _tapAsync(tester, find.text('Добавить правило').first);
    await tester.pumpAndSettle();

    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Сохранить'),
      ),
    );
    await tester.pump();
    expect(find.text('Укажите исходную папку.'), findsOneWidget);

    await _enterText(tester, 'Исходная папка', 'file:///tmp/in');
    await _enterText(tester, 'Папка результатов', r'C:\out');
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Сохранить'),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        'Укажите локальный путь, а не URL (схема file:// не поддерживается).',
      ),
      findsOneWidget,
    );

    await _enterText(tester, 'Исходная папка', r'C:\in');
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Сохранить'),
      ),
    );
    await tester.pump();
    expect(find.text('Выберите пайплайн.'), findsOneWidget);

    await _selectPipeline(tester, 'Пайплайн один');
    await _enterText(tester, 'Стабилизация файла, мс (100–60000)', '999999');
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Сохранить'),
      ),
    );
    await tester.pump();
    expect(
      find.text('Стабилизация должна быть целым числом от 100 до 60000 мс.'),
      findsOneWidget,
    );

    await _enterText(tester, 'Стабилизация файла, мс (100–60000)', '1500');
    await _enterText(tester, 'Фильтр расширений (через запятую или *)', '');
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Сохранить'),
      ),
    );
    await _waitFor(
      tester,
      () => find.byType(AlertDialog).evaluate().isEmpty,
      reason: 'Диалог не закрылся после исправления',
    );
    await _waitFor(
      tester,
      () => find.text(r'C:\in → C:\out').evaluate().isNotEmpty,
      reason: 'Правило не появилось',
    );
    final rule = (await tester.runAsync(() => h.db.listWatchFolders()))!.single;
    expect(rule.extensionFilter, '*');
    expect(rule.enabled, isTrue);
    expect(rule.settleMs, 1500);
    await _dismissSnackBar(tester);
  });

  testWidgets('Горячие папки: без пайплайнов сохранение заблокировано', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final h = (await tester.runAsync(_WatchHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });

    await tester.pumpWidget(h.app(const WatchFoldersSection()));
    await _waitForText(tester, 'Правил пока нет');
    await _tapAsync(tester, find.text('Добавить правило').first);
    await tester.pumpAndSettle();
    expect(
      find.text('Сначала создайте пайплайн в разделе «Пайплайны».'),
      findsOneWidget,
    );
    final save = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Сохранить'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(save.onPressed, isNull);
    await _tapAsync(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Отмена'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
    'Горячие папки: ошибки сервиса наблюдения показываются, не роняя секцию',
    (tester) async {
      _setSurface(tester, const Size(900, 1800));
      final h = (await tester.runAsync(_WatchHarness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      await tester.runAsync(() async {
        await h.db.savePipeline(
          id: 'p1',
          name: 'Пайплайн один',
          graphJson: '{"nodes":[],"edges":[]}',
        );
        await h.db.upsertWatchFolder(
          WatchFoldersCompanion.insert(
            id: 'rule-1',
            sourceDir: r'C:\src',
            extensionFilter: const Value<String>('*'),
            pipelineId: 'p1',
            destDir: r'C:\dst',
            settleMs: const Value<int>(1500),
            enabled: const Value<bool>(true),
            lastEventAt: const Value<int?>(null),
          ),
        );
      });
      h.service.lastErrorOverride = 'Сбой чтения правил';

      await tester.pumpWidget(h.app(const WatchFoldersSection()));
      await _waitForText(
        tester,
        'Ошибка сервиса наблюдения: Сбой чтения правил',
      );
      expect(find.text(r'C:\src → C:\dst'), findsOneWidget);

      h.service.reloadError = StateError('Наблюдатель недоступен');
      await _tapAsync(tester, find.byType(Switch));
      await _waitForText(tester, 'Не удалось перезагрузить наблюдение');
      expect(
        find.textContaining('Сервис наблюдения недоступен:'),
        findsOneWidget,
      );
      expect(find.text(r'C:\src → C:\dst'), findsOneWidget);
      final rules = await tester.runAsync(() => h.db.listWatchFolders());
      expect(rules!.single.enabled, isFalse);
      await _dismissSnackBar(tester);
    },
  );

  testWidgets('Горячие папки: недоступный провайдер сервиса не ломает экран', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1600));
    final h = (await tester.runAsync(_WatchHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.runAsync(() async {
      await h.db.savePipeline(
        id: 'p1',
        name: 'Пайплайн один',
        graphJson: '{"nodes":[],"edges":[]}',
      );
      await h.db.upsertWatchFolder(
        WatchFoldersCompanion.insert(
          id: 'rule-1',
          sourceDir: r'C:\src',
          extensionFilter: const Value<String>('*'),
          pipelineId: 'p1',
          destDir: r'C:\dst',
          settleMs: const Value<int>(1500),
          enabled: const Value<bool>(true),
          lastEventAt: const Value<int?>(null),
        ),
      );
    });

    await tester.pumpWidget(
      h.app(
        const WatchFoldersSection(),
        serviceBuilder: () async => throw StateError('нет сервиса'),
      ),
    );
    await _waitForText(tester, 'Сервис наблюдения недоступен');
    expect(find.text(r'C:\src → C:\dst'), findsOneWidget);
    expect(find.textContaining('Пайплайн: Пайплайн один'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
