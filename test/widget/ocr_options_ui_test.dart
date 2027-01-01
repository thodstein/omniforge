import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/ocr/ocr_tools_screen.dart';
import 'package:omniforge/platform/windows_quick_capture.dart';
import 'package:path/path.dart' as p;

import '../support/fake_image_engine.dart';
import '../support/fake_ocr_engine.dart';
import '../support/fake_pdf_engine.dart';

const AppLocalizations _l10n = AppLocalizations(AppLocalizations.russian);

class _OcrOptionsHarness {
  _OcrOptionsHarness({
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

  static Future<_OcrOptionsHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp(
      'omniforge_ocr_options_ui_',
    );
    return _OcrOptionsHarness(
      sandbox: sandbox,
      db: AppDatabase.memory(),
      tempManager: TempFileManager(Directory(p.join(sandbox.path, 'temp'))),
      ocr: FakeOcrEngine(),
      pdf: FakePdfEngine(),
      imageEngine: FakeImageEngine(),
      quickCapture: WindowsQuickCapture(isWindowsOverride: false),
    );
  }

  Future<File> copyFixture(String name, {String? asName}) async {
    final bytes = await File(p.join('test', 'fixtures', 'ocr', name))
        .readAsBytes();
    final target = File(p.join(sandbox.path, asName ?? name));
    await target.writeAsBytes(bytes, flush: true);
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

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  bool containing = false,
  int attempts = 200,
}) async {
  for (var i = 0; i < attempts; i++) {
    final found = containing
        ? find.textContaining(text).evaluate().isNotEmpty
        : find.text(text).evaluate().isNotEmpty;
    if (found) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 10));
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

Future<void> _tapSwitch(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump();
}

Finder _chip(String label) => find.text(label);

Map<String, Object?> _input(Job job) =>
    (jsonDecode(job.inputJson) as Map).cast<String, Object?>();

Map<String, Object?> _result(Job job) {
  final raw = job.outputJson;
  if (raw == null || raw.isEmpty) return const <String, Object?>{};
  final decoded = jsonDecode(raw);
  return decoded is Map
      ? decoded.map((key, value) => MapEntry('$key', value))
      : const <String, Object?>{};
}

Map<String, Object?> _metrics(Job job) {
  final raw = _result(job)['metrics'];
  if (raw is! Map) return const <String, Object?>{};
  return raw.map((key, value) => MapEntry('$key', value));
}

void main() {
  setUp(() {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
  });

  testWidgets(
    'OCR: переключатели страниц и экспорта передаются в ocr.recognize',
    (tester) async {
      _setSurface(tester, const Size(800, 2400));
      final h = (await tester.runAsync(_OcrOptionsHarness.create))!;
      final source = (await tester.runAsync(
        () => h.copyFixture('mixed_ru_en.png'),
      ))!;
      await tester.pumpWidget(
        h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
      );
      await _pumpAsync(tester);

      final forceSwitch = find.byKey(
        const ValueKey<String>('ocr-force-all-pages'),
      );
      final skipSwitch = find.byKey(
        const ValueKey<String>('ocr-skip-text-pages'),
      );
      final jsonlSwitch = find.byKey(
        const ValueKey<String>('ocr-export-jsonl'),
      );
      final txtSwitch = find.byKey(const ValueKey<String>('ocr-txt-per-page'));
      expect(forceSwitch, findsOneWidget);
      expect(skipSwitch, findsOneWidget);
      expect(jsonlSwitch, findsOneWidget);
      expect(txtSwitch, findsOneWidget);
      expect(tester.widget<SwitchListTile>(forceSwitch).value, isFalse);
      expect(tester.widget<SwitchListTile>(skipSwitch).value, isTrue);
      expect(tester.widget<SwitchListTile>(skipSwitch).onChanged, isNotNull);
      expect(tester.widget<SwitchListTile>(jsonlSwitch).value, isFalse);
      expect(tester.widget<SwitchListTile>(txtSwitch).value, isFalse);

      // Включение «все страницы» блокирует переключатель пропуска страниц.
      await _tapSwitch(tester, const ValueKey<String>('ocr-force-all-pages'));
      expect(tester.widget<SwitchListTile>(forceSwitch).value, isTrue);
      expect(tester.widget<SwitchListTile>(skipSwitch).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(skipSwitch).value, isTrue);
      expect(
        find.text(_l10n.tr('ocr.skipPagesWithTextDisabledHint')),
        findsOneWidget,
      );

      await _tapSwitch(tester, const ValueKey<String>('ocr-export-jsonl'));
      expect(tester.widget<SwitchListTile>(jsonlSwitch).value, isTrue);
      await _tapSwitch(tester, const ValueKey<String>('ocr-txt-per-page'));
      expect(tester.widget<SwitchListTile>(txtSwitch).value, isTrue);

      final runLabel = find.text('${_l10n.tr('ocr.action.recognize')} (1)');
      await _tapButton(tester, runLabel);
      await _waitForText(
        tester,
        _l10n.tr('ocr.batchQueued', params: <String, String>{'count': '1'}),
      );
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      final job = jobs.single;
      expect(job.kind, 'ocr.recognize');
      final input = _input(job);
      expect(input['source'], source.path);
      expect(input['forceOcr'], isTrue);
      expect(input['skipPagesWithText'], isTrue);
      expect(input['jsonl'], isTrue);
      expect(input['txtPerFile'], isTrue);
      expect(input['docx'], isFalse);

      final metrics = _metrics(job);
      final jsonlPath = metrics['jsonl'];
      expect(jsonlPath, isA<String>());
      expect(p.basename(jsonlPath! as String), 'mixed_ru_en_ocr.jsonl');
      expect(File(jsonlPath as String).existsSync(), isTrue);
      final jsonlLines = File(jsonlPath)
          .readAsStringSync()
          .trim()
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .toList(growable: false);
      expect(jsonlLines, isNotEmpty);
      final firstLine = jsonDecode(jsonlLines.first) as Map<String, dynamic>;
      expect(firstLine['page'], 1);
      expect(firstLine['text'], contains('Тестовый текст OCR'));
      final perPage = metrics['txt_per_file'];
      expect(perPage, isA<List>());
      final perPagePaths = (perPage! as List).cast<String>();
      expect(perPagePaths, hasLength(1));
      expect(p.basename(perPagePaths.single), 'mixed_ru_en_ocr_p1.txt');
      expect(File(perPagePaths.single).existsSync(), isTrue);
      expect(h.tempManager.rootDir.listSync(), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _pumpAsync(tester);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'OCR: skipPagesWithText=false доходит до ocr.requisites, экспорт только у распознавания',
    (tester) async {
      _setSurface(tester, const Size(800, 2400));
      final h = (await tester.runAsync(_OcrOptionsHarness.create))!;
      final source = (await tester.runAsync(
        () => h.copyFixture('requisites_doc.png'),
      ))!;
      await tester.pumpWidget(
        h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
      );
      await _pumpAsync(tester);

      // В режиме таблиц переключатели страниц есть, экспортных нет.
      await tester.tap(_chip(_l10n.tr('ocr.mode.tables')));
      await tester.pump();
      await _pumpAsync(tester, rounds: 2);
      expect(
        find.byKey(const ValueKey<String>('ocr-force-all-pages')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('ocr-skip-text-pages')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('ocr-export-jsonl')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('ocr-txt-per-page')),
        findsNothing,
      );

      // Режим реквизитов: выключаем пропуск страниц с текстом.
      await tester.tap(_chip(_l10n.tr('ocr.mode.requisites')));
      await tester.pump();
      await _pumpAsync(tester, rounds: 2);
      expect(
        find.byKey(const ValueKey<String>('ocr-export-jsonl')),
        findsNothing,
      );
      final skipSwitch = find.byKey(
        const ValueKey<String>('ocr-skip-text-pages'),
      );
      expect(tester.widget<SwitchListTile>(skipSwitch).value, isTrue);
      await _tapSwitch(tester, const ValueKey<String>('ocr-skip-text-pages'));
      expect(tester.widget<SwitchListTile>(skipSwitch).value, isFalse);

      final runLabel = find.text('${_l10n.tr('ocr.action.requisites')} (1)');
      await _tapButton(tester, runLabel);
      await _waitForText(
        tester,
        _l10n.tr('ocr.batchQueued', params: <String, String>{'count': '1'}),
      );
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      final job = jobs.single;
      expect(job.kind, 'ocr.requisites');
      final input = _input(job);
      expect(input['forceOcr'], isFalse);
      expect(input['skipPagesWithText'], isFalse);
      expect(input.containsKey('jsonl'), isFalse);
      expect(input.containsKey('txtPerFile'), isFalse);
      final outputs = (_result(job)['outputs'] as List).cast<String>();
      expect(outputs, hasLength(1));
      expect(outputs.single, endsWith('.omniforge.json'));
      expect(File(outputs.single).existsSync(), isTrue);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _pumpAsync(tester);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'OCR: Searchable PDF — forceOcr и сводка метрик режима в снекбаре',
    (tester) async {
      _setSurface(tester, const Size(800, 2400));
      final h = (await tester.runAsync(_OcrOptionsHarness.create))!;
      final source = (await tester.runAsync(
        () => h.copyFixture('mixed_ru_en.png'),
      ))!;
      await tester.pumpWidget(
        h.app(OcrToolsScreen(initialFiles: <String>[source.path])),
      );
      await _pumpAsync(tester);

      await tester.tap(_chip(_l10n.tr('ocr.mode.searchable')));
      await tester.pump();
      await _pumpAsync(tester, rounds: 2);

      final forceSwitch = find.byKey(
        const ValueKey<String>('ocr-force-all-pages'),
      );
      final skipSwitch = find.byKey(
        const ValueKey<String>('ocr-skip-text-pages'),
      );
      expect(forceSwitch, findsOneWidget);
      expect(skipSwitch, findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('ocr-export-jsonl')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('ocr-txt-per-page')),
        findsNothing,
      );
      await _tapSwitch(tester, const ValueKey<String>('ocr-force-all-pages'));
      expect(tester.widget<SwitchListTile>(forceSwitch).value, isTrue);
      expect(tester.widget<SwitchListTile>(skipSwitch).onChanged, isNull);

      final runLabel = find.text('${_l10n.tr('ocr.action.searchable')} (1)');
      await _tapButton(tester, runLabel);
      final jobs = await _waitForJobs(
        tester,
        h.db,
        (items) => items.length == 1 && items.single.status == JobStatus.done,
      );
      final job = jobs.single;
      expect(job.kind, 'ocr.searchablePdf');
      final input = _input(job);
      expect(input['forceOcr'], isTrue);
      expect(input['skipPagesWithText'], isTrue);
      expect(input.containsKey('jsonl'), isFalse);
      expect(input.containsKey('txtPerFile'), isFalse);
      final metrics = _metrics(job);
      expect(metrics['searchable_pdf_mode'], 'raster');
      expect(metrics['preserved_pages'], 0);
      expect(metrics['rasterized_pages'], 1);
      expect(metrics['searchablePdfRasterized'], isTrue);

      final expectedSummary = _l10n.tr(
        'ocr.searchable.summary',
        params: <String, String>{
          'mode': _l10n.tr('ocr.searchable.mode.raster'),
          'preserved': '0',
          'rasterized': '1',
        },
      );
      final expectedMessage =
          '$expectedSummary ${_l10n.tr('ocr.searchable.rasterWarning')}';
      await _waitForText(tester, expectedMessage, containing: true);
      expect(find.text(expectedMessage), findsOneWidget);
      expect(h.tempManager.rootDir.listSync(), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _pumpAsync(tester);
      await h.dispose(tester);
    },
  );
}
