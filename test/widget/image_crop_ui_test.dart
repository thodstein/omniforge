import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide ImageInfo;
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/engines/image/image_engine.dart';
import 'package:omniforge/features/image_tools/image_tools_screen.dart';
import 'package:path/path.dart' as p;

import '../support/fake_image_engine.dart';

const AppLocalizations _l10n = AppLocalizations(AppLocalizations.russian);

class _CropHarness {
  _CropHarness(this.sandbox, this.db, this.tempManager, this.engine);

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final FakeImageEngine engine;

  static Future<_CropHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_crop_ui_');
    return _CropHarness(
      sandbox,
      AppDatabase.memory(),
      TempFileManager(Directory(p.join(sandbox.path, 'temp'))),
      FakeImageEngine(),
    );
  }

  Future<File> file(String name) async {
    final target = File(p.join(sandbox.path, name));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(const <int>[1, 2, 3]);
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
      await db.close();
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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

Finder _modeChip(ImageToolMode mode) =>
    find.byKey(ValueKey<String>('image-tools-mode-${mode.name}'));

Finder _runButtonFinder() =>
    find.byKey(const ValueKey<String>('image-tools-run'));

FilledButton _runButton(WidgetTester tester) =>
    tester.widget<FilledButton>(_runButtonFinder());

Future<void> _selectMode(WidgetTester tester, ImageToolMode mode) async {
  final chip = _modeChip(mode);
  await tester.ensureVisible(chip);
  await tester.pumpAndSettle();
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

Future<void> _tapRun(WidgetTester tester) async {
  final run = _runButtonFinder();
  await tester.ensureVisible(run);
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    await tester.tap(run);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  });
  await tester.pump();
}

Future<void> _enter(WidgetTester tester, Finder finder, String text) async {
  await tester.ensureVisible(finder);
  await tester.enterText(finder, text);
  await tester.pump();
}

Map<String, dynamic> _input(Job job) =>
    jsonDecode(job.inputJson) as Map<String, dynamic>;

