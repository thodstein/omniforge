import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/jobs/job_queue.dart';
import 'package:omniforge/features/convert/document_tools_screen.dart';
import 'package:path/path.dart' as p;

import 'stage5_fakes.dart';

const ValueKey<String> _setAllTargetKey = ValueKey<String>(
  'document-tools-set-all-target',
);
const ValueKey<String> _setAllApplyKey = ValueKey<String>(
  'document-tools-set-all-apply',
);

Future<void> _selectOverlayOption(
  WidgetTester tester,
  Finder dropdown,
  String optionText,
) async {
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
    'Документы: «Применить ко всем» задаёт общий формат для 2+ файлов',
    (tester) async {
      stage5SetSurface(tester, const Size(900, 2400));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('a.png', contents: 'png');
        await harness.writeFile('b.jpg', contents: 'jpg');
        return harness;
      }))!;
      final a = p.join(h.sandbox.path, 'a.png');
      final b = p.join(h.sandbox.path, 'b.jpg');

      await tester.pumpWidget(
        h.app(DocumentToolsScreen(initialFiles: <String>[a, b])),
      );
      await stage5PumpAsync(tester);

      final setAll = find.byKey(_setAllTargetKey);
      final apply = find.byKey(_setAllApplyKey);
      expect(setAll, findsOneWidget);
      expect(apply, findsOneWidget);

      await _selectOverlayOption(tester, setAll, 'WEBP');
      await stage5Tap(tester, apply);
      await stage5PumpAsync(tester, rounds: 2);
      expect(find.text('WEBP'), findsWidgets);
      expect(find.textContaining('Движок изображений'), findsWidgets);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);

      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 2);
      for (final job in h.enqueued) {
        expect(job.kind, 'convert.file');
        expect(job.input['targetFormat'], 'webp');
      }
      expect(h.enqueued.map((job) => job.input['source']).toSet(), <Object?>{
        a,
        b,
      });
      await h.dispose(tester);
    },
  );

  testWidgets(
    'Документы: «Применить ко всем» с недоступным форматом блокирует запуск',
    (tester) async {
      stage5SetSurface(tester, const Size(900, 2600));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('notes.txt', contents: 'привет');
        await harness.writeFile('photo.png', contents: 'png');
        return harness;
      }))!;
      final txt = p.join(h.sandbox.path, 'notes.txt');
      final png = p.join(h.sandbox.path, 'photo.png');

      await tester.pumpWidget(
        h.app(DocumentToolsScreen(initialFiles: <String>[txt, png])),
      );
      await stage5PumpAsync(tester);

      final setAll = find.byKey(_setAllTargetKey);
      final apply = find.byKey(_setAllApplyKey);
      expect(setAll, findsOneWidget);

      // JPG доступен только для PNG, но не для TXT → валидация блокирует.
      await _selectOverlayOption(tester, setAll, 'JPG');
      await stage5Tap(tester, apply);
      await stage5PumpAsync(tester, rounds: 2);
      expect(find.text('Конвертер недоступен'), findsWidgets);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);
      expect(h.enqueued, isEmpty);

      // PDF доступен обоим файлам (офисный конвертер и image-pdf).
      await _selectOverlayOption(tester, setAll, 'PDF');
      await stage5Tap(tester, apply);
      await stage5PumpAsync(tester, rounds: 2);
      expect(find.text('Конвертер недоступен'), findsNothing);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);
      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 2);
      for (final job in h.enqueued) {
        expect(job.kind, 'convert.file');
        expect(job.input['targetFormat'], 'pdf');
      }
      await h.dispose(tester);
    },
  );

  testWidgets('Документы: одного файла пакетная панель не показывается', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('only.png', contents: 'png');
      return harness;
    }))!;
    final file = p.join(h.sandbox.path, 'only.png');
    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[file])),
    );
    await stage5PumpAsync(tester);
    expect(find.byKey(_setAllTargetKey), findsNothing);
    expect(find.byKey(_setAllApplyKey), findsNothing);
    await h.dispose(tester);
  });

  testWidgets('Документы: ZIP-архив запускает задание convert.zip', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(900, 2400));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('archive.zip', contents: 'PK');
      harness.queue.registerHandler(
        'convert.zip',
        (context) async => const JobOutcome(),
      );
      return harness;
    }))!;
    final zip = p.join(h.sandbox.path, 'archive.zip');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[zip])),
    );
    await stage5PumpAsync(tester);

    expect(
      find.byKey(const ValueKey<String>('document-tools-zip-hint')),
      findsOneWidget,
    );
    expect(find.byKey(_setAllTargetKey), findsNothing);
    expect(stage5Dropdown('Целевой формат'), findsOneWidget);
    expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);

    await stage5SelectDropdown(tester, 'Целевой формат', 'MD');
    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForEnqueued(tester, h, 1);
    final job = h.enqueued.single;
    expect(job.kind, 'convert.zip');
    expect(job.input['source'], zip);
    expect(job.input['targetFormat'], 'md');
    expect(job.input.containsKey('outputDir'), isFalse);
    await h.dispose(tester);
  });

  testWidgets('Документы: смешивать ZIP и обычные файлы нельзя', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(900, 2400));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('archive.zip', contents: 'PK');
      await harness.writeFile('note.txt', contents: 'привет');
      return harness;
    }))!;
    final zip = p.join(h.sandbox.path, 'archive.zip');
    final txt = p.join(h.sandbox.path, 'note.txt');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[zip, txt])),
    );
    await stage5PumpAsync(tester);

    expect(
      find.byKey(const ValueKey<String>('document-tools-zip-mixed')),
      findsOneWidget,
    );
    expect(find.byKey(_setAllTargetKey), findsNothing);
    expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);
    await h.dispose(tester);
  });
}
