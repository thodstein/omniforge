import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:omniforge/core/widgets/before_after.dart';
import 'package:omniforge/features/jobs/job_result_sheet.dart';
import 'package:path/path.dart' as p;

final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: Scaffold(
      body: Center(child: SizedBox(width: 400, height: 240, child: child)),
    ),
  );
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
}) async {
  for (var i = 0; i < 200; i++) {
    if (predicate()) return;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 5));
  }
  fail(reason);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('BeforeAfterView: разметка, перетаскивание и тап меняют split', (
    tester,
  ) async {
    final changes = <double>[];
    await tester.pumpWidget(
      _wrap(
        BeforeAfterView(
          beforeBytes: _onePixelPng,
          afterBytes: _onePixelPng,
          initialSplit: 0.5,
          onChanged: changes.add,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('before-after-view')), findsOneWidget);
    expect(find.byKey(const ValueKey('before-after-divider')), findsOneWidget);
    expect(find.text('До'), findsOneWidget);
    expect(find.text('После'), findsOneWidget);
    expect(changes, isEmpty);

    final viewRect = tester.getRect(
      find.byKey(const ValueKey('before-after-view')),
    );
    final initialDivider = tester.getCenter(
      find.byKey(const ValueKey('before-after-divider')),
    );
    expect(initialDivider.dx, closeTo(viewRect.left + 200, 2));

    // Перетаскивание разделителя влево на 100 px → split 0.25.
    await tester.drag(
      find.byKey(const ValueKey('before-after-divider')),
      const Offset(-100, 0),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(changes, isNotEmpty);
    expect(changes.last, closeTo(0.25, 0.03));
    final afterDrag = tester.getCenter(
      find.byKey(const ValueKey('before-after-divider')),
    );
    expect(afterDrag.dx, closeTo(viewRect.left + 100, 4));

    // Тап по области справа → split 0.75.
    await tester.tapAt(Offset(viewRect.left + 300, viewRect.center.dy));
    await tester.pump();
    expect(changes.last, closeTo(0.75, 0.03));

    // Ограничение диапазона 0…1 при перетаскивании за пределы.
    await tester.drag(
      find.byKey(const ValueKey('before-after-view')),
      const Offset(600, 0),
    );
    await tester.pump();
    expect(changes.last, closeTo(1.0, 0.001));
  });

  testWidgets(
    'BeforeAfterView: клавиатура (стрелки, Home/End) и ImageProvider',
    (tester) async {
      final changes = <double>[];
      await tester.pumpWidget(
        _wrap(
          BeforeAfterView(
            beforeImage: MemoryImage(_onePixelPng),
            afterImage: MemoryImage(_onePixelPng),
            initialSplit: 0.5,
            onChanged: changes.add,
          ),
        ),
      );
      await tester.pump();
      final viewFinder = find.byKey(const ValueKey('before-after-view'));
      final rect = tester.getRect(viewFinder);

      // Фокус ставится тапом; стрелки меняют split с шагом 0.02.
      await tester.tapAt(rect.center);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(changes.last, closeTo(0.48, 0.01));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(changes.last, closeTo(0.5, 0.01));
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pump();
      expect(changes.last, closeTo(1.0, 0.001));
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(changes.last, closeTo(0.0, 0.001));
    },
  );

  testWidgets('BeforeAfterView: семантика слайдера и доступность', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final changes = <double>[];
    await tester.pumpWidget(
      _wrap(
        BeforeAfterView(
          beforeBytes: _onePixelPng,
          afterBytes: _onePixelPng,
          initialSplit: 0.5,
          beforeLabel: 'Оригинал',
          afterLabel: 'Результат',
          onChanged: changes.add,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Оригинал'), findsOneWidget);
    expect(find.text('Результат'), findsOneWidget);

    final node = tester.getSemantics(
      find.byKey(const ValueKey('before-after-view')),
    );
    final data = node.getSemanticsData();
    expect(data.flagsCollection.isSlider, isTrue);
    expect(data.label, contains('До / После'));
    expect(data.value, '50%');
    expect(data.hasAction(SemanticsAction.increase), isTrue);
    expect(data.hasAction(SemanticsAction.decrease), isTrue);
    handle.dispose();
  });

  testWidgets(
    'JobResultSheet: переключатель «До / После» только при существующем исходнике',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sandbox = Directory.systemTemp.createTempSync('of_before_after_');
      addTearDown(() async {
        for (var i = 0; i < 20; i++) {
          if (!sandbox.existsSync()) return;
          try {
            sandbox.deleteSync(recursive: true);
            return;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      });
      final source = File(p.join(sandbox.path, 'source.png'))
        ..writeAsBytesSync(_onePixelPng);
      final output = File(p.join(sandbox.path, 'result.png'))
        ..writeAsBytesSync(_onePixelPng);

      Job buildJob(String inputJson) {
        return Job(
          id: 'job-before-after',
          kind: 'image.convert',
          status: JobStatus.done,
          priority: JobPriority.normal,
          progress: 1,
          inputJson: inputJson,
          outputJson: jsonEncode(<String, Object?>{
            'outputs': <String>[output.path],
            'metrics': <String, Object?>{},
          }),
          createdAt: 1700000000000,
        );
      }

      Widget app(Job job) {
        return MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            splashFactory: NoSplash.splashFactory,
          ),
          home: Scaffold(
            body: JobResultSheet(
              job: job,
              openFile: (_) async {},
              revealFile: (_) async {},
            ),
          ),
        );
      }

      await tester.pumpWidget(
        app(buildJob(jsonEncode(<String, Object?>{'source': source.path}))),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-image'))
            .evaluate()
            .isNotEmpty,
        reason: 'Предпросмотр изображения не загрузился',
      );
      final toggle = find.byKey(
        const ValueKey<String>('job-result-before-after-toggle'),
      );
      expect(toggle, findsOneWidget);
      expect(find.byType(BeforeAfterView), findsNothing);

      await tester.tap(toggle);
      await tester.pump();
      expect(find.byType(BeforeAfterView), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('job-result-before-after')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('before-after-view')),
        findsOneWidget,
      );
      expect(find.text('До'), findsOneWidget);
      expect(find.text('После'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump();
      expect(find.byType(BeforeAfterView), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('job-result-image')),
        findsOneWidget,
      );

      // Исходник отсутствует — переключатель не показывается.
      await tester.pumpWidget(
        app(
          buildJob(
            jsonEncode(<String, Object?>{
              'source': p.join(sandbox.path, 'missing.png'),
            }),
          ),
        ),
      );
      await _waitFor(
        tester,
        () => find
            .byKey(const ValueKey<String>('job-result-image'))
            .evaluate()
            .isNotEmpty,
        reason: 'Предпросмотр результата не загрузился',
      );
      expect(toggle, findsNothing);
      expect(find.byType(BeforeAfterView), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        await FileImage(source).evict();
        await FileImage(output).evict();
      });
    },
  );
}
