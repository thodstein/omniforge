import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show ByteData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/l10n/strings_ru.dart' show kStringsRu;
import 'package:omniforge/core/pdf/pdf_overlay_builder.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/security/auth_service.dart';
import 'package:omniforge/core/security/secure_cards_service.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/storage/key_store.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';
import 'package:omniforge/features/pdf_tools/pdf_tools_screen.dart';
import 'package:omniforge/features/pdf_tools/secure_cards_screen.dart';
import 'package:path/path.dart' as p;

import '../support/fake_pdf_engine.dart';

class _NoBiometrics implements BiometricAuthenticator {
  const _NoBiometrics();

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability.unsupported();

  @override
  Future<bool> authenticate(String reason) async => false;
}

class _PdfHarness {
  _PdfHarness._({
    required this.sandbox,
    required this.db,
    required this.tempManager,
    required this.engine,
    required this.cards,
    required this.keyStore,
    required this.auth,
    required this.outputDir,
  });

  final Directory sandbox;
  final AppDatabase db;
  final TempFileManager tempManager;
  final FakePdfEngine engine;
  final SecureCardsService cards;
  final InMemoryKeyStore keyStore;
  final AuthService auth;
  final Directory outputDir;

  static Future<_PdfHarness> create({FakePdfEngine? engine}) async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_pdf_ui_');
    final db = AppDatabase.memory();
    final keyStore = InMemoryKeyStore();
    final auth = AuthService(
      keyStore: keyStore,
      biometrics: const _NoBiometrics(),
    );
    final outputDir = Directory(p.join(sandbox.path, 'out'))
      ..createSync(recursive: true);
    return _PdfHarness._(
      sandbox: sandbox,
      db: db,
      tempManager: TempFileManager(Directory(p.join(sandbox.path, 'temp'))),
      engine: engine ?? FakePdfEngine(),
      cards: SecureCardsService(database: db, authService: auth),
      keyStore: keyStore,
      auth: auth,
      outputDir: outputDir,
    );
  }

  Future<File> file(String name, {int size = 1024}) async {
    final target = File(p.join(sandbox.path, name));
    await target.parent.create(recursive: true);
    final bytes = List<int>.generate(size, (index) => index % 251);
    await target.writeAsBytes(bytes);
    return target;
  }

  Widget app(Widget child) => ProviderScope(
    overrides: [
      databaseProvider.overrideWith((ref) async => db),
      tempFileManagerProvider.overrideWithValue(tempManager),
      pdfEngineProvider.overrideWithValue(engine),
      secureCardsServiceProvider.overrideWith((ref) async => cards),
      keyStoreProvider.overrideWithValue(keyStore),
      authServiceProvider.overrideWithValue(auth),
    ],
    child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
  );

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump(const Duration(milliseconds: 50));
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

Future<void> _tapAsync(
  WidgetTester tester,
  Finder finder, {
  int delayMs = 80,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(finder);
    await Future<void>.delayed(Duration(milliseconds: delayMs));
  });
  await tester.pump();
}

Future<void> _pumpAsync(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
}

Future<void> _clearSnack(WidgetTester tester) async {
  for (final element in find.byType(ScaffoldMessenger).evaluate()) {
    final state = (element as StatefulElement).state;
    if (state is ScaffoldMessengerState) {
      state.removeCurrentSnackBar();
    }
  }
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
}

Future<void> _tapTool(WidgetTester tester, String title) async {
  final finder = find.text(title);
  if (finder.evaluate().isEmpty) {
    final sidebar = find.byType(ListView).first;
    final scrollable = find
        .descendant(of: sidebar, matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(finder, 120, scrollable: scrollable);
    }
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<List<Job>> _waitForJobs(
  WidgetTester tester,
  AppDatabase db,
  bool Function(List<Job> jobs) predicate, {
  int attempts = 300,
  String reason = 'задания не завершились',
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 8));
    });
    await tester.pump(const Duration(milliseconds: 3));
    final jobs = await tester.runAsync(() => db.recentJobs()) ?? const <Job>[];
    if (predicate(jobs)) return jobs;
  }
  final jobs = await tester.runAsync(() => db.recentJobs()) ?? const <Job>[];
  fail(
    '$reason: ${jobs.map((j) => '${j.id}:${j.kind}:${j.status}').join(', ')}',
  );
}

