import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/ocr/ocr_models.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/ocr/ocr_tools_screen.dart';
import 'package:omniforge/platform/windows_quick_capture.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

import '../support/fake_image_engine.dart';
import '../support/fake_ocr_engine.dart';
import '../support/fake_pdf_engine.dart';

class _OcrHarness {
  _OcrHarness({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.ocr,
    required this.pdf,
    required this.imageEngine,
    required this.quickCapture,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final FakeOcrEngine ocr;
  final FakePdfEngine pdf;
  final FakeImageEngine imageEngine;
  final WindowsQuickCapture quickCapture;

  static Future<_OcrHarness> create({
    FakeOcrEngine? ocr,
    FakePdfEngine? pdf,
    bool quickSupported = false,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_ocr_ui_');
    return _OcrHarness(
      sandbox: sandbox,
      db: AppDatabase.memory(),
      tempManager: TempFileManager(Directory(p.join(sandbox.path, 'temp'))),
      ocr: ocr ?? FakeOcrEngine(),
      pdf: pdf ?? FakePdfEngine(),
      imageEngine: FakeImageEngine(),
      quickCapture: WindowsQuickCapture(isWindowsOverride: quickSupported),
    );
  }

  Future<File> copyFixture(String name) async {
    final bytes = await File(p.join('test', 'fixtures', 'ocr', name))
        .readAsBytes();
    final target = File(p.join(sandbox.path, name));
    await target.writeAsBytes(bytes, flush: true);
    return target;
  }

  Future<File> writeImage(
    String name,
    img.Image image, {
    bool png = true,
  }) async {
    final target = File(p.join(sandbox.path, name));
    await target.writeAsBytes(
      png ? img.encodePng(image) : img.encodeJpg(image),
      flush: true,
    );
    return target;
  }

  Widget app(Widget child) => ProviderScope(
    overrides: [
      databaseProvider.overrideWith((ref) async => db),
      tempFileManagerProvider.overrideWithValue(tempManager),
      imageEngineProvider.overrideWithValue(imageEngine),
      pdfEngineProvider.overrideWithValue(pdf),
      ocrEngineProvider.overrideWithValue(ocr),
      windowsQuickCaptureProvider.overrideWithValue(quickCapture),
    ],
    child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
  );

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump(const Duration(milliseconds: 50));
    await quickCapture.dispose();
    await db.close();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  }
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpAsync(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
}

Future<void> _waitForCondition(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 150,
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
  int attempts = 150,
}) async {
  for (var i = 0; i < attempts; i++) {
    if (find.text(text).evaluate().isNotEmpty) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail('Текст «$text» не появился');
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

Finder _field(String label) {
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );
}

Future<void> _tapButton(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 40,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    await tester.tap(finder);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
  });
  await tester.pump();
}

Future<void> _sendHotkey(String id) async {
  final call = MethodCall('onHotkey', <String, Object?>{'id': id});
  final data = const StandardMethodCodec().encodeMethodCall(call);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        WindowsQuickCapture.channelName,
        data,
        (ByteData? _) {},
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'OCR-студия: пустое состояние, режимы, неактивная кнопка и Windows-захват',
    (tester) async {
      _setSurface(tester, const Size(480, 3000));
      final h = (await tester.runAsync(_OcrHarness.create))!;
      await tester.pumpWidget(h.app(const OcrToolsScreen()));
      await _pumpAsync(tester);

      expect(find.text('OCR и текст'), findsNWidgets(2));
      expect(find.text('Файлов выбрано: 0'), findsOneWidget);
      expect(find.text('Файлы не выбраны'), findsOneWidget);
      expect(
        find.textContaining('Исходные файлы не изменяются'),
        findsOneWidget,
      );
      final runLabel = find.text('Распознать и сохранить (0)');
      expect(runLabel, findsOneWidget);
      final runButton = tester.widget<FilledButton>(
        find.ancestor(of: runLabel, matching: find.byType(FilledButton)),
      );
      expect(runButton.onPressed, isNull);

      // Быстрый захват на не-Windows показывает пояснение.
      await tester.tap(find.text('Быстрый захват'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('доступен только в версии для Windows'),
        findsWidgets,
      );

      // Поиск по индексу: пустое состояние до запроса.
      await tester.tap(find.text('Поиск по индексу'));
      await tester.pump();
      expect(find.text('Поиск по индексированным документам'), findsOneWidget);
      expect(find.textContaining('Индекс пуст'), findsOneWidget);
      expect(_field('Поисковый запрос'), findsOneWidget);
      expect(find.text('Найти'), findsOneWidget);

      // Дубликаты изображений.
      await tester.tap(find.text('Дубликаты изображений'));
      await tester.pump();
      expect(find.text('Найти дубликаты'), findsOneWidget);
      expect(find.text('Файлы не выбраны'), findsOneWidget);

      // Таблицы: кнопка запуска меняет подпись и остаётся неактивной без файлов.
      await tester.tap(find.text('Таблицы в XLSX/CSV'));
      await tester.pump();
      final tablesLabel = find.text('Извлечь таблицы (0)');
      expect(tablesLabel, findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.ancestor(
                of: tablesLabel,
                matching: find.byType(FilledButton),
              ),
            )
            .onPressed,
        isNull,
      );

      await tester.tap(find.text('Searchable PDF'));
      await tester.pump();
      expect(find.text('Собрать Searchable PDF (0)'), findsOneWidget);
      expect(find.text('Реквизиты (.omniforge.json)'), findsOneWidget);

      await h.dispose(tester);
    },
  );

