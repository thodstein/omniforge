import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/library/library_repository.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/library/library_screen.dart';
import 'package:path/path.dart' as p;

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

Future<void> _waitForText(WidgetTester tester, String text) async {
  await _waitFor(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    reason: 'Текст «$text» не появился',
  );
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

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LibraryRepository', () {
    late AppDatabase db;
    late LibraryRepository repository;

    setUp(() {
      db = AppDatabase.memory();
      repository = LibraryRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('kindForPath определяет типы по расширению и подсказке', () {
      expect(LibraryRepository.kindForPath('a/b/c.PDF'), LibraryKind.pdf);
      expect(LibraryRepository.kindForPath('photo.jpeg'), LibraryKind.image);
      expect(LibraryRepository.kindForPath('notes.md'), LibraryKind.text);
      expect(LibraryRepository.kindForPath('report.xlsx'), LibraryKind.office);
      expect(LibraryRepository.kindForPath('archive.zip'), LibraryKind.other);
      expect(
        LibraryRepository.kindForPath('noext', hintKind: 'dashboard.kind.pdf'),
        LibraryKind.pdf,
      );
      expect(
        LibraryRepository.kindForPath(
          'noext',
          hintKind: 'dashboard.kind.document',
        ),
        LibraryKind.office,
      );
    });

    test(
      'объединяет recent_files, ocr_documents и jobs, дедуп по пути',
      () async {
        final old = DateTime(2000, 1, 1);
        await db.recordRecentFile(
          path: '/lib/report.pdf',
          name: 'report.pdf',
          sizeBytes: 4096,
          kind: 'dashboard.kind.pdf',
          addedAt: old,
        );
        await db.recordRecentFile(
          path: '/lib/photo.png',
          name: 'photo.png',
          sizeBytes: 2048,
          kind: 'dashboard.kind.image',
          addedAt: old.add(const Duration(days: 1)),
        );
        await db.recordRecentFile(
          path: '/lib/folder',
          name: 'folder',
          kind: 'dashboard.kind.folder',
          addedAt: old.add(const Duration(days: 2)),
        );
        await db.upsertOcrDocument(
          path: '/lib/report.pdf',
          title: 'Годовой отчёт',
          text: 'Текст отчёта',
          pageCount: 12,
          mime: 'application/pdf',
        );
        await db.enqueueJob(
          id: 'job-lib-1',
          kind: 'image.convert',
          inputJson: jsonEncode(<String, Object?>{'source': '/lib/photo.png'}),
        );
        await db.completeJob(
          'job-lib-1',
          outputJson: jsonEncode(<String, Object?>{
            'outputs': <String>['/lib/out/photo.webp', '/lib/out/notes.txt'],
          }),
        );
        await db.enqueueJob(
          id: 'job-lib-broken',
          kind: 'image.convert',
          inputJson: '{}',
        );
        await db.completeJob('job-lib-broken', outputJson: '{not json');

        final items = await repository.search();
        final byPath = <String, LibraryItem>{
          for (final item in items) item.path: item,
        };
        expect(byPath.keys.toSet(), <String>{
          '/lib/report.pdf',
          '/lib/photo.png',
          '/lib/out/photo.webp',
          '/lib/out/notes.txt',
        });
        // Дедупликация: report.pdf из OCR и recent_files — одна запись с
        // заголовком, страницами и размером из recent_files.
        final report = byPath['/lib/report.pdf']!;
        expect(report.title, 'Годовой отчёт');
        expect(report.pages, 12);
        expect(report.sizeBytes, 4096);
        expect(report.kind, LibraryKind.pdf);
        expect(report.source, LibrarySource.ocrDoc);

        final photo = byPath['/lib/photo.png']!;
        expect(photo.kind, LibraryKind.image);
        expect(photo.sizeBytes, 2048);
        expect(photo.source, LibrarySource.recentFile);

        expect(byPath['/lib/out/photo.webp']!.kind, LibraryKind.image);
        expect(byPath['/lib/out/photo.webp']!.source, LibrarySource.recentJob);
        expect(byPath['/lib/out/notes.txt']!.kind, LibraryKind.text);
        // Папки из recent_files не попадают в библиотеку.
        expect(byPath.containsKey('/lib/folder'), isFalse);
        // Сортировка по свежести: самые новые записи (OCR/jobs) выше старых.
        expect(items.last.path, '/lib/photo.png');
      },
    );

    test('поиск по запросу, типу и лимиту', () async {
      await db.recordRecentFile(
        path: '/lib/alpha.pdf',
        name: 'alpha.pdf',
        sizeBytes: 100,
        kind: 'dashboard.kind.pdf',
        addedAt: DateTime(2027, 1, 3),
      );
      await db.recordRecentFile(
        path: '/lib/beta.png',
        name: 'beta.png',
        sizeBytes: 200,
        kind: 'dashboard.kind.image',
        addedAt: DateTime(2027, 1, 2),
      );
      await db.recordRecentFile(
        path: '/lib/gamma.txt',
        name: 'gamma.txt',
        sizeBytes: 300,
        kind: 'dashboard.kind.text',
        addedAt: DateTime(2027, 1, 1),
      );
      await db.upsertOcrDocument(
        path: '/lib/scan.pdf',
        title: 'Договор поставки',
        text: 'Текст',
        pageCount: 2,
      );

      final all = await repository.search();
      expect(all.map((item) => item.name), contains('alpha.pdf'));
      expect(all.map((item) => item.name), contains('scan.pdf'));

      final pdf = await repository.search(kind: LibraryKind.pdf);
      expect(pdf.map((item) => item.path).toSet(), <String>{
        '/lib/alpha.pdf',
        '/lib/scan.pdf',
      });
      final image = await repository.search(kind: LibraryKind.image);
      expect(image.single.path, '/lib/beta.png');
      final text = await repository.search(kind: LibraryKind.text);
      expect(text.single.path, '/lib/gamma.txt');

      final byName = await repository.search(query: 'BETA');
      expect(byName.single.path, '/lib/beta.png');
      final byTitle = await repository.search(query: 'договор');
      expect(byTitle.single.path, '/lib/scan.pdf');
      final byPath = await repository.search(query: 'lib/gamma');
      expect(byPath.single.path, '/lib/gamma.txt');
      expect(await repository.search(query: 'нет-такого'), isEmpty);

      final limited = await repository.search(limit: 2);
      expect(limited, hasLength(2));
      expect(await repository.search(limit: 0), isEmpty);
    });
  });

  group('LibraryScreen', () {
    testWidgets('поиск, фильтры, предпросмотр, папка и копирование пути', (
      tester,
    ) async {
      _setSurface(tester, const Size(900, 1800));
      final sandbox = Directory.systemTemp.createTempSync('of_library_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final textFile = File(p.join(sandbox.path, 'Отчёт.txt'))
        ..writeAsStringSync('Содержимое отчёта библиотеки');
      final db = AppDatabase.memory();
      addTearDown(() async {
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await db.recordRecentFile(
          path: textFile.path,
          name: 'Отчёт.txt',
          sizeBytes: 1234,
          kind: 'dashboard.kind.text',
          addedAt: DateTime(2026, 12, 30),
        );
        await db.recordRecentFile(
          path: '/lib/photo.png',
          name: 'photo.png',
          sizeBytes: 2048,
          kind: 'dashboard.kind.image',
          addedAt: DateTime(2026, 12, 29),
        );
        await db.upsertOcrDocument(
          path: '/lib/Скан договора.pdf',
          title: 'Скан договора',
          text: 'Договор',
          pageCount: 4,
        );
        await db.enqueueJob(
          id: 'job-lib',
          kind: 'image.convert',
          inputJson: jsonEncode(<String, Object?>{'source': textFile.path}),
        );
        await db.completeJob(
          'job-lib',
          outputJson: jsonEncode(<String, Object?>{
            'outputs': <String>['/lib/result.png'],
          }),
        );
      });

      final clipboardCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final revealed = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWith((ref) async => db)],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              splashFactory: NoSplash.splashFactory,
            ),
            home: LibraryScreen(revealFile: (path) async => revealed.add(path)),
          ),
        ),
      );
      await _waitForText(tester, 'Отчёт.txt');
      expect(find.text('Библиотека'), findsNWidgets(2));
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.text('Скан договора'), findsOneWidget);
      expect(find.text('/lib/result.png'), findsOneWidget);

      final repository = LibraryRepository(db);
      final ordered = await tester.runAsync(() => repository.search());
      final reportIndex = ordered!.indexWhere(
        (item) => item.path == textFile.path,
      );
      expect(reportIndex, greaterThanOrEqualTo(0));

      // Поиск по заголовку/имени.
      await tester.enterText(
        find.byKey(const ValueKey<String>('library-search')),
        'договор',
      );
      await _waitFor(
        tester,
        () =>
            find.text('Скан договора').evaluate().isNotEmpty &&
            find.text('photo.png').evaluate().isEmpty,
        reason: 'Поиск не отфильтровал элементы',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('library-search')),
        '',
      );
      await _waitFor(
        tester,
        () => find.text('photo.png').evaluate().isNotEmpty,
        reason: 'Список не восстановился после очистки поиска',
      );

      // Фильтр по типу.
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('library-filter-image')),
      );
      await _waitFor(
        tester,
        () =>
            find.text('photo.png').evaluate().isNotEmpty &&
            find.text('Скан договора').evaluate().isEmpty &&
            find.text('Отчёт.txt').evaluate().isEmpty,
        reason: 'Фильтр «Изображения» не применился',
      );
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('library-filter-all')),
      );
      await _waitForText(tester, 'Отчёт.txt');

      // Пустое состояние поиска.
      await tester.enterText(
        find.byKey(const ValueKey<String>('library-search')),
        'совсем нет такого файла',
      );
      await _waitForText(tester, 'Ничего не найдено');
      await tester.enterText(
        find.byKey(const ValueKey<String>('library-search')),
        '',
      );
      await _waitForText(tester, 'Отчёт.txt');

      // Копировать путь.
      final refreshed = await tester.runAsync(() => repository.search());
      final idx = refreshed!.indexWhere((item) => item.path == textFile.path);
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('library-copy-$idx')),
      );
      await _waitForText(tester, 'Путь скопирован');
      final copied = clipboardCalls.last.arguments as Map<Object?, Object?>;
      expect(copied['text'], textFile.path);
      await _dismissSnackBar(tester);

      // Показать в папке (подменённый обработчик).
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('library-reveal-$idx')),
      );
      await tester.pump();
      expect(revealed, <String>[textFile.path]);

      // Открыть предпросмотр (реальный диалог FilePreviewDialog).
      await _tapAsync(
        tester,
        find.byKey(ValueKey<String>('library-open-$idx')),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('file-preview-dialog'))
            .evaluate()
            .isNotEmpty,
        reason: 'Диалог предпросмотра не открылся',
      );
      await _waitFor(
        tester,
        () => find
            .byWidgetPredicate(
              (widget) =>
                  widget is SelectableText &&
                  (widget.data ?? '').contains('Содержимое отчёта библиотеки'),
            )
            .evaluate()
            .isNotEmpty,
        reason: 'Текст предпросмотра не загрузился',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('file-preview-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('file-preview-dialog')),
        findsNothing,
      );

      await _dismissSnackBar(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('пустое состояние и ошибка загрузки с «Повторить»', (
      tester,
    ) async {
      _setSurface(tester, const Size(800, 1000));
      final db = AppDatabase.memory();
      addTearDown(() async {
        await tester.runAsync(db.close);
      });
      // Пустая база: пустое состояние без фильтров.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWith((ref) async => db)],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              splashFactory: NoSplash.splashFactory,
            ),
            home: const LibraryScreen(),
          ),
        ),
      );
      await _waitForText(tester, 'Файлов пока нет');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // Ошибка загрузки: ErrorState с кнопкой «Повторить».
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWith(
              (ref) async => throw StateError('db unavailable'),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              splashFactory: NoSplash.splashFactory,
            ),
            home: const LibraryScreen(),
          ),
        ),
      );
      await _waitForText(tester, 'Не удалось загрузить библиотеку');
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.textContaining('db unavailable'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
