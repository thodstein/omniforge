import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/image_tools/image_tools_screen.dart';
import 'package:omniforge/features/scanner/scanner_screen.dart';
import 'package:path/path.dart' as p;

import '../support/fake_image_engine.dart';

class _ImageToolsHarness {
  _ImageToolsHarness(this.sandbox, this.db, this.tempManager, this.engine);

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final FakeImageEngine engine;

  static Future<_ImageToolsHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_it_test_');
    return _ImageToolsHarness(
      sandbox,
      AppDatabase.memory(),
      TempFileManager(Directory(p.join(sandbox.path, 'temp'))),
      FakeImageEngine(),
    );
  }

  Future<File> file(
    String name, {
    List<int> bytes = const <int>[1, 2, 3],
  }) async {
    final target = File(p.join(sandbox.path, name));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
    return target;
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWith((ref) async => db),
        tempFileManagerProvider.overrideWithValue(tempManager),
        imageEngineProvider.overrideWithValue(engine),
      ],
      child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  }
}

Future<List<Job>> _waitForJobs(
  WidgetTester tester,
  AppDatabase db,
  bool Function(List<Job> jobs) predicate, {
  String reason = 'задания не завершились',
}) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    await tester.pump(const Duration(milliseconds: 2));
    final jobs = await tester.runAsync(() => db.recentJobs()) ?? const <Job>[];
    if (predicate(jobs)) return jobs;
  }
  final jobs = await tester.runAsync(() => db.recentJobs()) ?? const <Job>[];
  fail('$reason: ${jobs.map((j) => '${j.id}:${j.status}').join(', ')}');
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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