  testWidgets('OCR-студия: баннер недоступного движка', (tester) async {
    _setSurface(tester, const Size(800, 2400));
    final h = (await tester.runAsync(
      () => _OcrHarness.create(ocr: FakeOcrEngine(installed: false)),
    ))!;
    await tester.pumpWidget(
      h.app(
        OcrToolsScreen(
          initialFiles: <String>[p.join(h.sandbox.path, 'scan.png')],
        ),
      ),
    );
    await _pumpAsync(tester);
    expect(find.text('OCR-движок недоступен'), findsOneWidget);
    expect(find.textContaining('«Распознавание текста»'), findsOneWidget);
    final runLabel = find.text('Распознать и сохранить (1)');
    await tester.ensureVisible(runLabel);
    expect(
      tester
          .widget<FilledButton>(
            find.ancestor(of: runLabel, matching: find.byType(FilledButton)),
          )
          .onPressed,
      isNull,
    );
    await h.dispose(tester);
  });

  testWidgets('OCR-студия: полнотекстовый поиск FTS5', (tester) async {
    _setSurface(tester, const Size(800, 1600));
    final h = (await tester.runAsync(_OcrHarness.create))!;
    await tester.runAsync(() async {
      await h.db.upsertOcrDocument(
        path: p.join(h.sandbox.path, 'dogovor.pdf'),
        text:
            'Договор поставки № 148/24 от 27.12.2026. '
            'ИНН 7707083893, сумма 12 500,00 руб.',
        title: 'dogovor.pdf',
        engine: 'fake_ocr',
        language: 'ru,en',
        pageCount: 1,
      );
    });
    await tester.pumpWidget(h.app(const OcrToolsScreen()));
    await _pumpAsync(tester);

    await tester.tap(find.text('Поиск по индексу'));
    await tester.pump();
    await tester.enterText(_field('Поисковый запрос'), 'договор поставки');
    await _tapButton(tester, find.widgetWithText(FilledButton, 'Найти'));
    await _waitForText(tester, 'Найдено документов: 1');

    expect(find.text('dogovor.pdf'), findsOneWidget);
    expect(find.textContaining('«договор»'), findsOneWidget);
    expect(find.textContaining('dogovor.pdf'), findsWidgets);

    // Пустой запрос даёт пустой результат.
    await tester.enterText(_field('Поисковый запрос'), '   ');
    await _tapButton(tester, find.widgetWithText(FilledButton, 'Найти'));
    await _pumpAsync(tester);
    expect(find.text('Ничего не найдено'), findsOneWidget);
    await h.dispose(tester);
  });