String _keyText(WidgetTester tester, String key) {
  final field = tester.widget<TextField>(find.byKey(ValueKey<String>(key)));
  return field.controller?.text ?? '';
}

Map<String, Object?> _metrics(Job job) {
  final decoded = jsonDecode(job.outputJson ?? '{}') as Map<String, dynamic>;
  return (decoded['metrics'] as Map?)?.cast<String, Object?>() ??
      const <String, Object?>{};
}

List<String> _outputs(Job job) {
  final decoded = jsonDecode(job.outputJson ?? '{}') as Map<String, dynamic>;
  return ((decoded['outputs'] as List?) ?? const <dynamic>[])
      .map((item) => '$item')
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    PdfFonts.loader = (asset) async =>
        ByteData.sublistView(await File(asset).readAsBytes());
    PdfFonts.resetCache();
  });

  testWidgets(
    'объединение, сжатие с целью, шифрование, разбиение и снятие пароля',
    (tester) async {
      _setSurface(tester, const Size(1400, 1200));
      final h = (await tester.runAsync(() => _PdfHarness.create()))!;
      final a = (await tester.runAsync(() => h.file('a.pdf')))!;
      final b = (await tester.runAsync(() => h.file('b.pdf')))!;
      await tester.pumpWidget(
        h.app(
          PdfToolsScreen(
            initialFiles: <String>[a.path, b.path],
            initialOutputDir: h.outputDir.path,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kStringsRu['pdf.title']!), findsWidgets);

      // Объединение.
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-merge')));
      var jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 1 && items.every((j) => j.status == JobStatus.done),
      );
      expect(jobs.single.kind, 'pdf.merge');
      final mergeCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'merge',
      );
      expect((mergeCall['inputs'] as List), <String>[a.path, b.path]);
      expect(find.textContaining('добавлено в очередь'), findsOneWidget);
      await _clearSnack(tester);

      // Сжатие с точным целевым весом.
      await _tapTool(tester, 'Сжатие');
      await tester.tap(find.text('Точный целевой вес'));
      await tester.pumpAndSettle();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pdf-action-compress')),
      );
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 2 && items.every((j) => j.status == JobStatus.done),
      );
      expect(jobs.first.kind, 'pdf.compress');
      final compressCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'compress',
      );
      expect(compressCall['preset'], 'office');
      expect(compressCall['targetBytes'], 512000);
      expect(compressCall['linearize'], isTrue);
      await _clearSnack(tester);

      // Шифрование AES-256 с режимом «Только просмотр».
      await _tapTool(tester, 'Шифрование');
      await tester.enterText(
        find.byKey(const ValueKey('pdf-user-password')),
        'user123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('pdf-owner-password')),
        'owner456',
      );
      await tester.tap(find.text(kStringsRu['pdf.encrypt.viewOnly']!));
      await tester.pumpAndSettle();
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-encrypt')));
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 3 && items.every((j) => j.status == JobStatus.done),
      );
      final encryptCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'encrypt',
      );
      expect(encryptCall['userPassword'], 'user123');
      expect(encryptCall['ownerPassword'], 'owner456');
      expect(encryptCall['print'], isFalse);
      expect(encryptCall['copy'], isFalse);
      expect(encryptCall['modify'], isFalse);
      final encryptInput =
          jsonDecode(jobs.first.inputJson) as Map<String, dynamic>;
      expect((encryptInput['permissions'] as Map)['accessibility'], isTrue);
      await _clearSnack(tester);

      // Разбиение по числу страниц (фейковый движок сообщает 3 страницы).
      await _tapTool(tester, 'Разбиение');
      await tester.tap(find.byKey(const ValueKey('pdf-split-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('По числу страниц').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, kStringsRu['pdf.split.stepLabel']!),
        '2',
      );
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-split')));
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 4 && items.every((j) => j.status == JobStatus.done),
      );
      expect(jobs.first.kind, 'pdf.split');
      expect(_outputs(jobs.first), hasLength(2));
      final extractCalls = h.engine.calls
          .where((c) => c['operation'] == 'extractPages')
          .toList();
      expect(extractCalls.map((c) => c['pages']).toList(), <Object?>[
        <int>[0, 1],
        <int>[2],
      ]);
      await _clearSnack(tester);

      // Снятие пароля.
      await _tapTool(tester, 'Снятие пароля');
      await tester.enterText(
        find.byKey(const ValueKey('pdf-decrypt-password')),
        'secret',
      );
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-decrypt')));
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 5 && items.every((j) => j.status == JobStatus.done),
      );
      expect(jobs.first.kind, 'pdf.decrypt');
      final decryptCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'decrypt',
      );
      expect(decryptCall['password'], 'secret');
      await _clearSnack(tester);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'валидация: без файлов задание не создаётся и показывается подсказка',
    (tester) async {
      _setSurface(tester, const Size(1400, 1000));
      final h = (await tester.runAsync(() => _PdfHarness.create()))!;
      await tester.pumpWidget(
        h.app(PdfToolsScreen(initialOutputDir: h.outputDir.path)),
      );
      await tester.pumpAndSettle();
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-merge')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('Выберите PDF-файл'), findsOneWidget);
      final jobs =
          await tester.runAsync(() => h.db.recentJobs()) ?? const <Job>[];
      expect(jobs, isEmpty);
      await _clearSnack(tester);
      await h.dispose(tester);
    },
  );

  testWidgets('визуальный редактор: загрузка страниц, поворот и пустой лист', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final pdf = (await tester.runAsync(() => h.file('doc.pdf')))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[pdf.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.editor,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Страницы не загружены'), findsOneWidget);

    await _tapAsync(tester, find.byKey(const ValueKey('editor-load')));
    await _pumpAsync(tester, rounds: 12);
    expect(find.text('Стр. 1'), findsOneWidget);
    expect(find.text('Стр. 3'), findsOneWidget);
    expect(
      h.engine.calls.where((c) => c['operation'] == 'pageGeometries'),
      isNotEmpty,
    );

    await tester.tap(find.byKey(const ValueKey('editor-rotate')));
    await tester.pump();
    expect(find.textContaining('90°'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('editor-add-blank')));
    await _pumpAsync(tester, rounds: 8);
    await tester.pump();
    expect(find.text('Стр. 4'), findsOneWidget);
    expect(find.text('Пустой лист'), findsWidgets);
    await _clearSnack(tester);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-editor')));
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.pagePlan');
    final planCall = h.engine.calls.lastWhere(
      (c) => c['operation'] == 'applyPagePlan',
    );
    expect(planCall['pages'], 4);
    expect(planCall['sourcePages'], <Object?>[0, 1, 2, null]);
    expect(planCall['rotations'], <Object?>[90, 0, 0, 0]);
    final outputs = _outputs(jobs.single);
    expect(outputs, hasLength(1));
    expect(File(outputs.single).existsSync(), isTrue);
    await _pumpAsync(tester, rounds: 3);
    await h.dispose(tester);
  });

  testWidgets('редакция PII + ручная область, очистка метаданных и PDF/A', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final pdf = (await tester.runAsync(() => h.file('pii.pdf', size: 2048)))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[pdf.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.redact,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _tapAsync(tester, find.text(kStringsRu['pdf.redact.checkPii']!));
    await _pumpAsync(tester, rounds: 10);
    expect(find.textContaining('Найдено PII: 2'), findsOneWidget);
    expect(find.textContaining('ИНН: 1'), findsOneWidget);
    expect(find.textContaining('E-mail: 1'), findsOneWidget);

    await tester.tap(find.text(kStringsRu['pdf.redact.addRegion']!));
    await tester.pumpAndSettle();
    expect(find.textContaining('Области редакции: 1'), findsOneWidget);
    expect(find.textContaining('Стр. 1: 10–50%'), findsOneWidget);
    await _clearSnack(tester);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-redact')));
    var jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.redact');
    final redactCall = h.engine.calls.lastWhere(
      (c) => c['operation'] == 'redact',
    );
    expect(redactCall['regions'], 3);
    expect(_metrics(jobs.single)['pii_matches'], 2);
    expect(_metrics(jobs.single)['regions_count'], 3);
    await _clearSnack(tester);

    await _tapTool(tester, 'Метаданные и PDF/A');
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-sanitize')));
    await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 2 && items.every((j) => j.status == JobStatus.done),
    );
    await _clearSnack(tester);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-topdfa')));
    jobs = await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 3 && items.every((j) => j.status == JobStatus.done),
    );
    final convertCall = h.engine.calls.lastWhere(
      (c) => c['operation'] == 'convertToPdfA',
    );
    expect(convertCall['conformance'], '2b');
    expect(_metrics(jobs.first)['structural_validation'], isTrue);
    await _clearSnack(tester);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-validate')));
    jobs = await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 4 && items.every((j) => j.status == JobStatus.done),
    );
    expect(jobs.first.kind, 'pdf.validatePdfA');
    final report = File(_outputs(jobs.first).single).readAsStringSync();
    expect(report, contains('не соответствует'));
    expect(report, contains('XMP pdfaid: нет'));
    expect(_metrics(jobs.first)['pdfa_valid'], isFalse);
    expect(_metrics(jobs.first)['pdf_valid'], isTrue);
    await _clearSnack(tester);
    await h.dispose(tester);
  });

  testWidgets('формы: поля AcroForm, карточка реквизитов и flatten', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final pdf = (await tester.runAsync(() => h.file('form.pdf')))!;
    final card = (await tester.runAsync(
      () => h.cards.saveCard(
        title: 'Договор физлица',
        kind: 'person',
        fields: const <String, String>{
          'full_name': 'Иван Карточкин',
          'subscribed': 'true',
          'plan': 'Pro',
        },
      ),
    ))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[pdf.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.forms,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpAsync(tester, rounds: 4);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-load-fields')));
    await _pumpAsync(tester, rounds: 12);
    expect(find.text('Поля формы'), findsOneWidget);
    expect(find.byKey(const ValueKey('form-field-full_name')), findsOneWidget);
    expect(find.byKey(const ValueKey('form-field-subscribed')), findsOneWidget);
    expect(find.byKey(const ValueKey('form-field-plan')), findsOneWidget);

    await _pumpAsync(tester, rounds: 4);
    await tester.tap(find.byKey(const ValueKey('pdf-form-card')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Договор физлица').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStringsRu['pdf.forms.applyCard']!));
    await tester.pumpAndSettle();
    expect(_keyText(tester, 'form-field-full_name'), 'Иван Карточкин');
    final subscribed = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('form-field-subscribed')),
    );
    expect(subscribed.value, isTrue);
    expect(find.text('Pro'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pdf-form-flatten')));
    await tester.pumpAndSettle();
    final flatten = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('pdf-form-flatten')),
    );
    expect(flatten.value, isFalse);
    await _clearSnack(tester);

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-fill-form')));
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.fillForm');
    final fillCall = h.engine.calls.lastWhere(
      (c) => c['operation'] == 'fillForm',
    );
    expect(fillCall['values'], <String, String>{
      'full_name': 'Иван Карточкин',
      'subscribed': 'true',
      'plan': 'Pro',
    });
    expect(fillCall['flatten'], isFalse);
    final input = jsonDecode(jobs.single.inputJson) as Map<String, dynamic>;
    expect(input['cardId'], card.id);
    await _clearSnack(tester);
    await h.dispose(tester);
  });

  testWidgets(
    'инспектор подписи PDF и перенос реквизитов сертификата в штамп',
    (tester) async {
      _setSurface(tester, const Size(1400, 1200));
      final h = (await tester.runAsync(() => _PdfHarness.create()))!;
      final signedFixture = File('test/fixtures/signature/signed.pdf');
      final signed = File(p.join(h.sandbox.path, 'signed.pdf'));
      await tester.runAsync(() async {
        await signedFixture.copy(signed.path);
      });
      await tester.pumpWidget(
        h.app(
          PdfToolsScreen(
            initialFiles: <String>[signed.path],
            initialOutputDir: h.outputDir.path,
            initialMode: PdfToolMode.signature,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pdf-inspect-signature')),
        delayMs: 250,
      );
      await _pumpAsync(tester, rounds: 16);
      expect(find.text(kStringsRu['pdf.signature.valid']!), findsOneWidget);
      expect(find.text('OmniForge Test Signer'), findsWidgets);
      expect(find.textContaining('SHA-256'), findsWidgets);

      await _tapAsync(
        tester,
        find.byKey(const ValueKey('use-cert-stamp-0')),
        delayMs: 150,
      );
      await tester.pumpAndSettle();
      expect(find.text('Водяные знаки и штампы'), findsWidgets);
      final lines = _keyText(tester, 'pdf-stamp-lines');
      expect(lines, contains('Владелец: OmniForge Test Signer'));
      expect(lines, contains('Организация: OmniForge Test'));
      expect(lines, contains('Действителен до:'));
      await _clearSnack(tester);
      await h.dispose(tester);
    },
  );

  testWidgets(
    'N-up, сравнение версий, QR-листы, восстановление и линеаризация',
    (tester) async {
      _setSurface(tester, const Size(1400, 1200));
      final h = (await tester.runAsync(() => _PdfHarness.create()))!;
      final a = (await tester.runAsync(() => h.file('a.pdf')))!;
      final b = (await tester.runAsync(() => h.file('b.pdf')))!;
      await tester.pumpWidget(
        h.app(
          PdfToolsScreen(
            initialFiles: <String>[a.path, b.path],
            initialOutputDir: h.outputDir.path,
            initialMode: PdfToolMode.print,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-print')));
      var jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 1 && items.every((j) => j.status == JobStatus.done),
      );
      expect(jobs.single.kind, 'pdf.print');
      final renderCall = h.engine.calls.lastWhere(
        (c) => c['operation'] == 'renderPage',
      );
      expect(renderCall['dpi'], 200);
      expect(File(_outputs(jobs.single).single).existsSync(), isTrue);
      await _clearSnack(tester);

      // QR-листы (без входного PDF).
      await _tapTool(tester, 'QR-разделители');
      await tester.tap(find.byKey(const ValueKey('pdf-qr-submode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Создать QR-листы').last);
      await tester.pumpAndSettle();
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pdf-action-qr')),
        delayMs: 300,
      );
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 2 &&
            items.where((j) => j.status == JobStatus.done).length == 2,
        attempts: 600,
      );
      expect(jobs.first.kind, 'pdf.qrSheets');
      expect(_metrics(jobs.first)['sheets'], 2);
      expect(File(_outputs(jobs.first).single).existsSync(), isTrue);
      await _clearSnack(tester);

      // Сравнение версий.
      await _tapTool(tester, 'Сравнение версий');
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-compare')));
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 3 &&
            items.where((j) => j.status == JobStatus.done).length == 3,
      );
      expect(jobs.first.kind, 'pdf.diff');
      expect(_outputs(jobs.first), hasLength(4));
      final extractCalls = h.engine.calls
          .where((c) => c['operation'] == 'extractText')
          .length;
      expect(extractCalls, 2);
      await _clearSnack(tester);

      // Восстановление и линеаризация.
      await _tapTool(tester, 'Восстановление');
      await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-repair')));
      await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 4 &&
            items.where((j) => j.status == JobStatus.done).length == 4,
      );
      await _clearSnack(tester);
      await _tapAsync(
        tester,
        find.byKey(const ValueKey('pdf-action-linearize')),
      );
      jobs = await _waitForJobs(
        tester,
        h.db,
        (items) =>
            items.length == 5 &&
            items.where((j) => j.status == JobStatus.done).length == 5,
      );
      expect(jobs.first.kind, 'pdf.linearize');
      expect(h.engine.calls.any((c) => c['operation'] == 'repair'), isTrue);
      expect(h.engine.calls.any((c) => c['operation'] == 'linearize'), isTrue);
      await _clearSnack(tester);
      await h.dispose(tester);
    },
  );

  testWidgets('метаданные, экспорт страниц в изображения и flatten', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final source = (await tester.runAsync(() => h.file('doc.pdf')))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[source.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.metadata,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Метаданные: без полей и флагов запуск блокируется.
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-metadata')));
    await _pumpAsync(tester, rounds: 3);
    expect(
      find.textContaining('Укажите хотя бы одно поле метаданных'),
      findsOneWidget,
    );
    expect(await tester.runAsync(() => h.db.recentJobs()), isEmpty);
    await _clearSnack(tester);

    await tester.enterText(
      find.byKey(const ValueKey('pdf-metadata-title')),
      'Договор',
    );
    await tester.enterText(
      find.byKey(const ValueKey('pdf-metadata-author')),
      'Иванов',
    );
    await tester.enterText(
      find.byKey(const ValueKey('pdf-metadata-keywords')),
      'акт, 2026',
    );
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-metadata')));
    var jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.metadata');
    expect(_outputs(jobs.single).single.endsWith('_metadata.pdf'), isTrue);
    final updateCall = h.engine.calls.lastWhere(
      (call) => call['operation'] == 'updateMetadata',
    );
    expect(updateCall['fields'], <String, String>{
      'title': 'Договор',
      'author': 'Иванов',
      'keywords': 'акт, 2026',
    });
    expect(updateCall['stripAll'], isFalse);
    expect(updateCall['removeAttachments'], isFalse);
    await _clearSnack(tester);

    // PDF → изображения: страницы, DPI, качество и формат.
    await _tapTool(tester, 'PDF → изображения');
    await tester.enterText(
      find.byKey(const ValueKey('pdf-to-images-pages')),
      '1-2',
    );
    await tester.enterText(
      find.byKey(const ValueKey('pdf-to-images-dpi')),
      '120',
    );
    await tester.enterText(
      find.byKey(const ValueKey('pdf-to-images-quality')),
      '80',
    );
    await tester.tap(find.text('PNG'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JPEG').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('В оттенки серого'));
    await tester.pumpAndSettle();
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-to-images')));
    jobs = await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 2 &&
          items.where((job) => job.status == JobStatus.done).length == 2,
    );
    expect(jobs.first.kind, 'pdf.toImages');
    expect(_outputs(jobs.first), hasLength(2));
    final imageCall = h.engine.calls.lastWhere(
      (call) => call['operation'] == 'renderPage',
    );
    expect(imageCall['dpi'], 120);
    final imageInput = jsonDecode(jobs.first.inputJson) as Map<String, dynamic>;
    expect(imageInput['pages'], '1-2');
    expect(imageInput['format'], 'jpg');
    expect(imageInput['quality'], 80);
    expect(imageInput['grayscale'], isTrue);
    await _clearSnack(tester);

    // Flatten: без действий — ошибка валидации.
    await _tapTool(tester, 'Объединить аннотации и формы');
    await _tapAsync(tester, find.text('Объединить аннотации с содержимым'));
    await _tapAsync(tester, find.text('Объединить поля форм (AcroForm)'));
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-flatten')));
    await _pumpAsync(tester, rounds: 3);
    expect(
      find.textContaining('Выберите хотя бы одно действие'),
      findsOneWidget,
    );
    expect(await tester.runAsync(() => h.db.recentJobs()), hasLength(2));
    await _clearSnack(tester);

    await _tapAsync(
      tester,
      find.text('Удалить обычные аннотации (не объединять)'),
    );
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-flatten')));
    jobs = await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 3 &&
          items.where((job) => job.status == JobStatus.done).length == 3,
    );
    expect(jobs.first.kind, 'pdf.flatten');
    expect(_outputs(jobs.first).single.endsWith('_flattened.pdf'), isTrue);
    final flattenCall = h.engine.calls.lastWhere(
      (call) => call['operation'] == 'flatten',
    );
    expect(flattenCall['annotations'], isFalse);
    expect(flattenCall['forms'], isFalse);
    expect(flattenCall['removeAnnotations'], isTrue);
    await _clearSnack(tester);
    await h.dispose(tester);
  });

  testWidgets('карточки реквизитов: добавление, редактирование и удаление', (
    tester,
  ) async {
    _setSurface(tester, const Size(900, 1000));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    await tester.pumpWidget(h.app(const SecureCardsScreen()));
    await _pumpAsync(tester, rounds: 8);
    expect(find.text(kStringsRu['cards.empty']!), findsOneWidget);

    await tester.tap(find.text(kStringsRu['cards.add']!));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('card-title-field')),
      'Паспорт РФ',
    );
    await tester.enterText(
      find.byKey(const ValueKey('card-field-key-0')),
      'full_name',
    );
    await tester.enterText(
      find.byKey(const ValueKey('card-field-value-0')),
      'Иванов Иван Иванович',
    );
    await tester.tap(find.byKey(const ValueKey('card-save-button')));
    await tester.pumpAndSettle();
    await _pumpAsync(tester, rounds: 10);
    expect(find.text('Паспорт РФ'), findsOneWidget);
    final saved = await tester.runAsync(() => h.cards.listCards());
    expect(saved, hasLength(1));
    expect(saved!.single.fields['full_name'], 'Иванов Иван Иванович');

    // Раскрываем карточку и видим значение поля.
    await tester.tap(find.text('Паспорт РФ'));
    await tester.pumpAndSettle();
    expect(find.text('Иванов Иван Иванович'), findsOneWidget);

    // Редактирование: добавляем второе поле.
    await tester.tap(find.text(kStringsRu['cards.edit']!));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStringsRu['cards.addField']!));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('card-field-key-1')),
      'inn',
    );
    await tester.enterText(
      find.byKey(const ValueKey('card-field-value-1')),
      '7707083893',
    );
    await tester.tap(find.byKey(const ValueKey('card-save-button')));
    await tester.pumpAndSettle();
    await _pumpAsync(tester, rounds: 10);
    final updated = await tester.runAsync(() => h.cards.listCards());
    expect(updated!.single.fields, <String, String>{
      'full_name': 'Иванов Иван Иванович',
      'inn': '7707083893',
    });
    await _clearSnack(tester);

    // Удаление с подтверждением.
    if (find.text(kStringsRu['cards.delete']!).evaluate().isEmpty) {
      await tester.tap(find.text('Паспорт РФ'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(kStringsRu['cards.delete']!).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStringsRu['common.delete']!).last);
    await tester.pumpAndSettle();
    await _pumpAsync(tester, rounds: 10);
    expect(find.text(kStringsRu['cards.empty']!), findsOneWidget);
    final afterDelete = await tester.runAsync(() => h.cards.listCards());
    expect(afterDelete, isEmpty);
    await h.dispose(tester);
  });

  testWidgets('разбиение: End в диапазонах и глубина закладок', (tester) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final pdf = (await tester.runAsync(() => h.file('split.pdf')))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[pdf.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.split,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('pdf-split-bookmark-depth')),
      findsNothing,
    );

    // Диапазоны с ключевым словом End (1, 2-3).
    await tester.enterText(
      find.widgetWithText(TextField, kStringsRu['pdf.split.rangesLabel']!),
      '1, 2-End',
    );
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-split')));
    var jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.split');
    expect(_metrics(jobs.single)['labels'], <String>['1', '2-3']);
    expect(_outputs(jobs.single), hasLength(2));
    await _clearSnack(tester);

    // Закладки: дерево H1 → H2, выбор глубины H1.
    h.engine.outlineItems = const <PdfOutlineItem>[
      PdfOutlineItem(
        title: 'Глава 1',
        pageIndex: 0,
        children: <PdfOutlineItem>[
          PdfOutlineItem(title: 'Раздел 1.1', pageIndex: 1),
        ],
      ),
      PdfOutlineItem(title: 'Глава 2', pageIndex: 2),
    ];
    await tester.tap(find.byKey(const ValueKey('pdf-split-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('По закладкам').last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('pdf-split-bookmark-depth')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('pdf-split-bookmark-depth')));
    await tester.pumpAndSettle();
    final depthOneLabel =
        kStringsRu['pdf.split.depth.1'] ?? 'pdf.split.depth.1';
    await tester.tap(find.text(depthOneLabel).last);
    await tester.pumpAndSettle();
    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-split')));
    jobs = await _waitForJobs(
      tester,
      h.db,
      (items) =>
          items.length == 2 &&
          items.every((job) => job.status == JobStatus.done),
    );
    final splitInput = jsonDecode(jobs.first.inputJson) as Map<String, dynamic>;
    expect(splitInput['mode'], 'bookmarks');
    expect(splitInput['bookmarkDepth'], 1);
    expect(_metrics(jobs.first)['bookmark_depth'], 1);
    expect(_metrics(jobs.first)['labels'], <String>['Глава 1', 'Глава 2']);
    expect(_outputs(jobs.first), hasLength(2));
    final extractCalls = h.engine.calls
        .where((call) => call['operation'] == 'extractPages')
        .toList();
    expect(
      extractCalls.skip(2).map((call) => call['pages']).toList(),
      <Object?>[
        <int>[0, 1],
        <int>[2],
      ],
    );
    await _clearSnack(tester);
    await h.dispose(tester);
  });

  testWidgets('визуальный редактор: drag-and-drop перестановка страниц', (
    tester,
  ) async {
    _setSurface(tester, const Size(1400, 1200));
    final h = (await tester.runAsync(() => _PdfHarness.create()))!;
    final pdf = (await tester.runAsync(() => h.file('drag.pdf')))!;
    await tester.pumpWidget(
      h.app(
        PdfToolsScreen(
          initialFiles: <String>[pdf.path],
          initialOutputDir: h.outputDir.path,
          initialMode: PdfToolMode.editor,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tapAsync(tester, find.byKey(const ValueKey('editor-load')));
    await _pumpAsync(tester, rounds: 12);
    expect(find.text('Стр. 1'), findsOneWidget);
    expect(find.text('Стр. 2'), findsOneWidget);
    expect(find.text('Стр. 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('editor-page-handle-0')), findsOneWidget);

    // Перетаскиваем первую страницу за ручку в конец списка.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('editor-page-handle-0'))),
    );
    await tester.pump(const Duration(milliseconds: 80));
    for (var step = 0; step < 10; step++) {
      await gesture.moveBy(const Offset(32, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    await _tapAsync(tester, find.byKey(const ValueKey('pdf-action-editor')));
    final jobs = await _waitForJobs(
      tester,
      h.db,
      (items) => items.length == 1 && items.single.status == JobStatus.done,
    );
    expect(jobs.single.kind, 'pdf.pagePlan');
    final planCall = h.engine.calls.lastWhere(
      (call) => call['operation'] == 'applyPagePlan',
    );
    expect(planCall['sourcePages'], <Object?>[1, 2, 0]);
    expect(planCall['pages'], 3);
    expect(File(_outputs(jobs.single).single).existsSync(), isTrue);
    await _pumpAsync(tester, rounds: 8);
    await h.dispose(tester);
  });
}