void main() {
  testWidgets('обрезка: проценты, валидация и задание image.crop', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1800));
    final h = (await tester.runAsync(_CropHarness.create))!;
    final source = (await tester.runAsync(() => h.file('photo.png')))!;

    await tester.pumpWidget(
      h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
    );
    await tester.pumpAndSettle();

    await _selectMode(tester, ImageToolMode.crop);

    final xField = find.byKey(const ValueKey<String>('image-tools-crop-x'));
    final yField = find.byKey(const ValueKey<String>('image-tools-crop-y'));
    final widthField = find.byKey(
      const ValueKey<String>('image-tools-crop-width'),
    );
    final heightField = find.byKey(
      const ValueKey<String>('image-tools-crop-height'),
    );
    final preview = find.byKey(
      const ValueKey<String>('image-tools-crop-preview'),
    );

    expect(xField, findsOneWidget);
    expect(yField, findsOneWidget);
    expect(widthField, findsOneWidget);
    expect(heightField, findsOneWidget);
    expect(tester.widget<TextField>(xField).controller!.text, '0');
    expect(tester.widget<TextField>(yField).controller!.text, '0');
    expect(tester.widget<TextField>(widthField).controller!.text, '100');
    expect(tester.widget<TextField>(heightField).controller!.text, '100');
    expect(preview, findsOneWidget);
    expect(_runButton(tester).onPressed, isNotNull);

    // X + ширина > 100 — кнопка запуска заблокирована, задания не ставятся.
    await _enter(tester, xField, '60');
    await _enter(tester, widthField, '50');
    expect(find.text(_l10n.tr('imageTools.crop.invalid')), findsOneWidget);
    expect(preview, findsNothing);
    expect(_runButton(tester).onPressed, isNull);
    await tester.tap(_runButtonFinder());
    await tester.pump();
    expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);

    // Нулевая ширина и нечисловое значение также блокируют запуск.
    await _enter(tester, xField, '0');
    await _enter(tester, widthField, '0');
    expect(_runButton(tester).onPressed, isNull);
    await _enter(tester, widthField, 'abc');
    expect(tester.widget<TextField>(widthField).controller!.text, isEmpty);
    expect(_runButton(tester).onPressed, isNull);
    expect(find.text(_l10n.tr('imageTools.crop.invalid')), findsOneWidget);

    // Y + высота > 100 тоже отклоняется.
    await _enter(tester, widthField, '50');
    await _enter(tester, yField, '70');
    await _enter(tester, heightField, '40');
    expect(_runButton(tester).onPressed, isNull);
    expect(find.text(_l10n.tr('imageTools.crop.invalid')), findsOneWidget);

    // Корректный прямоугольник: 25 % X, 10 % Y, 50 % ширины, 40 % высоты
    // от 640×480 → x=160, y=48, width=320, height=192.
    await _enter(tester, xField, '25');
    await _enter(tester, yField, '10');
    await _enter(tester, widthField, '50');
    await _enter(tester, heightField, '40');
    expect(find.text(_l10n.tr('imageTools.crop.invalid')), findsNothing);
    expect(preview, findsOneWidget);
    expect(_runButton(tester).onPressed, isNotNull);
    expect(
      find.text(
        _l10n.tr(
          'imageTools.crop.preview',
          params: <String, String>{
            'x': '25',
            'y': '10',
            'width': '50',
            'height': '40',
          },
        ),
      ),
      findsOneWidget,
    );

    await _tapRun(tester);
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    await tester.pumpAndSettle();
    final job = jobs.single;
    expect(job.kind, 'image.crop');
    final input = _input(job);
    expect(input['source'], source.path);
    expect(input['x'], 160);
    expect(input['y'], 48);
    expect(input['width'], 320);
    expect(input['height'], 192);
    expect(input.containsKey('outputDir'), isFalse);
    final call = h.engine.calls.lastWhere((c) => c['operation'] == 'crop');
    expect(call['width'], 320);
    expect(call['height'], 192);
    expect(call['x'], 160);
    expect(call['y'], 48);
    final output = File(p.join(h.sandbox.path, 'photo_cropped.png'));
    expect(output.existsSync(), isTrue);
    expect(source.readAsBytesSync(), <int>[1, 2, 3]);
    expect(
      find.text(_l10n.tr('imageTools.enqueued', params: {'count': '1'})),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await h.dispose(tester);
  });

  testWidgets(
    'обрезка: значения по умолчанию и пересчёт процентов по размерам изображения',
    (tester) async {
      _setSurface(tester, const Size(900, 1800));
      final h = (await tester.runAsync(_CropHarness.create))!;
      h.engine.identifyInfo = const ImageInfo(
        format: 'PNG',
        width: 200,
        height: 100,
        depth: 8,
        colorspace: 'sRGB',
        metadata: <String, String>{},
      );
      final source = (await tester.runAsync(() => h.file('small.png')))!;

      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
      );
      await tester.pumpAndSettle();
      await _selectMode(tester, ImageToolMode.crop);

      // Значения по умолчанию 0/0/100/100 → всё изображение 200×100.
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      var jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      final fullInput = _input(jobs.single);
      expect(jobs.single.kind, 'image.crop');
      expect(fullInput['x'], 0);
      expect(fullInput['y'], 0);
      expect(fullInput['width'], 200);
      expect(fullInput['height'], 100);
      expect(
        File(p.join(h.sandbox.path, 'small_cropped.png')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // 10 % X, 20 % Y, 30 % ширины, 40 % высоты → 20/20/60/40.
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-x')),
        '10',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-y')),
        '20',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-width')),
        '30',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-height')),
        '40',
      );
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 2 &&
            items.every((job) => job.status == JobStatus.done),
      );
      await tester.pumpAndSettle();
      jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      final partJob = jobs.firstWhere((job) => _input(job)['width'] == 60);
      final partInput = _input(partJob);
      expect(partInput['x'], 20);
      expect(partInput['y'], 20);
      expect(partInput['width'], 60);
      expect(partInput['height'], 40);
      expect(
        File(p.join(h.sandbox.path, 'small_cropped_2.png')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await h.dispose(tester);
    },
  );

  testWidgets(
    'обрезка: EXIF-ориентация 6 учитывается при пересчёте процентов',
    (tester) async {
      _setSurface(tester, const Size(900, 1800));
      final h = (await tester.runAsync(_CropHarness.create))!;
      h.engine.identifyInfo = const ImageInfo(
        format: 'JPEG',
        width: 640,
        height: 480,
        depth: 8,
        colorspace: 'sRGB',
        metadata: <String, String>{'exif:Orientation': '6'},
      );
      final source = (await tester.runAsync(() => h.file('oriented.jpg')))!;
      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
      );
      await tester.pumpAndSettle();
      await _selectMode(tester, ImageToolMode.crop);

      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-x')),
        '25',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-y')),
        '10',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-width')),
        '50',
      );
      await _enter(
        tester,
        find.byKey(const ValueKey<String>('image-tools-crop-height')),
        '40',
      );
      await _tapRun(tester);
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      final input = _input(jobs.single);
      // После ориентации кадр 480×640 → x=120, y=64, width=240, height=256.
      expect(input['x'], 120);
      expect(input['y'], 64);
      expect(input['width'], 240);
      expect(input['height'], 256);
      expect(
        File(p.join(h.sandbox.path, 'oriented_cropped.jpg')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await h.dispose(tester);
    },
  );

  testWidgets(
    'поворот: 90/180/270, свой угол, валидация и задание image.rotate',
    (tester) async {
      _setSurface(tester, const Size(900, 1800));
      final h = (await tester.runAsync(_CropHarness.create))!;
      final source = (await tester.runAsync(() => h.file('turn.jpg')))!;

      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
      );
      await tester.pumpAndSettle();
      await _selectMode(tester, ImageToolMode.rotate);

      final chip90 = find.byKey(
        const ValueKey<String>('image-tools-rotate-90'),
      );
      final chip180 = find.byKey(
        const ValueKey<String>('image-tools-rotate-180'),
      );
      final chip270 = find.byKey(
        const ValueKey<String>('image-tools-rotate-270'),
      );
      final customField = find.byKey(
        const ValueKey<String>('image-tools-rotate-custom'),
      );
      expect(tester.widget<ChoiceChip>(chip90).selected, isTrue);
      expect(tester.widget<ChoiceChip>(chip180).selected, isFalse);
      expect(tester.widget<ChoiceChip>(chip270).selected, isFalse);
      expect(_runButton(tester).onPressed, isNotNull);

      // 90° по умолчанию.
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      await tester.pumpAndSettle();
      var jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      expect(jobs.single.kind, 'image.rotate');
      expect(_input(jobs.single)['degrees'], 90);
      expect(
        File(p.join(h.sandbox.path, 'turn_rotated_90.jpg')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // 180°.
      await tester.tap(chip180);
      await tester.pump();
      expect(tester.widget<ChoiceChip>(chip180).selected, isTrue);
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 2 &&
            items.every((job) => job.status == JobStatus.done),
      );
      await tester.pumpAndSettle();
      jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      final job180 = jobs.firstWhere((job) => _input(job)['degrees'] == 180);
      expect(job180.kind, 'image.rotate');
      expect(
        File(p.join(h.sandbox.path, 'turn_rotated_180.jpg')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // 270° из селектора.
      await tester.tap(chip270);
      await tester.pump();
      expect(tester.widget<ChoiceChip>(chip270).selected, isTrue);
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 3 &&
            items.every((job) => job.status == JobStatus.done),
      );
      await tester.pumpAndSettle();
      jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      final job270 = jobs.firstWhere((job) => _input(job)['degrees'] == 270);
      expect(job270.kind, 'image.rotate');
      expect(
        File(p.join(h.sandbox.path, 'turn_rotated_270.jpg')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Свой угол −90: обработчик нормализует его до 270.
      await _enter(tester, customField, '-90');
      expect(_runButton(tester).onPressed, isNotNull);
      await _tapRun(tester);
      await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 4 &&
            items.every((job) => job.status == JobStatus.done),
      );
      await tester.pumpAndSettle();
      jobs = await tester.runAsync(() => h.db.recentJobs()) ?? <Job>[];
      final customJob = jobs.firstWhere((job) => _input(job)['degrees'] == -90);
      expect(customJob.kind, 'image.rotate');
      final turnCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'rotate',
      );
      expect(turnCall['degrees'], 270);
      expect(
        File(p.join(h.sandbox.path, 'turn_rotated_270_2.jpg')).existsSync(),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Недопустимый угол: ошибка и заблокированная кнопка.
      await _enter(tester, customField, '400');
      expect(find.text(_l10n.tr('imageTools.rotate.invalid')), findsOneWidget);
      expect(_runButton(tester).onPressed, isNull);
      await tester.tap(_runButtonFinder());
      await tester.pump();
      expect(await tester.runAsync(() => h.db.recentJobs()), hasLength(4));

      await _enter(tester, customField, '-400');
      expect(find.text(_l10n.tr('imageTools.rotate.invalid')), findsOneWidget);
      expect(_runButton(tester).onPressed, isNull);

      // Пустое поле возвращает угол выбранного сегмента (270°).
      await _enter(tester, customField, '');
      expect(find.text(_l10n.tr('imageTools.rotate.invalid')), findsNothing);
      expect(_runButton(tester).onPressed, isNotNull);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'режимы изображений: 11 режимов без переполнения при 430 px и масштабе 2.0',
    (tester) async {
      _setSurface(tester, const Size(430, 1000));
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = (await tester.runAsync(_CropHarness.create))!;
      final source = (await tester.runAsync(() => h.file('big.png')))!;

      await tester.pumpWidget(
        h.app(ImageToolsScreen(initialFiles: <String>[source.path])),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final mode in ImageToolMode.values) {
        expect(
          _modeChip(mode),
          findsOneWidget,
          reason: 'Нет режима ${mode.name}',
        );
      }

      final cropChip = _modeChip(ImageToolMode.crop);
      await tester.ensureVisible(cropChip);
      await tester.pumpAndSettle();
      await tester.tap(cropChip);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('image-tools-crop-preview')),
        findsOneWidget,
      );

      final rotateChip = _modeChip(ImageToolMode.rotate);
      await tester.ensureVisible(rotateChip);
      await tester.pumpAndSettle();
      await tester.tap(rotateChip);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('image-tools-rotate-custom')),
        findsOneWidget,
      );
      await h.dispose(tester);
    },
  );
}