  testWidgets('OCR-студия: валидация и постановка ocr.recognize в очередь', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 2200));
    final h = (await tester.runAsync(_OcrHarness.create))!;
    final source = (await tester.runAsync(
      () => h.copyFixture('mixed_ru_en.png'),
    ))!;
    await tester.pumpWidget(
      h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
    );
    await _pumpAsync(tester);

    expect(find.text('Файлов выбрано: 1'), findsOneWidget);
    expect(find.text('mixed_ru_en.png'), findsOneWidget);

    // Некорректный maxSideLen блокирует запуск.
    await tester.enterText(_field('Макс. сторона изображения, px'), '10');
    final runLabel = find.text('Распознать и сохранить (1)');
    await _tapButton(tester, runLabel);
    expect(find.textContaining('Проверьте параметры'), findsOneWidget);
    expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);

    await tester.enterText(_field('Макс. сторона изображения, px'), '2048');
    await _tapButton(tester, runLabel);
    await _waitForText(tester, 'Заданий добавлено в очередь: 1');
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    final job = jobs.single;
    expect(job.kind, 'ocr.recognize');
    final input = jsonDecode(job.inputJson) as Map<String, dynamic>;
    expect(input['source'], source.path);
    expect(input['language'], 'mixed');
    expect(input['maxSideLen'], 2048);
    expect(input['preprocess'], isFalse);
    expect(input['doAngle'], isFalse);
    expect(input['extractRequisites'], isTrue);
    expect(input['index'], isTrue);
    expect(input['docx'], isFalse);

    final result = jsonDecode(job.outputJson!) as Map<String, dynamic>;
    final outputs = (result['outputs'] as List).cast<String>();
    expect(outputs.any((path) => path.endsWith('_ocr.txt')), isTrue);
    expect(outputs.any((path) => path.endsWith('_ocr.md')), isTrue);
    expect(outputs.any((path) => path.endsWith('.omniforge.json')), isTrue);
    expect(outputs.any((path) => path.endsWith('.docx')), isFalse);
    final txt = await tester.runAsync(
      () => File(p.join(h.sandbox.path, 'mixed_ru_en_ocr.txt')).readAsString(),
    );
    expect(txt, contains('Тестовый текст OCR'));
    expect(
      File(p.join(h.sandbox.path, 'mixed_ru_en.png')).readAsBytesSync(),
      source.readAsBytesSync(),
    );
    expect(h.tempManager.rootDir.listSync(), isEmpty);
    await _pumpAsync(tester);
    await h.dispose(tester);
  });

  testWidgets(
    'OCR-студия: переключатель DOCX включает экспорт <base>_ocr.docx',
    (tester) async {
      _setSurface(tester, const Size(800, 2400));
      final h = (await tester.runAsync(_OcrHarness.create))!;
      final source = (await tester.runAsync(
        () => h.copyFixture('mixed_ru_en.png'),
      ))!;
      await tester.pumpWidget(
        h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
      );
      await _pumpAsync(tester);

      final docxSwitch = find.byKey(const ValueKey<String>('ocr-export-docx'));
      expect(docxSwitch, findsOneWidget);
      await tester.ensureVisible(docxSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(docxSwitch).value, isFalse);
      await tester.tap(docxSwitch);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(docxSwitch).value, isTrue);

      final runLabel = find.text('Распознать и сохранить (1)');
      await _tapButton(tester, runLabel);
      await _waitForText(tester, 'Заданий добавлено в очередь: 1');
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      final job = jobs.single;
      final input = jsonDecode(job.inputJson) as Map<String, dynamic>;
      expect(input['docx'], isTrue);
      final result = jsonDecode(job.outputJson!) as Map<String, dynamic>;
      final outputs = (result['outputs'] as List).cast<String>();
      final docxPath = outputs.firstWhere((path) => path.endsWith('_ocr.docx'));
      expect(p.basename(docxPath), 'mixed_ru_en_ocr.docx');
      final metrics = (result['metrics'] as Map).cast<String, dynamic>();
      expect(metrics['docx'], docxPath);

      final bytes = (await tester.runAsync(
        () => File(docxPath).readAsBytes(),
      ))!;
      expect(bytes.sublist(0, 2), <int>[0x50, 0x4B]);
      final archive = ZipDecoder().decodeBytes(bytes);
      final names = archive.files
          .map((file) => file.name)
          .toList(growable: false);
      expect(
        names,
        containsAll(<String>[
          '[Content_Types].xml',
          '_rels/.rels',
          'word/document.xml',
          'word/styles.xml',
          'word/numbering.xml',
        ]),
      );
      for (final name in names) {
        if (!name.endsWith('.xml') && !name.endsWith('.rels')) continue;
        final part = archive.findFile(name)!;
        final content = utf8.decode(part.readBytes()!);
        xml.XmlDocument.parse(content);
        if (name == 'word/document.xml') {
          expect(content, contains('Тестовый текст OCR'));
        }
      }
      expect(h.tempManager.rootDir.listSync(), isEmpty);
      await _pumpAsync(tester);
      await h.dispose(tester);
    },
  );

  testWidgets('OCR-студия: раскладка текста и игнорируемые области', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 2400));
    final h = (await tester.runAsync(_OcrHarness.create))!;
    final source = (await tester.runAsync(
      () => h.copyFixture('mixed_ru_en.png'),
    ))!;
    await tester.pumpWidget(
      h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
    );
    await _pumpAsync(tester);

    final layoutDropdown = find.byWidgetPredicate(
      (widget) =>
          widget is DropdownButtonFormField<String> &&
          widget.decoration.labelText == 'Раскладка текста',
    );
    expect(layoutDropdown, findsOneWidget);
    await tester.ensureVisible(layoutDropdown);
    await tester.pumpAndSettle();
    await tester.tap(layoutDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Несколько колонок: абзацы').last);
    await tester.pumpAndSettle();

    final topField = find.byKey(const ValueKey<String>('ocr-ignore-top'));
    final regionsField = find.byKey(
      const ValueKey<String>('ocr-ignore-regions'),
    );
    await tester.ensureVisible(topField);
    await tester.pumpAndSettle();
    await tester.enterText(topField, '10');
    await tester.enterText(regionsField, 'not-json');
    await tester.pump();

    final runLabel = find.text('Распознать и сохранить (1)');
    await _tapButton(tester, runLabel);
    await _pumpAsync(tester, rounds: 2);
    expect(
      find.textContaining('Проверьте области игнорирования'),
      findsOneWidget,
    );
    expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.enterText(regionsField, '[[0,0,1,0.1]]');
    await _tapButton(tester, runLabel);
    await _waitForText(tester, 'Заданий добавлено в очередь: 1');
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    final input = jsonDecode(jobs.single.inputJson) as Map<String, dynamic>;
    expect(input['layout'], 'multi_para');
    expect(input['ignoreTopPercent'], 10);
    expect(input['ignoreRegions'], <Map<String, dynamic>>[
      <String, dynamic>{'x0': 0.0, 'y0': 0.0, 'x1': 1.0, 'y1': 0.1},
    ]);
    expect(input.containsKey('ignoreBottomPercent'), isFalse);
    await _pumpAsync(tester);
    await h.dispose(tester);
  });

  testWidgets('OCR-студия: поиск визуальных дубликатов dHash', (tester) async {
    _setSurface(tester, const Size(800, 2200));
    final h = (await tester.runAsync(_OcrHarness.create))!;
    img.Image base() {
      final image = img.Image(width: 64, height: 48, numChannels: 3);
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          final dark = (x > 10 && x < 50) || (y > 12 && y < 36);
          image.setPixelRgb(
            x,
            y,
            dark ? 20 : 240,
            dark ? 30 : 235,
            dark ? 40 : 230,
          );
        }
      }
      return image;
    }

    final a = (await tester.runAsync(() => h.writeImage('dup_a.png', base())))!;
    final b = (await tester.runAsync(() => h.writeImage('dup_b.png', base())))!;
    final other = img.Image(width: 64, height: 48, numChannels: 3);
    img.fill(other, color: img.ColorRgb8(255, 255, 255));
    final c = (await tester.runAsync(() => h.writeImage('unique.png', other)))!;

    await tester.pumpWidget(
      h.app(OcrToolsScreen(initialFiles: <String>[a.path, b.path, c.path])),
    );
    await _pumpAsync(tester);
    await tester.tap(find.text('Дубликаты изображений'));
    await tester.pump();
    final findButton = find.text('Найти дубликаты');
    await _tapButton(tester, findButton, delayMs: 100);
    await _waitForText(tester, 'Групп дубликатов: 1');

    expect(find.text('Группа 1'), findsOneWidget);
    expect(find.text('dup_a.png'), findsNWidgets(2)); // список файлов + группа
    expect(find.text('dup_b.png'), findsNWidgets(2));
    expect(find.text('unique.png'), findsOneWidget);

    // Записи dHash сохранены в file_hashes (phash).
    final statA = a.statSync();
    final hashA = await tester.runAsync(
      () => h.db.cachedHash(
        p.normalize(a.absolute.path),
        size: statA.size,
        mtimeMs: statA.modified.millisecondsSinceEpoch,
      ),
    );
    final statB = b.statSync();
    final hashB = await tester.runAsync(
      () => h.db.cachedHash(
        p.normalize(b.absolute.path),
        size: statB.size,
        mtimeMs: statB.modified.millisecondsSinceEpoch,
      ),
    );
    expect(hashA, isNotNull);
    expect(hashA!.phash, isNotNull);
    expect(hashA.phash, hashB!.phash);
    expect(hashA.phash, hasLength(16));
    await h.dispose(tester);
  });

  testWidgets('OCR-студия: быстрый захват экрана, результат и хоткеи', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 1800));
    const channel = MethodChannel(WindowsQuickCapture.channelName);
    final bmp = img.encodeBmp(img.Image(width: 8, height: 8, numChannels: 3));
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'startRegionCapture':
              return <String, Object?>{
                'cancelled': false,
                'width': 8,
                'height': 8,
                'bytes': bmp,
              };
            case 'configureHotkeys':
              return <String, Object?>{
                'ok': false,
                'error': 1409,
                'failed': 'screenOcr',
                'registered': <String>[],
              };
            case 'clearHotkeys':
              return null;
            case 'ping':
              return <String, Object?>{
                'available': true,
                'platform': 'windows',
              };
          }
          throw MissingPluginException();
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final h = (await tester.runAsync(
      () => _OcrHarness.create(quickSupported: true),
    ))!;
    await tester.pumpWidget(h.app(const OcrToolsScreen()));
    await _pumpAsync(tester);

    await tester.tap(find.text('Быстрый захват'));
    await tester.pumpAndSettle();
    expect(find.text('Распознать область экрана'), findsOneWidget);
    expect(find.text('Распознать из буфера'), findsOneWidget);
    expect(_field('Хоткей Screen OCR'), findsOneWidget);
    expect(_field('Хоткей OCR из буфера'), findsOneWidget);

    final screenButton = find.widgetWithText(
      FilledButton,
      'Распознать область экрана',
    );
    await _tapButton(tester, screenButton, delayMs: 80);
    await _waitForText(tester, 'Результат OCR');
    expect(find.text('Тестовый текст OCR'), findsOneWidget);
    expect(calls, contains('startRegionCapture'));

    expect(
      find.widgetWithText(FilledButton, 'Копировать текст'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, 'Закрыть'));
    await _pumpAsync(tester, rounds: 12);
    await tester.pumpAndSettle();

    // Событие onHotkey запускает захват.
    await tester.runAsync(() => _sendHotkey('screenOcr'));
    await _waitForText(tester, 'Результат OCR');
    expect(find.text('Тестовый текст OCR'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Закрыть'));
    await _pumpAsync(tester, rounds: 12);
    await tester.pumpAndSettle();

    // Ждём завершения фоновой зачистки временного каталога.
    final hotkeyButton = find.widgetWithText(FilledButton, 'Включить хоткеи');
    for (var i = 0; i < 100; i++) {
      if (tester.widget<FilledButton>(hotkeyButton).onPressed != null) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 5));
    }

    // Конфликт хоткея: показываем код ошибки и имя.
    await _tapButton(tester, hotkeyButton);
    await _waitForText(
      tester,
      'Не удалось назначить хоткей Хоткей Screen OCR (код ошибки 1409)',
    );
    expect(find.textContaining('код ошибки 1409'), findsWidgets);
    expect(calls, contains('configureHotkeys'));

    await _tapButton(
      tester,
      find.widgetWithText(OutlinedButton, 'Отключить хоткеи'),
    );
    await _waitForText(tester, 'Горячие клавиши отключены');
    expect(calls, contains('clearHotkeys'));
    await h.dispose(tester);
  });

  testWidgets(
    'OCR-студия: быстрый захват из буфера обмена (изображение и файлы)',
    (tester) async {
      _setSurface(tester, const Size(800, 1800));
      const channel = MethodChannel(WindowsQuickCapture.channelName);
      final clipboardFiles = <String>[];
      var clipboardImage = <String, Object?>{
        'width': 0,
        'height': 0,
        'bytes': <int>[],
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'readClipboardImage':
                return clipboardImage;
              case 'readClipboardFiles':
                return clipboardFiles;
            }
            throw MissingPluginException();
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final h = (await tester.runAsync(
        () => _OcrHarness.create(quickSupported: true),
      ))!;
      final source = (await tester.runAsync(
        () => h.copyFixture('mixed_ru_en.png'),
      ))!;
      h.ocr.resultBuilder = (file, options) => const OcrPageResult(
        width: 200,
        height: 100,
        blocks: <OcrTextBlock>[
          OcrTextBlock(
            text: 'Текст из буфера обмена',
            left: 10,
            top: 10,
            right: 180,
            bottom: 30,
            score: 0.9,
          ),
        ],
      );
      await tester.pumpWidget(h.app(const OcrToolsScreen()));
      await _pumpAsync(tester);

      await tester.tap(find.text('Быстрый захват'));
      await tester.pumpAndSettle();

      // Пустой буфер: сообщение без результата.
      await _tapButton(
        tester,
        find.widgetWithText(FilledButton, 'Распознать из буфера'),
      );
      await _waitForText(
        tester,
        'В буфере нет изображения или файлов изображений',
      );

      // Файл изображения в буфере распознаётся.
      clipboardFiles.add(source.path);
      await _tapButton(
        tester,
        find.widgetWithText(FilledButton, 'Распознать из буфера'),
        delayMs: 80,
      );
      await _waitForText(tester, 'Текст из буфера обмена');
      expect(find.text('Результат OCR'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Закрыть'));
      await _pumpAsync(tester);

      // DIB-изображение в буфере имеет приоритет над файлами.
      final bmp = img.encodeBmp(img.Image(width: 4, height: 4, numChannels: 3));
      clipboardImage = <String, Object?>{'width': 4, 'height': 4, 'bytes': bmp};
      await _tapButton(
        tester,
        find.widgetWithText(FilledButton, 'Распознать из буфера'),
        delayMs: 80,
      );
      await _waitForText(tester, 'Текст из буфера обмена');
      await tester.tap(find.widgetWithText(TextButton, 'Закрыть'));
      await _pumpAsync(tester);
      await _waitForCondition(
        tester,
        () => h.tempManager.rootDir.listSync().isEmpty,
        reason: 'Временный каталог быстрого захвата не очищен',
      );
      await h.dispose(tester);
    },
  );
}
