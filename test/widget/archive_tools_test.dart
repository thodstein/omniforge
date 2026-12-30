import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/engines/archive/archive_engine.dart';
import 'package:omniforge/features/archive_tools/archive_tools_screen.dart';
import 'package:path/path.dart' as p;

import 'stage5_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Архивы: режимы, пустое состояние и создание архива с параметрами',
    (tester) async {
      stage5SetSurface(tester, const Size(430, 2200));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('a.txt', contents: 'a');
        await harness.writeFile('b.txt', contents: 'b');
        return harness;
      }))!;
      final a = p.join(h.sandbox.path, 'a.txt');
      final b = p.join(h.sandbox.path, 'b.txt');

      await tester.pumpWidget(h.app(const ArchiveToolsScreen()));
      await stage5PumpAsync(tester);
      expect(find.text('Файлы не выбраны'), findsOneWidget);
      for (final label in <String>['Упаковка', 'Распаковка', 'Содержимое']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('Добавить папку'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Создать архив').onPressed, isNull);

      await tester.pumpWidget(
        h.app(
          ArchiveToolsScreen(key: UniqueKey(), initialFiles: <String>[a, b]),
        ),
      );
      await stage5PumpAsync(tester);

      expect(find.text('Архивы'), findsNWidgets(2));
      expect(find.text('Выбрано файлов: 2'), findsOneWidget);
      expect(find.text('a.txt'), findsOneWidget);
      expect(find.text('b.txt'), findsOneWidget);
      expect(stage5Dropdown('Формат архива'), findsOneWidget);
      expect(find.text('Шифровать заголовки/имена (только 7z)'), findsNothing);

      await stage5SelectDropdown(
        tester,
        'Формат архива',
        '7Z — максимальное сжатие и заголовки',
      );
      await stage5EnterText(tester, 'Сжатие (1–9)', '7');
      await stage5EnterText(tester, 'Пароль (AES-256)', 's3cret');
      await stage5TapText(tester, 'Шифровать заголовки/имена (только 7z)');
      await stage5EnterText(tester, 'Размер тома, МБ (0 — без томов)', '10');
      await stage5Tap(tester, find.text('Создать архив'));
      await stage5WaitForEnqueued(tester, h, 1);
      await stage5WaitForText(tester, 'Заданий добавлено в очередь: 1');
      final job = h.enqueued.single;
      expect(job.kind, 'archive.create');
      expect(job.input['inputs'], <String>[a, b]);
      expect(job.input['format'], '7z');
      expect(job.input['compressionLevel'], 7);
      expect(job.input['password'], 's3cret');
      expect(job.input['encryptHeaders'], isTrue);
      expect(job.input['volumeMb'], 10);
      expect(job.input.containsKey('outputDir'), isFalse);
      await h.dispose(tester);
    },
  );

  testWidgets('Архивы: валидации создания (сжатие, GZ, тома, 7z, папка)', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2200));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('a.txt', contents: 'a');
      await harness.writeFile('b.txt', contents: 'b');
      await harness.createFolder('folder');
      return harness;
    }))!;
    final a = p.join(h.sandbox.path, 'a.txt');
    final b = p.join(h.sandbox.path, 'b.txt');
    final folder = p.join(h.sandbox.path, 'folder');

    await tester.pumpWidget(
      h.app(ArchiveToolsScreen(initialFiles: <String>[a, b])),
    );
    await stage5PumpAsync(tester);

    await stage5EnterText(tester, 'Сжатие (1–9)', '0');
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForText(tester, 'Уровень сжатия должен быть от 1 до 9');
    expect(h.enqueued, isEmpty);
    await stage5DismissSnackBar(tester);
    await stage5EnterText(tester, 'Сжатие (1–9)', '5');

    await stage5SelectDropdown(
      tester,
      'Формат архива',
      'GZ (GZIP) — один файл',
    );
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForText(tester, 'Формат GZ сжимает ровно один файл');
    expect(h.enqueued, isEmpty);
    await stage5DismissSnackBar(tester);

    await stage5SelectDropdown(
      tester,
      'Формат архива',
      'TAR — контейнер без сжатия',
    );
    await stage5EnterText(tester, 'Размер тома, МБ (0 — без томов)', '5');
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForText(
      tester,
      'Многотомность поддерживается только для ZIP и 7Z',
    );
    expect(h.enqueued, isEmpty);
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Размер тома, МБ (0 — без томов)', '0');
    await stage5SelectDropdown(
      tester,
      'Формат архива',
      '7Z — максимальное сжатие и заголовки',
    );
    await stage5TapText(tester, 'Шифровать заголовки/имена (только 7z)');
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForText(tester, 'Для шифрования заголовков укажите пароль');
    expect(h.enqueued, isEmpty);
    await stage5DismissSnackBar(tester);

    // ZIP без пароля: password/volumeMb не передаются, encryptHeaders false.
    await stage5SelectDropdown(tester, 'Формат архива', 'ZIP — универсальный');
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForEnqueued(tester, h, 1);
    final zip = h.enqueued.single;
    expect(zip.kind, 'archive.create');
    expect(zip.input['format'], 'zip');
    expect(zip.input['compressionLevel'], 5);
    expect(zip.input.containsKey('password'), isFalse);
    expect(zip.input['encryptHeaders'], isFalse);
    expect(zip.input.containsKey('volumeMb'), isFalse);
    await stage5DismissSnackBar(tester);

    // XZ не принимает папку.
    await tester.pumpWidget(
      h.app(
        ArchiveToolsScreen(key: UniqueKey(), initialFiles: <String>[folder]),
      ),
    );
    await stage5PumpAsync(tester);
    await stage5SelectDropdown(tester, 'Формат архива', 'XZ — один файл');
    await stage5Tap(tester, find.text('Создать архив'));
    await stage5WaitForText(tester, 'Формат XZ сжимает ровно один файл');
    expect(h.enqueued, hasLength(1));
    await h.dispose(tester);
  });

  testWidgets('Архивы: распаковка — пароль, папка назначения и валидация', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('archive.zip');
      await harness.writeFile('second.zip');
      return harness;
    }))!;
    final archive = p.join(h.sandbox.path, 'archive.zip');
    final second = p.join(h.sandbox.path, 'second.zip');

    await tester.pumpWidget(
      h.app(ArchiveToolsScreen(initialFiles: <String>[archive])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Распаковка');

    expect(find.text('Куда распаковать'), findsOneWidget);
    expect(find.text('Рядом с архивом (папка с его именем)'), findsOneWidget);
    expect(find.text('Добавить папку'), findsNothing);
    await stage5EnterText(tester, 'Пароль (если архив зашифрован)', 'p@ss');
    await stage5Tap(tester, find.text('Распаковать'));
    await stage5WaitForEnqueued(tester, h, 1);
    final job = h.enqueued.single;
    expect(job.kind, 'archive.extract');
    expect(job.input['source'], archive);
    expect(job.input['password'], 'p@ss');
    expect(job.input.containsKey('outputDir'), isFalse);
    await stage5DismissSnackBar(tester);

    await tester.pumpWidget(
      h.app(
        ArchiveToolsScreen(
          key: UniqueKey(),
          initialFiles: <String>[archive, second],
        ),
      ),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Распаковка');
    await stage5Tap(tester, find.text('Распаковать'));
    await stage5WaitForText(tester, 'Выберите ровно один архив');
    expect(h.enqueued, hasLength(1));
    await h.dispose(tester);
  });

  testWidgets('Архивы: содержимое — сводка, лимит 200, пароль и ошибка', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2200));
    final entries = <ArchiveEntryInfo>[
      const ArchiveEntryInfo(path: 'docs', isDirectory: true),
      const ArchiveEntryInfo(
        path: 'docs/secret.txt',
        size: 2048,
        encrypted: true,
      ),
      for (var i = 1; i <= 203; i++)
        ArchiveEntryInfo(
          path: 'extra_${i.toString().padLeft(3, '0')}.txt',
          size: 1,
        ),
    ];
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create(
        listResult: ArchiveListResult(
          entries: entries,
          formatType: '7z',
          physicalSize: 4096,
        ),
      );
      await harness.writeFile('bundle.7z');
      return harness;
    }))!;
    final archive = p.join(h.sandbox.path, 'bundle.7z');

    await tester.pumpWidget(
      h.app(ArchiveToolsScreen(initialFiles: <String>[archive])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Содержимое');
    expect(stage5Field('Пароль (если архив зашифрован)'), findsOneWidget);
    await stage5Tap(tester, find.text('Показать содержимое'));
    await stage5WaitForText(tester, 'Формат: 7z');

    expect(find.textContaining('файлов: 204'), findsOneWidget);
    expect(find.textContaining('папок: 1'), findsOneWidget);
    expect(find.textContaining('размер: 2.2 КБ'), findsOneWidget);
    expect(find.text('Показаны первые 200 из 205'), findsOneWidget);
    expect(find.text('docs/secret.txt'), findsOneWidget);
    expect(find.text('extra_203.txt'), findsNothing);
    expect(find.textContaining('Зашифрован'), findsOneWidget);
    expect(h.archive.listCalls, hasLength(1));
    expect(h.archive.listCalls.single['password'], isNull);

    await stage5EnterText(tester, 'Пароль (если архив зашифрован)', 'secret');
    await stage5Tap(tester, find.text('Показать содержимое'));
    await stage5WaitFor(tester, () => h.archive.listCalls.length == 2);
    expect(h.archive.listCalls.last['password'], 'secret');

    h.archive.listError = const ArchivePasswordException(
      'Неверный пароль архива',
    );
    await stage5Tap(tester, find.text('Показать содержимое'));
    await stage5WaitForText(
      tester,
      'Не удалось прочитать архив: Неверный пароль архива',
    );
    expect(find.textContaining('Формат: 7z'), findsNothing);
    expect(find.textContaining('Зашифрован'), findsNothing);
    expect(h.archive.listCalls, hasLength(3));
    await h.dispose(tester);
  });

  testWidgets('Архивы: баннер недоступности 7-Zip блокирует действия', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create(archiveInstalled: false);
      await harness.writeFile('archive.zip');
      return harness;
    }))!;
    final archive = p.join(h.sandbox.path, 'archive.zip');

    await tester.pumpWidget(
      h.app(ArchiveToolsScreen(initialFiles: <String>[archive])),
    );
    await stage5PumpAsync(tester);
    expect(
      find.textContaining('Компонент «Архиватор» недоступен'),
      findsOneWidget,
    );
    expect(
      find.textContaining('установленным компонентом «Архиватор»'),
      findsWidgets,
    );
    expect(find.text('Добавить папку'), findsOneWidget);
    expect(stage5FilledButton(tester, 'Создать архив').onPressed, isNull);

    await stage5TapText(tester, 'Распаковка');
    expect(find.text('Добавить папку'), findsNothing);
    expect(
      find.textContaining('Компонент «Архиватор» недоступен'),
      findsOneWidget,
    );
    expect(stage5FilledButton(tester, 'Распаковать').onPressed, isNull);

    await stage5TapText(tester, 'Содержимое');
    expect(find.text('Добавить папку'), findsNothing);
    expect(
      find.textContaining('Компонент «Архиватор» недоступен'),
      findsOneWidget,
    );
    expect(stage5FilledButton(tester, 'Показать содержимое').onPressed, isNull);
    await h.dispose(tester);
  });
}
