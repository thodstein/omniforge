import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/theme/app_theme.dart';
import 'package:omniforge/engines/sidecar/sidecar_paths.dart';
import 'package:omniforge/features/dashboard/dashboard_screen.dart';
import 'package:omniforge/features/dashboard/import_queue_controller.dart';
import 'package:omniforge/features/dashboard/recent_files_provider.dart';
import 'package:omniforge/features/jobs/job_result_sheet.dart';
import 'package:omniforge/features/pipelines/pipelines_screen.dart';
import 'package:path/path.dart' as p;

const AppLocalizations _ru = AppLocalizations(AppLocalizations.russian);

class _StaticImportQueue extends ImportQueueController {
  _StaticImportQueue(this._items);

  final List<ImportItem> _items;

  @override
  List<ImportItem> build() => _items;
}

class _SlowQueue extends JobQueueService {
  _SlowQueue({
    required super.database,
    required super.tempFileManager,
    required this.gate,
  });

  final Completer<void> gate;

  @override
  Future<String> enqueue(JobRequest request) async {
    await gate.future;
    return super.enqueue(request);
  }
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
  bool _disposed = false;

  static Future<_Harness> create({
    JobQueueService Function(AppDatabase db, TempFileManager temp)?
    queueFactory,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_dash_');
    final db = AppDatabase.memory();
    final tempManager = TempFileManager(
      Directory(p.join(sandbox.path, 'temp')),
    );
    final queue =
        queueFactory?.call(db, tempManager) ??
        JobQueueService(database: db, tempFileManager: tempManager);
    queue.registerHandler(
      'convert.file',
      (context) async => const JobOutcome(bytesIn: 4, bytesOut: 2),
    );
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

  Widget app(
    Widget child, {
    List<Override> overrides = const <Override>[],
    double textScale = 1.0,
  }) {
    final engineDir = Directory(p.join(sandbox.path, 'engines'));
    final modelDir = Directory(p.join(sandbox.path, 'models'));
    return ProviderScope(
      overrides: <Override>[
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        jobQueueProvider.overrideWith((ref) async => queue),
        sidecarPathsProvider.overrideWithValue(
          SidecarPaths(enginesDir: engineDir, modelsDir: modelDir),
        ),
        fileConverterPresetsProvider.overrideWith((ref) async => presets),
        ...overrides,
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: <LocalizationsDelegate<dynamic>>[
          ...GlobalMaterialLocalizations.delegates,
          AppLocalizations.delegate,
        ],
        builder: (context, child) {
          final data = MediaQuery.of(context);
          return MediaQuery(
            data: data.copyWith(textScaler: TextScaler.linear(textScale)),
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: Scaffold(body: child),
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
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
  int attempts = 400,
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

Future<void> _pumpAsync(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 4));
  }
}

Future<void> _tapAsync(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pump();
}

Future<void> _removeSnackBars(WidgetTester tester) async {
  for (final state in tester.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    if (state.mounted) state.removeCurrentSnackBar();
  }
  await tester.pump(const Duration(milliseconds: 300));
}

List<Object> _takeExceptions(WidgetTester tester) {
  final errors = <Object>[];
  Object? error;
  while ((error = tester.takeException()) != null) {
    errors.add(error!);
  }
  return errors;
}

bool _hasText(String text) {
  if (find.textContaining(text).evaluate().isNotEmpty) return true;
  return find
      .byWidgetPredicate(
        (widget) =>
            widget is SelectableText && (widget.data ?? '').contains(text),
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _addQueuePaths(WidgetTester tester, List<String> paths) async {
  // Завершаем стартовые запросы провайдеров (recent_files) до запуска
  // реальной асинхронной операции с БД, чтобы не блокировать очередь Drift.
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(Scaffold).first),
  );
  await tester.runAsync(
    () => container.read(importQueueProvider.notifier).addPaths(paths),
  );
  await tester.pump();
}

Finder _queueScrollable() => find.descendant(
  of: find.byKey(const ValueKey<String>('dashboard-queue-list')),
  matching: find.byType(Scrollable),
);

Future<void> _scrollQueueTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 140, scrollable: _queueScrollable());
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Очередь: 5000 элементов виртуализируются ListView.builder', (
    tester,
  ) async {
    _setSurface(tester, const Size(1000, 1200));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final items = List<ImportItem>.generate(
      5000,
      (i) => ImportItem(
        path: 'C:\\queue\\file-$i.pdf',
        name: 'file-$i.pdf',
        sizeBytes: 100 + i,
        kindKey: 'dashboard.kind.pdf',
      ),
    );
    await tester.pumpWidget(
      h.app(
        const DashboardScreen(),
        overrides: <Override>[
          importQueueProvider.overrideWith(() => _StaticImportQueue(items)),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Файлов: 5000'), findsOneWidget);
    final listFinder = find.byKey(
      const ValueKey<String>('dashboard-queue-list'),
    );
    expect(listFinder, findsOneWidget);
    final listView = tester.widget<ListView>(listFinder);
    final delegate = listView.childrenDelegate as SliverChildBuilderDelegate;
    expect(delegate.estimatedChildCount, 5000 * 2 - 1);
    expect(find.text('file-0.pdf'), findsOneWidget);
    expect(find.text('file-4999.pdf'), findsNothing);
    expect(find.byType(Checkbox).evaluate().length, lessThan(100));
    expect(_takeExceptions(tester), isEmpty);
    await _removeSnackBars(tester);
  });

  testWidgets(
    'Очередь: контекстные чипы по типу файла, предпросмотр, конвейер, выбор и очистка',
    (tester) async {
      _setSurface(tester, const Size(1100, 1600));
      final h = (await tester.runAsync(_Harness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final photo = File(p.join(h.sandbox.path, 'photo.png'))
        ..writeAsBytesSync(<int>[137, 80, 78, 71]);
      final pdf = File(p.join(h.sandbox.path, 'doc.pdf'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final video = File(p.join(h.sandbox.path, 'video.mp4'))
        ..writeAsBytesSync(<int>[4, 5, 6]);
      final doc = File(p.join(h.sandbox.path, 'report.docx'))
        ..writeAsBytesSync(<int>[7, 8, 9]);
      final archive = File(p.join(h.sandbox.path, 'bundle.zip'))
        ..writeAsBytesSync(<int>[10, 11]);
      final notes = File(p.join(h.sandbox.path, 'notes.txt'))
        ..writeAsStringSync('hello preview text');

      await tester.pumpWidget(h.app(const DashboardScreen()));
      await tester.pump();
      await _addQueuePaths(tester, <String>[
        photo.path,
        pdf.path,
        video.path,
        doc.path,
        archive.path,
        notes.path,
      ]);
      await _pumpAsync(tester, rounds: 4);

      // Первый элемент очереди: изображение → изображения, OCR, PDF, конвейер,
      // предпросмотр.
      for (final id in <String>[
        'images',
        'ocr',
        'pdf',
        'pipelines',
        'preview',
      ]) {
        expect(
          find.byKey(ValueKey<String>('dashboard-chip-photo.png-$id')),
          findsOneWidget,
          reason: 'Нет чипа $id для изображения',
        );
      }
      // PDF → PDF, OCR, конвейер, предпросмотр.
      for (final id in <String>['pdf', 'ocr', 'pipelines', 'preview']) {
        expect(
          find.byKey(ValueKey<String>('dashboard-chip-doc.pdf-$id')),
          findsOneWidget,
          reason: 'Нет чипа $id для PDF',
        );
      }
      expect(
        find.byKey(const ValueKey<String>('dashboard-chip-doc.pdf-media')),
        findsNothing,
      );

      // Переход в конвейер с предзаполненным файлом (верх списка очереди).
      await tester.tap(
        find.byKey(
          const ValueKey<String>('dashboard-chip-photo.png-pipelines'),
        ),
      );
      await tester.pump();
      await _waitFor(
        tester,
        () => find.byType(PipelinesScreen).evaluate().isNotEmpty,
        reason: 'Экран конвейеров не открылся',
      );
      await _pumpAsync(tester, rounds: 4);
      Navigator.of(tester.element(find.byType(PipelinesScreen))).pop();
      await tester.pumpAndSettle();

      // Скроллируем виртуализированный список к остальным элементам.
      await _scrollQueueTo(
        tester,
        find.byKey(const ValueKey<String>('dashboard-chip-video.mp4-media')),
      );
      expect(
        find.byKey(const ValueKey<String>('dashboard-chip-video.mp4-media')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dashboard-chip-video.mp4-preview')),
        findsOneWidget,
      );
      await _scrollQueueTo(
        tester,
        find.byKey(
          const ValueKey<String>('dashboard-chip-report.docx-documents'),
        ),
      );
      expect(
        find.byKey(
          const ValueKey<String>('dashboard-chip-report.docx-preview'),
        ),
        findsOneWidget,
      );
      await _scrollQueueTo(
        tester,
        find.byKey(
          const ValueKey<String>('dashboard-chip-bundle.zip-archives'),
        ),
      );
      await _scrollQueueTo(
        tester,
        find.byKey(const ValueKey<String>('dashboard-chip-notes.txt-preview')),
      );
      expect(
        find.byKey(
          const ValueKey<String>('dashboard-chip-notes.txt-documents'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dashboard-chip-notes.txt-ocr')),
        findsOneWidget,
      );

      // Встроенный предпросмотр текстового файла.
      await tester.tap(
        find.byKey(const ValueKey<String>('dashboard-chip-notes.txt-preview')),
      );
      await tester.pump();
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('file-preview-text'))
            .evaluate()
            .isNotEmpty,
        reason: 'Текстовый предпросмотр не открылся',
      );
      expect(
        find.byKey(const ValueKey<String>('file-preview-dialog')),
        findsOneWidget,
      );
      expect(_hasText('hello preview text'), isTrue);
      await tester.tap(
        find.byKey(const ValueKey<String>('file-preview-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('file-preview-dialog')),
        findsNothing,
      );

      // Выбор всех элементов и удаление выбранных (без очистки недавних).
      final selectAll = find.byKey(
        const ValueKey<String>('dashboard-select-all'),
      );
      await tester.ensureVisible(selectAll);
      await tester.pumpAndSettle();
      await tester.tap(selectAll);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('dashboard-selection-bar')),
        findsOneWidget,
      );
      expect(
        find.text(
          _ru.tr(
            'dashboard.queue.selected',
            params: <String, String>{'count': '6'},
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dashboard-remove-selected')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Пока ничего не добавлено'), findsOneWidget);
      final recentAfterRemove = await tester.runAsync(
        () => h.db.recentFiles(limit: 50),
      );
      expect(recentAfterRemove!.length, 6);

      // Недавние файлы: добавление обратно в очередь и удаление из недавних.
      await _waitFor(
        tester,
        () => find
            .byKey(ValueKey<String>('dashboard-recent-file-add-${notes.path}'))
            .evaluate()
            .isNotEmpty,
        reason: 'Недавние файлы не показались после удаления из очереди',
      );
      final addNote = find.byKey(
        ValueKey<String>('dashboard-recent-file-add-${notes.path}'),
      );
      await _tapAsync(tester, addNote);
      await _pumpAsync(tester, rounds: 4);
      expect(find.text('notes.txt'), findsOneWidget);
      final removeArchive = find.byKey(
        ValueKey<String>('dashboard-recent-file-remove-${archive.path}'),
      );
      await _tapAsync(tester, removeArchive);
      await _pumpAsync(tester, rounds: 6);
      final recentAfterDelete = await tester.runAsync(
        () => h.db.recentFiles(limit: 50),
      );
      expect(
        recentAfterDelete!.map((file) => file.path),
        isNot(contains(archive.path)),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(
              ValueKey<String>('dashboard-recent-file-add-${archive.path}'),
            )
            .evaluate()
            .isEmpty,
        reason: 'Удалённый из недавних файл остался в панели',
      );

      // Убрать единичный элемент из очереди → он исчезает и из недавних.
      final removeButtons = find.byTooltip('Убрать из списка');
      expect(removeButtons, findsOneWidget);
      await tester.ensureVisible(removeButtons);
      await tester.pump();
      await tester.tap(removeButtons);
      await tester.pumpAndSettle();
      expect(find.text('Пока ничего не добавлено'), findsOneWidget);
      await _waitFor(
        tester,
        () => find
            .byKey(ValueKey<String>('dashboard-recent-file-add-${notes.path}'))
            .evaluate()
            .isEmpty,
        reason: 'Убранный из очереди файл остался в недавних',
      );
      final recentAfterForget = await tester.runAsync(
        () => h.db.recentFiles(limit: 50),
      );
      expect(
        recentAfterForget!.map((file) => file.path),
        isNot(contains(notes.path)),
      );

      // Меню очереди: очистка списка сохраняет историю недавних файлов.
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('dashboard-recent-file-add-${pdf.path}')),
      );
      await _pumpAsync(tester, rounds: 4);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('dashboard-queue-overflow')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('dashboard-queue-overflow')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('dashboard-queue-menu-clear-list')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dashboard-queue-menu-clear-list')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Пока ничего не добавлено'), findsOneWidget);
      final recentAfterClear = await tester.runAsync(
        () => h.db.recentFiles(limit: 50),
      );
      expect(recentAfterClear!.map((file) => file.path), contains(pdf.path));
      await _removeSnackBars(tester);
    },
  );

  testWidgets('Недавние результаты: копирование пути и лист результата', (
    tester,
  ) async {
    _setSurface(tester, const Size(1000, 1500));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final output = File(p.join(h.sandbox.path, 'result.txt'))
      ..writeAsStringSync('result preview body');
    await tester.runAsync(() async {
      await h.db.enqueueJob(
        id: 'job-recent',
        kind: 'convert.file',
        inputJson: '{}',
      );
      await h.db.markJobRunning('job-recent');
      await h.db.completeJob(
        'job-recent',
        bytesIn: 100,
        bytesOut: 50,
        outputJson: jsonEncode(<String, Object?>{
          'outputs': <String>[output.path],
        }),
      );
    });
    await tester.pumpWidget(h.app(const DashboardScreen()));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('dashboard-recent-result-job-recent'))
          .evaluate()
          .isNotEmpty,
      reason: 'Недавний результат не появился',
    );
    expect(_hasText('result.txt'), isTrue);

    // Копирование пути результата.
    final copyButton = find.byKey(
      const ValueKey<String>('dashboard-recent-result-copy-job-recent'),
    );
    await _tapAsync(tester, copyButton);
    await _waitFor(
      tester,
      () => find.text(_ru.tr('jobs.result.pathCopied')).evaluate().isNotEmpty,
      reason: 'Подтверждение копирования пути не показано',
    );
    expect(
      clipboardCalls.where(
        (call) =>
            call.method == 'Clipboard.setData' &&
            (call.arguments as Map)['text'] == output.path,
      ),
      hasLength(1),
    );
    await _removeSnackBars(tester);

    // Нажатие на плитку открывает лист результата с предпросмотром текста.
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('dashboard-recent-result-job-recent')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('dashboard-recent-result-job-recent')),
    );
    await tester.pump();
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('job-result-text'))
          .evaluate()
          .isNotEmpty,
      reason: 'Лист результата не открылся',
    );
    expect(find.byType(JobResultSheet), findsOneWidget);
    expect(_hasText('result preview body'), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('job-result-close')));
    await tester.pumpAndSettle();
    expect(find.byType(JobResultSheet), findsNothing);
  });

  testWidgets(
    'Недавние файлы: пустое состояние, запись, добавление в очередь',
    (tester) async {
      _setSurface(tester, const Size(900, 1400));
      final h = (await tester.runAsync(_Harness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final first = File(p.join(h.sandbox.path, 'first.md'))
        ..writeAsStringSync('# first');
      final second = File(p.join(h.sandbox.path, 'second.csv'))
        ..writeAsStringSync('a,b');
      await tester.runAsync(() async {
        await h.db.recordRecentFile(
          path: first.path,
          name: 'first.md',
          sizeBytes: 7,
          kind: 'dashboard.kind.text',
        );
        await h.db.recordRecentFile(
          path: second.path,
          name: 'second.csv',
          sizeBytes: 3,
          kind: 'dashboard.kind.text',
        );
      });
      await tester.pumpWidget(h.app(const DashboardScreen()));
      await _waitFor(
        tester,
        () => find
            .byKey(ValueKey<String>('dashboard-recent-file-add-${first.path}'))
            .evaluate()
            .isNotEmpty,
        reason: 'Недавние файлы не загрузились',
      );
      expect(find.text('first.md'), findsOneWidget);
      expect(find.text('second.csv'), findsOneWidget);

      // Добавление из недавних в очередь: элемент уходит из панели недавних
      // (он уже в очереди), но остаётся в истории БД.
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('dashboard-recent-file-add-${first.path}')),
      );
      await _pumpAsync(tester, rounds: 5);
      expect(find.text('first.md'), findsOneWidget);
      expect(
        find.byKey(ValueKey<String>('dashboard-recent-file-add-${first.path}')),
        findsNothing,
      );
      expect(
        find.byKey(
          ValueKey<String>('dashboard-recent-file-add-${second.path}'),
        ),
        findsOneWidget,
      );
      final recent = await tester.runAsync(() => h.db.recentFiles(limit: 10));
      expect(recent!.first.path, first.path);

      // Пустое состояние при отсутствии записей.
      await tester.runAsync(() async {
        await h.db.clearRecentFiles();
      });
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).first),
      );
      container.invalidate(recentFilesProvider);
      await _waitFor(
        tester,
        () => find
            .text(_ru.tr('dashboard.recentFiles.empty'))
            .evaluate()
            .isNotEmpty,
        reason: 'Пустое состояние недавних файлов не показано',
      );
      await _removeSnackBars(tester);
    },
  );

  testWidgets(
    'Пресеты: 79 пресетов, поиск, категории, сброс, счётчик и прогресс применения',
    (tester) async {
      _setSurface(tester, const Size(1100, 1600));
      final gate = Completer<void>();
      final h = (await tester.runAsync(
        () => _Harness.create(
          queueFactory: (db, temp) =>
              _SlowQueue(database: db, tempFileManager: temp, gate: gate),
        ),
      ))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      expect(h.presets, hasLength(79));
      await tester.pumpWidget(h.app(const DashboardScreen()));
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('dashboard-presets-list'))
            .evaluate()
            .isNotEmpty,
        reason: 'Список пресетов не загрузился',
      );
      final listFinder = find.byKey(
        const ValueKey<String>('dashboard-presets-list'),
      );
      ListView listView() => tester.widget<ListView>(listFinder);
      int estimated() =>
          (listView().childrenDelegate as SliverChildBuilderDelegate)
              .estimatedChildCount!;
      expect(estimated(), 79 * 2 - 1);
      expect(
        find.byKey(const ValueKey<String>('dashboard-presets-reset')),
        findsNothing,
      );
      // Пустая очередь → применение отключено.
      final applyMp4 = find.byKey(
        const ValueKey<String>('dashboard-preset-apply-to-mp4-24fps'),
      );
      await tester.ensureVisible(applyMp4);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(applyMp4).onPressed, isNull);

      // Поиск по названию/описанию.
      await tester.enterText(
        find.byKey(const ValueKey<String>('dashboard-preset-search')),
        '24',
      );
      await tester.pump();
      expect(find.text('MP4 24 кадра/с'), findsOneWidget);
      expect(find.text('WAV 48 кГц'), findsNothing);
      expect(estimated(), lessThan(79 * 2 - 1));
      await tester.enterText(
        find.byKey(const ValueKey<String>('dashboard-preset-search')),
        '',
      );
      await tester.pump();
      expect(estimated(), 79 * 2 - 1);

      // Категория «Изображения».
      final imageChip = find.byKey(
        const ValueKey<String>('dashboard-preset-category-image'),
      );
      await tester.ensureVisible(imageChip);
      await tester.pumpAndSettle();
      await tester.tap(imageChip);
      await tester.pump();
      const imageTargets = <String>{
        'png',
        'jpg',
        'jpeg',
        'webp',
        'avif',
        'ico',
        'bmp',
        'tiff',
      };
      final expectedImages = h.presets
          .where((preset) => imageTargets.contains(preset.targetFormat))
          .length;
      expect(estimated(), expectedImages * 2 - 1);
      expect(find.text('MP4 24 кадра/с'), findsNothing);

      // Пустой результат поиска и сброс фильтров.
      await tester.enterText(
        find.byKey(const ValueKey<String>('dashboard-preset-search')),
        'zzz нет такого',
      );
      await tester.pump();
      expect(
        find.text(_ru.tr('dashboard.presets.emptyFilter')),
        findsOneWidget,
      );
      final reset = find.byKey(
        const ValueKey<String>('dashboard-presets-reset'),
      );
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await tester.pump();
      expect(estimated(), 79 * 2 - 1);

      // Применение с прогрессом: добавляем mp4 и удерживаем очередь на gate.
      final clip = File(p.join(h.sandbox.path, 'clip.mp4'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);
      await _addQueuePaths(tester, <String>[clip.path]);
      await _pumpAsync(tester, rounds: 3);
      await tester.ensureVisible(
        find.byKey(
          const ValueKey<String>('dashboard-preset-apply-to-mp4-24fps'),
        ),
      );
      await tester.pumpAndSettle();
      final applyButton = find.byKey(
        const ValueKey<String>('dashboard-preset-apply-to-mp4-24fps'),
      );
      expect(tester.widget<FilledButton>(applyButton).onPressed, isNotNull);
      expect(
        find.text(
          _ru.tr(
            'dashboard.presets.applyCount',
            params: <String, String>{'count': '1'},
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(applyButton);
      await tester.pump();
      expect(
        find.text(
          _ru.tr(
            'dashboard.presets.applying',
            params: <String, String>{'done': '0', 'total': '1'},
          ),
        ),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.runAsync(() async {
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('dashboard-preset-applying'))
            .evaluate()
            .isEmpty,
        reason: 'Применение пресета не завершилось',
      );
      final jobs = await tester.runAsync(h.db.recentJobs);
      expect(jobs, hasLength(1));
      expect(jobs!.single.kind, 'convert.file');
      await _removeSnackBars(tester);
    },
  );

  testWidgets('Рабочая область 430px + масштаб 2.0: без переполнений (пусто)', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1200));
    final h = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    await tester.pumpWidget(h.app(const DashboardScreen(), textScale: 2.0));
    await _pumpAsync(tester, rounds: 10);
    expect(_takeExceptions(tester), isEmpty);
    expect(find.text('Рабочая область'), findsOneWidget);
    expect(find.text('Перетащите файлы или папки сюда'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('dashboard-drop-area')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('dashboard-open-formats')),
      findsOneWidget,
    );
    await _removeSnackBars(tester);
  });

  testWidgets(
    'Рабочая область 430px + масштаб 2.0: очередь с файлами без переполнений',
    (tester) async {
      _setSurface(tester, const Size(430, 1300));
      final h = (await tester.runAsync(_Harness.create))!;
      addTearDown(() async {
        await h.dispose(tester);
      });
      final files = <File>[
        File(p.join(h.sandbox.path, 'photo.png'))..writeAsBytesSync(<int>[1]),
        File(p.join(h.sandbox.path, 'doc.pdf'))..writeAsBytesSync(<int>[2]),
        File(p.join(h.sandbox.path, 'video.mp4'))..writeAsBytesSync(<int>[3]),
        File(p.join(h.sandbox.path, 'report.docx'))..writeAsBytesSync(<int>[4]),
        File(p.join(h.sandbox.path, 'bundle.zip'))..writeAsBytesSync(<int>[5]),
        File(p.join(h.sandbox.path, 'notes.txt'))..writeAsStringSync('text'),
      ];
      await tester.pumpWidget(h.app(const DashboardScreen(), textScale: 2.0));
      await tester.pump();
      await _addQueuePaths(tester, files.map((file) => file.path).toList());
      await _pumpAsync(tester, rounds: 6);
      expect(_takeExceptions(tester), isEmpty);
      expect(
        find.byKey(const ValueKey<String>('dashboard-drop-compact')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dashboard-queue-list')),
        findsOneWidget,
      );
      // Прокрутка виртуализированного списка очереди не вызывает переполнений.
      final queueList = find.byKey(
        const ValueKey<String>('dashboard-queue-list'),
      );
      await tester.ensureVisible(queueList);
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await tester.drag(queueList, const Offset(0, -180));
        await tester.pump();
        expect(_takeExceptions(tester), isEmpty);
      }
      await _removeSnackBars(tester);
    },
  );
}
