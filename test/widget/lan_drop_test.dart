import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/core/process/temp_file_manager.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/features/jobs/jobs_screen.dart';
import 'package:omniforge/features/lan_drop/lan_drop_dialog.dart';
import 'package:omniforge/integration/lan_drop/lan_drop_service.dart';
import 'package:path/path.dart' as p;

class _LanDropHarness {
  _LanDropHarness({required this.sandbox, required this.service});

  final Directory sandbox;
  final LanDropService service;
  bool _disposed = false;

  static Future<_LanDropHarness> create() async {
    final sandbox = await Directory.systemTemp.createTemp('omniforge_lan_ui_');
    final service = LanDropService(
      bindAddress: InternetAddress.loopbackIPv4,
      port: 0,
    );
    return _LanDropHarness(sandbox: sandbox, service: service);
  }

  Widget app(Widget child) {
    return ProviderScope(
      overrides: [
        lanDropServiceProvider.overrideWith((ref) {
          ref.onDispose(service.dispose);
          return service;
        }),
      ],
      child: MaterialApp(theme: ThemeData(useMaterial3: true), home: child),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    if (_disposed) return;
    _disposed = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await service.dispose();
    });
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });
  }
}

Widget _lanDropHost(List<File> files) {
  return Scaffold(
    body: Builder(
      builder: (context) => Center(
        child: FilledButton(
          onPressed: () => showLanDropDialog(context, files: files),
          child: const Text('Открыть LAN Drop'),
        ),
      ),
    ),
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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

Future<void> _waitForText(
  WidgetTester tester,
  String text, {
  int attempts = 300,
}) async {
  await _waitFor(
    tester,
    () => _hasText(text),
    reason: 'Текст «$text» не появился',
    attempts: attempts,
  );
}

Future<void> _pumpAsync(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 12));
    });
    await tester.pump(const Duration(milliseconds: 5));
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('LAN Drop: ссылка, QR, файлы и отключение при закрытии', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1000));
    final h = (await tester.runAsync(_LanDropHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final file = File(p.join(h.sandbox.path, 'report.pdf'));
    await tester.runAsync(() async {
      await file.writeAsString('PDF data', flush: true);
    });

    await tester.pumpWidget(h.app(_lanDropHost(<File>[file])));
    await tester.tap(find.text('Открыть LAN Drop'));
    await tester.pump();
    expect(find.text('Подготовка ссылки…'), findsOneWidget);

    await _waitForText(tester, 'http://127.0.0.1:');
    await _waitFor(
      tester,
      () => find.byType(Image).evaluate().isNotEmpty,
      reason: 'QR-код не показан',
    );
    expect(find.text('Передача на телефон / ПК'), findsOneWidget);
    expect(find.text('Файлы (1)'), findsOneWidget);
    expect(find.text('report.pdf'), findsNWidgets(2));
    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('Откройте ссылку или QR-код'), findsOneWidget);
    expect(find.textContaining('Ссылка действует до'), findsOneWidget);
    expect(find.text('Скачиваний: 0 из 1'), findsOneWidget);

    expect(h.service.sessions, hasLength(1));
    final session = h.service.sessions.single;
    expect(session.urls.single, startsWith('http://127.0.0.1:'));
    expect(_hasText(session.urls.single), isTrue);
    expect(session.isClosed, isFalse);

    await _tapAsync(tester, find.text('Отключить ссылку'));
    await _waitFor(
      tester,
      () => find.text('Передача на телефон / ПК').evaluate().isEmpty,
      reason: 'диалог не закрылся',
    );
    await _pumpAsync(tester, rounds: 10);
    expect(session.isClosed, isTrue);
    expect(h.service.sessions, isEmpty);
    expect(h.service.isRunning, isFalse);
    await h.dispose(tester);
  });

  testWidgets('LAN Drop: пустой файл — ошибка, «Повторить» и закрытие', (
    tester,
  ) async {
    _setSurface(tester, const Size(430, 1000));
    final h = (await tester.runAsync(_LanDropHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final empty = File(p.join(h.sandbox.path, 'empty.txt'));
    await tester.runAsync(() async {
      await empty.writeAsBytes(const <int>[], flush: true);
    });

    await tester.pumpWidget(h.app(_lanDropHost(<File>[empty])));
    await tester.tap(find.text('Открыть LAN Drop'));
    await tester.pump();
    await _waitForText(tester, 'Файл пуст: empty.txt');
    expect(
      find.textContaining('Не удалось подготовить ссылку'),
      findsOneWidget,
    );
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('Закрыть'), findsOneWidget);
    expect(h.service.sessions, isEmpty);

    // Исправляем файл и повторяем попытку.
    await tester.runAsync(() async {
      await empty.writeAsString('данные', flush: true);
    });
    await _tapAsync(tester, find.text('Повторить'));
    await _waitForText(tester, 'http://127.0.0.1:');
    await _waitFor(
      tester,
      () => find.byType(Image).evaluate().isNotEmpty,
      reason: 'QR-код не показан после повтора',
    );
    expect(h.service.sessions, hasLength(1));
    expect(h.service.sessions.single.files.single.name, 'empty.txt');

    await _tapAsync(tester, find.text('Закрыть'));
    await _waitFor(
      tester,
      () => find.text('Передача на телефон / ПК').evaluate().isEmpty,
      reason: 'диалог не закрылся',
    );
    await _pumpAsync(tester, rounds: 10);
    expect(h.service.sessions, isEmpty);
    expect(h.service.isRunning, isFalse);
    await h.dispose(tester);
  });

  testWidgets('LAN Drop: закрытие по барьеру отменяет сессию', (tester) async {
    _setSurface(tester, const Size(430, 1000));
    final h = (await tester.runAsync(_LanDropHarness.create))!;
    addTearDown(() async {
      await h.dispose(tester);
    });
    final file = File(p.join(h.sandbox.path, 'doc.txt'));
    await tester.runAsync(() async {
      await file.writeAsString('данные', flush: true);
    });

    await tester.pumpWidget(h.app(_lanDropHost(<File>[file])));
    await tester.tap(find.text('Открыть LAN Drop'));
    await tester.pump();
    await _waitForText(tester, 'http://127.0.0.1:');
    expect(h.service.sessions, hasLength(1));
    final session = h.service.sessions.single;

    await tester.tapAt(const Offset(4, 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await _waitFor(
      tester,
      () => find.text('Передача на телефон / ПК').evaluate().isEmpty,
      reason: 'диалог не закрылся по барьеру',
    );
    await _pumpAsync(tester, rounds: 12);
    expect(session.isClosed, isTrue);
    expect(h.service.sessions, isEmpty);
    expect(h.service.isRunning, isFalse);
    await h.dispose(tester);
  });

  testWidgets(
    'JobsScreen: завершённая задача с результатом открывает LAN Drop',
    (tester) async {
      _setSurface(tester, const Size(430, 1500));
      final h = (await tester.runAsync(_LanDropHarness.create))!;
      final db = AppDatabase.memory();
      final tempManager = TempFileManager(
        Directory(p.join(h.sandbox.path, 'temp')),
      );
      final queue = JobQueueService(
        database: db,
        tempFileManager: tempManager,
        maxConcurrent: 1,
      );
      var cleaned = false;
      addTearDown(() async {
        if (cleaned) return;
        cleaned = true;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 5));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          queue.dispose();
          await db.close();
          await h.service.dispose();
          if (h.sandbox.existsSync()) h.sandbox.deleteSync(recursive: true);
        });
        await tester.pump(const Duration(milliseconds: 20));
      });
      final file = File(p.join(h.sandbox.path, 'result.pdf'));
      await tester.runAsync(() async {
        await file.writeAsString('result data', flush: true);
        await db.enqueueJob(
          id: 'job-done',
          kind: 'pdf.compress',
          inputJson: '[]',
        );
        await db.markJobRunning('job-done');
        await db.completeJob(
          'job-done',
          outputJson: jsonEncode(<String, Object?>{
            'outputs': <String>[file.path],
          }),
        );
        await db.enqueueJob(
          id: 'job-no-out',
          kind: 'ocr.recognize',
          inputJson: '[]',
        );
        await db.markJobRunning('job-no-out');
        await db.completeJob(
          'job-no-out',
          outputJson: jsonEncode(<String, Object?>{'outputs': <String>[]}),
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            lanDropServiceProvider.overrideWith((ref) {
              ref.onDispose(h.service.dispose);
              return h.service;
            }),
            databaseProvider.overrideWith((ref) async => db),
            tempFileManagerProvider.overrideWithValue(tempManager),
            jobQueueProvider.overrideWith((ref) async => queue),
          ],
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: const Scaffold(body: JobsScreen()),
          ),
        ),
      );
      await _waitForText(tester, 'PDF: сжатие');
      await _waitForText(tester, 'OCR: распознавание');

      // LAN Drop находится в меню действий задания (у задания с результатом).
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-actions-job-done')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('job-lan-drop-job-done')),
        findsOneWidget,
      );
      await _tapAsync(
        tester,
        find.byKey(const ValueKey<String>('job-lan-drop-job-done')),
      );
      await tester.pump();
      await _waitForText(tester, 'http://127.0.0.1:');
      expect(find.text('Передача на телефон / ПК'), findsOneWidget);
      expect(find.text('result.pdf'), findsNWidgets(2));
      expect(h.service.sessions, hasLength(1));
      expect(h.service.sessions.single.files.single.name, 'result.pdf');

      await _tapAsync(tester, find.text('Отключить ссылку'));
      await _waitFor(
        tester,
        () => find.text('Передача на телефон / ПК').evaluate().isEmpty,
        reason: 'диалог не закрылся',
      );
      await _pumpAsync(tester, rounds: 10);
      expect(h.service.sessions, isEmpty);
      expect(h.service.isRunning, isFalse);
    },
  );
}