Future<void> _selectDropdown(
  WidgetTester tester,
  String label,
  String optionText,
) async {
  final dropdown = _dropdown(label);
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
  group('ImageToolsScreen', () {
    testWidgets('пустое состояние: подсказка и неактивная кнопка запуска', (
      tester,
    ) async {
      _setSurface(tester, const Size(430, 1000));
      final harness = await tester.runAsync(_ImageToolsHarness.create);
      final h = harness!;
      await tester.pumpWidget(h.app(const ImageToolsScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Файлов выбрано: 0'), findsOneWidget);
      expect(find.text('Добавьте изображения для обработки'), findsOneWidget);
      expect(
        find.textContaining('Исходные файлы не изменяются'),
        findsOneWidget,
      );
      expect(find.text('Добавить изображения'), findsOneWidget);
      expect(find.text('Добавить папку'), findsOneWidget);
      final runLabel = find.text('Запустить обработку (0)');
      expect(runLabel, findsOneWidget);
      final runButton = tester.widget<FilledButton>(
        find.ancestor(of: runLabel, matching: find.byType(FilledButton)),
      );
      expect(runButton.onPressed, isNull);
      expect(
        find.textContaining('Движок обработки изображений недоступен'),
        findsNothing,
      );

      await h.dispose(tester);
    });

    testWidgets(
      'сжатие: список файлов, постановка в очередь и готовые результаты',
      (tester) async {
        _setSurface(tester, const Size(480, 1200));
        final h = (await tester.runAsync(_ImageToolsHarness.create))!;
        final first = await tester.runAsync(
          () => h.file('first.png', bytes: <int>[1, 2, 3]),
        );
        final second = await tester.runAsync(
          () => h.file('second.png', bytes: <int>[4, 5]),
        );

        await tester.pumpWidget(
          h.app(
            ImageToolsScreen(initialFiles: <String>[first!.path, second!.path]),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Файлов выбрано: 2'), findsOneWidget);
        expect(find.text('first.png'), findsOneWidget);
        expect(find.text('second.png'), findsOneWidget);

        final runLabel = find.text('Запустить обработку (2)');
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(runLabel);
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump();

        final jobs = await _waitForJobs(
          tester,
          h.db,
          (items) =>
              items.length == 2 &&
              items.every((job) => job.status == JobStatus.done),
        );
        await tester.pumpAndSettle();

        expect(jobs.map((job) => job.kind).toSet(), <String>{'image.toSize'});
        for (final job in jobs) {
          final input = jsonDecode(job.inputJson) as Map<String, dynamic>;
          expect(input['maxBytes'], 500 * 1024);
          expect(input['format'], 'jpg');
          expect(job.bytesOut, greaterThan(0));
        }
        expect(find.text('Задач добавлено: 2'), findsOneWidget);
        final output1 = File(p.join(h.sandbox.path, 'first_compressed.jpg'));
        final output2 = File(p.join(h.sandbox.path, 'second_compressed.jpg'));
        expect(output1.existsSync(), isTrue);
        expect(output2.existsSync(), isTrue);
        expect(output1.lengthSync(), lessThanOrEqualTo(500 * 1024));
        expect(first.readAsBytesSync(), <int>[1, 2, 3]);
        expect(second.readAsBytesSync(), <int>[4, 5]);
        expect(h.tempManager.rootDir.listSync(), isEmpty);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await h.dispose(tester);
      },
    );

    testWidgets('валидация параметров и запуск изменения размера', (
      tester,
    ) async {
      _setSurface(tester, const Size(480, 1300));
      final h = (await tester.runAsync(_ImageToolsHarness.create))!;
      final source = await tester.runAsync(() => h.file('photo.jpg'));

      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source!.path])),
      );
      await tester.pumpAndSettle();

      final targetSizeField = _field('Целевой размер');
      await tester.enterText(targetSizeField, '0');
      final runLabel = find.text('Запустить обработку (1)');
      await tester.ensureVisible(runLabel);
      await tester.pumpAndSettle();
      await tester.tap(runLabel);
      await tester.pumpAndSettle();
      expect(
        find.text('Укажите корректный целевой размер (не меньше 1 КБ)'),
        findsOneWidget,
      );
      expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      final resizeChip = find.text('Изменить размер');
      await tester.ensureVisible(resizeChip);
      await tester.pumpAndSettle();
      await tester.tap(resizeChip);
      await tester.pumpAndSettle();

      await tester.ensureVisible(runLabel);
      await tester.pumpAndSettle();
      await tester.tap(runLabel);
      await tester.pumpAndSettle();
      expect(
        find.text('Укажите ширину и/или высоту больше нуля'),
        findsOneWidget,
      );
      expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await tester.enterText(_field('Ширина, px'), '320');
      await tester.ensureVisible(runLabel);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(runLabel);
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.pump();
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      final input = jsonDecode(jobs.single.inputJson) as Map<String, dynamic>;
      expect(jobs.single.kind, 'image.resize');
      expect(input['width'], 320);
      expect(input['mode'], 'fit');
      expect(find.text('Задач добавлено: 1'), findsOneWidget);
      final output = File(p.join(h.sandbox.path, 'photo_resized.jpg'));
      expect(output.existsSync(), isTrue);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await h.dispose(tester);
    });

    testWidgets(
      'изменение размера: longSide/shortSide, подсказка и валидация',
      (tester) async {
        const l10n = AppLocalizations(AppLocalizations.russian);
        _setSurface(tester, const Size(480, 1400));
        final h = (await tester.runAsync(_ImageToolsHarness.create))!;
        final source = await tester.runAsync(() => h.file('photo.jpg'));

        await tester.pumpWidget(
          h.app(ImageToolsScreen(initialFiles: <String>[source!.path])),
        );
        await tester.pumpAndSettle();

        final resizeChip = find.text('Изменить размер');
        await tester.ensureVisible(resizeChip);
        await tester.pumpAndSettle();
        await tester.tap(resizeChip);
        await tester.pumpAndSettle();

        await _selectDropdown(
          tester,
          l10n.tr('imageTools.resizeMode'),
          l10n.tr('imageTools.resize.longSide'),
        );
        expect(find.text(l10n.tr('imageTools.resizeSideHint')), findsOneWidget);

        final runLabel = find.text('Запустить обработку (1)');
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.tap(runLabel);
        await tester.pumpAndSettle();
        expect(find.text(l10n.tr('imageTools.resizeNeedSide')), findsOneWidget);
        expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await tester.enterText(_field('Ширина, px'), '320');
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(runLabel);
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump();
        final longJobs = await _waitForJobs(
          tester,
          h.db,
          (items) => items.length == 1 && items.single.status == JobStatus.done,
        );
        await tester.pumpAndSettle();
        final longInput =
            jsonDecode(longJobs.single.inputJson) as Map<String, dynamic>;
        expect(longJobs.single.kind, 'image.resize');
        expect(longInput['mode'], 'longSide');
        expect(longInput['width'], 320);
        expect(longInput.containsKey('percent'), isFalse);
        final longCall = h.engine.calls.lastWhere(
          (call) => call['operation'] == 'resize',
        );
        expect(longCall['mode'], 'longSide');
        expect(longCall['width'], 320);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await _selectDropdown(
          tester,
          l10n.tr('imageTools.resizeMode'),
          l10n.tr('imageTools.resize.shortSide'),
        );
        await tester.enterText(
          _field(l10n.tr('imageTools.scalePercent')),
          '50',
        );
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.tap(runLabel);
        await tester.pumpAndSettle();
        expect(find.text(l10n.tr('imageTools.resizeNeedSide')), findsOneWidget);
        expect(await tester.runAsync(() => h.db.recentJobs()), hasLength(1));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await tester.enterText(_field(l10n.tr('imageTools.scalePercent')), '');
        await tester.enterText(_field('Ширина, px'), '');
        await tester.enterText(_field('Высота, px'), '150');
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(runLabel);
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump();
        final shortJobs = await _waitForJobs(
          tester,
          h.db,
          (items) => items.length == 2 && items.first.status == JobStatus.done,
        );
        await tester.pumpAndSettle();
        final shortJob = shortJobs.first;
        final shortInput =
            jsonDecode(shortJob.inputJson) as Map<String, dynamic>;
        expect(shortInput['mode'], 'shortSide');
        expect(shortInput['height'], 150);
        expect(shortInput.containsKey('width'), isFalse);
        final shortCall = h.engine.calls.lastWhere(
          (call) => call['operation'] == 'resize',
        );
        expect(shortCall['mode'], 'shortSide');
        expect(shortCall['height'], 150);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await h.dispose(tester);
      },
    );

    testWidgets(
      'метаданные: просмотр, экспорт JSON, редактирование EXIF и удаление GPS',
      (tester) async {
        _setSurface(tester, const Size(900, 1200));
        final h = (await tester.runAsync(_ImageToolsHarness.create))!;
        final source = await tester.runAsync(() => h.file('sample.jpg'));

        await tester.pumpWidget(
          h.app(ImageToolsScreen(initialFiles: <String>[source!.path])),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('sample.jpg'));
        await tester.pumpAndSettle();
        expect(find.text('Метаданные: sample.jpg'), findsOneWidget);
        expect(
          find.text(
            'Обнаружены GPS-координаты — рекомендуется удалить метаданные перед отправкой файла.',
          ),
          findsOneWidget,
        );
        expect(find.text('exif:Artist'), findsOneWidget);
        expect(find.text('Test Author'), findsOneWidget);
        expect(find.text('Теги (6)'), findsOneWidget);

        final exported = File(p.join(h.sandbox.path, 'sample_metadata.json'));
        await tester.runAsync(() async {
          await tester.tap(find.text('Экспорт JSON'));
        });
        await tester.pump();
        for (
          var attempt = 0;
          attempt < 25 && !exported.existsSync();
          attempt++
        ) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump(const Duration(milliseconds: 10));
        }
        await tester.pumpAndSettle();
        expect(exported.existsSync(), isTrue);
        final exportedJson =
            jsonDecode(exported.readAsStringSync()) as Map<String, dynamic>;
        expect(exportedJson['format'], 'JPEG');
        expect(exportedJson['width'], 640);
        expect(exportedJson['has_gps'], isTrue);
        expect(
          (exportedJson['metadata'] as Map<String, dynamic>)['exif:Artist'],
          'Test Author',
        );
        expect(find.textContaining('Метаданные сохранены:'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        await tester.tap(find.text('sample.jpg'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Редактировать EXIF'));
        await tester.pumpAndSettle();
        expect(find.text('Редактирование EXIF: sample.jpg'), findsOneWidget);
        final artistField = _field('Автор');
        expect(
          tester.widget<TextField>(artistField).controller!.text,
          'Test Author',
        );
        await tester.enterText(artistField, 'Новый автор');
        await tester.tap(find.text('Удалить GPS-координаты'));
        await tester.pump();
        await tester.tap(find.text('Сохранить').last);
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        await tester.pumpAndSettle();

        final jobs = await _waitForJobs(
          tester,
          h.db,
          (items) => items.length == 1 && items.single.status == JobStatus.done,
        );
        await tester.pumpAndSettle();
        expect(jobs.single.kind, 'image.updateMetadata');
        final input = jsonDecode(jobs.single.inputJson) as Map<String, dynamic>;
        expect(input['artist'], 'Новый автор');
        expect(input['removeGps'], isTrue);
        expect(input.containsKey('latitude'), isFalse);
        final metaCall = h.engine.calls.lastWhere(
          (call) => call['operation'] == 'updateMetadata',
        );
        expect(metaCall['artist'], 'Новый автор');
        expect(metaCall['removeGps'], isTrue);
        expect(metaCall['latitude'], isNull);
        expect(
          File(p.join(h.sandbox.path, 'sample_meta.jpg')).existsSync(),
          isTrue,
        );
        expect(find.text('Задач добавлено: 1'), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await h.dispose(tester);
      },
    );

    testWidgets('склейка требует минимум два файла и создаёт задание stitch', (
      tester,
    ) async {
      _setSurface(tester, const Size(900, 1100));
      final h = (await tester.runAsync(_ImageToolsHarness.create))!;
      final first = await tester.runAsync(() => h.file('a.png'));
      final second = await tester.runAsync(() => h.file('b.png'));
      await tester.pumpWidget(
        h.app(
          ImageToolsScreen(initialFiles: <String>[first!.path, second!.path]),
        ),
      );
      await tester.pumpAndSettle();

      final stitchChip = find.text('Склейка');
      await tester.ensureVisible(stitchChip);
      await tester.pumpAndSettle();
      await tester.tap(stitchChip);
      await tester.pumpAndSettle();
      final runLabel = find.text('Запустить обработку (1)');
      await tester.ensureVisible(runLabel);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(runLabel);
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await tester.pump();
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      expect(jobs.single.kind, 'image.stitch');
      final input = jsonDecode(jobs.single.inputJson) as Map<String, dynamic>;
      expect((input['inputs'] as List).length, 2);
      expect(input['horizontal'], isFalse);
      expect(
        File(p.join(h.sandbox.path, 'a_stitched_v.png')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await h.dispose(tester);
    });

    testWidgets('разрезание на сетку и коррекция изображения', (tester) async {
      _setSurface(tester, const Size(900, 1500));
      final h = (await tester.runAsync(_ImageToolsHarness.create))!;
      final source = File(p.join(h.sandbox.path, 'photo.png'));
      await tester.runAsync(() async {
        final image = img.Image(width: 40, height: 20, numChannels: 3);
        for (var y = 0; y < 20; y++) {
          for (var x = 0; x < 40; x++) {
            image.setPixelRgb(x, y, 120, 60, 200);
          }
        }
        await source.writeAsBytes(img.encodePng(image), flush: true);
      });

      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
      );
      await tester.pumpAndSettle();

      final runLabel = find.text('Запустить обработку (1)');
      Future<void> tapRun() async {
        await tester.ensureVisible(runLabel);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(runLabel);
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        await tester.pump();
      }

      // Разрезание: валидация сетки 1×1.
      await tester.tap(find.text('Разрезать'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('Строк'), '1');
      await tester.enterText(_field('Колонок'), '1');
      await tapRun();
      await tester.pumpAndSettle();
      expect(
        find.text('Сетка должна быть от 1×1 до 20×20 (не 1×1).'),
        findsOneWidget,
      );
      expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Корректная сетка 2×2 создаёт 4 фрагмента.
      await tester.enterText(_field('Строк'), '2');
      await tester.enterText(_field('Колонок'), '2');
      await tapRun();
      final splitJobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      expect(splitJobs.single.kind, 'image.split');
      final splitInput =
          jsonDecode(splitJobs.single.inputJson) as Map<String, dynamic>;
      expect(splitInput['rows'], 2);
      expect(splitInput['columns'], 2);
      expect(splitInput['format'], 'keep');
      for (final row in <int>[1, 2]) {
        for (final column in <int>[1, 2]) {
          expect(
            File(p.join(h.sandbox.path, 'photo_split_r${row}_c$column.png'))
                .existsSync(),
            isTrue,
            reason: 'r$row c$column',
          );
        }
      }
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Коррекция: без фильтра и параметров запуск блокируется.
      await tester.tap(find.text('Коррекция и фильтры'));
      await tester.pumpAndSettle();
      await tapRun();
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Выберите фильтр или задайте хотя бы один параметр коррекции.',
        ),
        findsOneWidget,
      );
      expect(await tester.runAsync(() => h.db.recentJobs()), hasLength(1));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await tester.enterText(_field('Яркость (−100…100)'), '15');
      await tapRun();
      final adjustJobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 2 && items.first.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      expect(adjustJobs.first.kind, 'image.adjust');
      final adjustInput =
          jsonDecode(adjustJobs.first.inputJson) as Map<String, dynamic>;
      expect(adjustInput['preset'], 'none');
      expect(adjustInput['brightness'], 15);
      expect(
        File(p.join(h.sandbox.path, 'photo_adjusted.png')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await h.dispose(tester);
    });
  });

  group('ScannerScreen', () {
    testWidgets('на Windows показывает пояснение о версии для Android', (
      tester,
    ) async {
      _setSurface(tester, const Size(430, 900));
      await tester.pumpWidget(const MaterialApp(home: ScannerScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Мобильный сканер'), findsOneWidget);
      expect(
        find.text('Сканер документов доступен в версии для Android'),
        findsOneWidget,
      );
      expect(find.textContaining('функции сканера'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}
