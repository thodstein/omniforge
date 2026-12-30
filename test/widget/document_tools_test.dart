import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/features/convert/document_tools_screen.dart';
import 'package:path/path.dart' as p;

import 'stage5_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Документы: режимы, цели конвертации и постановка convert.file', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(430, 2000));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('notes.txt', contents: 'привет');
      await harness.writeFile('data.json', contents: '{}');
      return harness;
    }))!;
    final txt = p.join(h.sandbox.path, 'notes.txt');
    final json = p.join(h.sandbox.path, 'data.json');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[txt, json])),
    );
    await stage5PumpAsync(tester);

    expect(find.text('Документы и данные'), findsNWidgets(2));
    expect(find.text('Выбрано файлов: 2'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('data.json'), findsOneWidget);
    for (final label in <String>[
      'Конвертация',
      'Почта EML/MSG',
      'Контакты VCF/ICS',
      'Кодировки текста',
      'Переименование',
      'Mail Merge',
      'Сравнение таблиц',
      'Объединение таблиц',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(stage5Dropdown('Целевой формат'), findsOneWidget);
    expect(find.textContaining('Конвертер: Офисный конвертер'), findsOneWidget);
    expect(find.text('Конвертировать'), findsOneWidget);

    await stage5SelectDropdown(tester, 'Целевой формат', 'HTML');
    expect(
      find.text('Конвертер: Офисный конвертер, Конвертер разметки'),
      findsOneWidget,
    );
    expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);

    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForText(tester, 'Заданий добавлено в очередь: 2');
    expect(h.enqueued, hasLength(2));
    for (final job in h.enqueued) {
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'html');
      expect(job.input['extractAttachments'], isTrue);
      expect(job.input.containsKey('outputDir'), isFalse);
    }
    expect(h.enqueued.map((job) => job.input['source']).toSet(), <Object?>{
      txt,
      json,
    });
    expect(find.text('Открыть задачи'), findsNWidgets(2));
    await h.dispose(tester);
  });

  testWidgets(
    'Документы: недоступный LibreOffice блокирует docx→pdf, Pandoc доступен',
    (tester) async {
      stage5SetSurface(tester, const Size(800, 1800));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create(libreOfficeInstalled: false);
        await harness.writeFile('report.docx');
        return harness;
      }))!;
      final docx = p.join(h.sandbox.path, 'report.docx');

      await tester.pumpWidget(
        h.app(DocumentToolsScreen(initialFiles: <String>[docx])),
      );
      await stage5PumpAsync(tester);

      expect(find.text('Конвертер недоступен'), findsOneWidget);
      expect(find.textContaining('Офисный конвертер'), findsWidgets);
      expect(find.textContaining('Нет доступного конвертера'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);

      await stage5SelectDropdown(tester, 'Целевой формат', 'PDF');
      expect(find.text('Конвертер недоступен'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNull);

      await stage5SelectDropdown(tester, 'Целевой формат', 'MD');
      expect(find.text('Конвертер недоступен'), findsNothing);
      expect(
        find.textContaining('Конвертер: Конвертер разметки'),
        findsOneWidget,
      );
      expect(stage5FilledButton(tester, 'Конвертировать').onPressed, isNotNull);

      await stage5Tap(tester, find.text('Конвертировать'));
      await stage5WaitForEnqueued(tester, h, 1);
      expect(h.enqueued.single.kind, 'convert.file');
      expect(h.enqueued.single.input['source'], docx);
      expect(h.enqueued.single.input['targetFormat'], 'md');
      await h.dispose(tester);
    },
  );

  testWidgets('Документы: почта — формат, вложения и валидация типов', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 1800));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('letter.eml', contents: 'From: a@b.c');
      await harness.writeFile('second.msg', contents: 'msg');
      await harness.writeFile('plain.txt', contents: 'text');
      return harness;
    }))!;
    final eml = p.join(h.sandbox.path, 'letter.eml');
    final msg = p.join(h.sandbox.path, 'second.msg');
    final txt = p.join(h.sandbox.path, 'plain.txt');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[eml, msg])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Почта EML/MSG');

    expect(stage5Dropdown('Формат письма'), findsOneWidget);
    expect(find.text('Извлекать вложения в подпапку'), findsOneWidget);
    await stage5SelectDropdown(tester, 'Формат письма', 'HTML');
    await stage5TapText(tester, 'Извлекать вложения в подпапку');

    await stage5Tap(tester, find.text('Конвертировать письма'));
    await stage5WaitForEnqueued(tester, h, 2);
    for (final job in h.enqueued) {
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'html');
      expect(job.input['extractAttachments'], isFalse);
    }
    expect(h.enqueued.map((job) => job.input['source']).toSet(), <Object?>{
      eml,
      msg,
    });
    await stage5DismissSnackBar(tester);

    // Неверный тип файлов отклоняется до постановки в очередь.
    await tester.pumpWidget(
      h.app(DocumentToolsScreen(key: UniqueKey(), initialFiles: <String>[txt])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Почта EML/MSG');
    await stage5Tap(tester, find.text('Конвертировать письма'));
    await stage5WaitForText(tester, 'Выберите файлы EML или MSG');
    expect(h.enqueued, hasLength(2));
    await h.dispose(tester);
  });

  testWidgets('Документы: контакты VCF/ICS и кодировки текста', (tester) async {
    stage5SetSurface(tester, const Size(800, 1800));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('contact.vcf', contents: 'BEGIN:VCARD');
      await harness.writeFile('calendar.ics', contents: 'BEGIN:VCALENDAR');
      await harness.writeFile('note.txt', contents: 'Текст');
      return harness;
    }))!;
    final vcf = p.join(h.sandbox.path, 'contact.vcf');
    final ics = p.join(h.sandbox.path, 'calendar.ics');
    final txt = p.join(h.sandbox.path, 'note.txt');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[vcf, ics])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Контакты VCF/ICS');
    await stage5SelectDropdown(tester, 'Целевой формат таблицы', 'XLSX');
    await stage5Tap(tester, find.text('Конвертировать контакты'));
    await stage5WaitForEnqueued(tester, h, 2);
    for (final job in h.enqueued) {
      expect(job.kind, 'convert.file');
      expect(job.input['targetFormat'], 'xlsx');
    }
    expect(h.enqueued.map((job) => job.input['source']).toSet(), <Object?>{
      vcf,
      ics,
    });
    await stage5DismissSnackBar(tester);

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(key: UniqueKey(), initialFiles: <String>[txt])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Кодировки текста');
    await stage5Tap(tester, find.text('Перекодировать'));
    await stage5WaitForEnqueued(tester, h, 3);
    expect(h.enqueued.last.kind, 'text.encoding');
    expect(h.enqueued.last.input['source'], txt);
    expect(h.enqueued.last.input['sourceEncoding'], 'auto');
    expect(h.enqueued.last.input['targetEncoding'], 'utf8');
    expect(h.enqueued.last.input['lineEnding'], 'keep');
    await stage5DismissSnackBar(tester);

    await stage5SelectDropdown(
      tester,
      'Исходная кодировка',
      'Windows-1251 (CP1251)',
    );
    await stage5SelectDropdown(tester, 'Целевая кодировка', 'UTF-8 с BOM');
    await stage5SelectDropdown(tester, 'Переводы строк', 'Windows (CRLF)');
    await stage5Tap(tester, find.text('Перекодировать'));
    await stage5WaitForEnqueued(tester, h, 4);
    expect(h.enqueued.last.kind, 'text.encoding');
    expect(h.enqueued.last.input['sourceEncoding'], 'windows1251');
    expect(h.enqueued.last.input['targetEncoding'], 'utf8Bom');
    expect(h.enqueued.last.input['lineEnding'], 'crlf');
    await h.dispose(tester);
  });

  testWidgets(
    'Документы: переименование — метаданные, предпросмотр, конфликт и применение',
    (tester) async {
      stage5SetSurface(tester, const Size(800, 2000));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('doc1.txt', contents: 'one');
        await harness.writeFile('doc2.txt', contents: 'two');
        await harness.writeFile('akt_002_doc2.txt', contents: 'busy');
        return harness;
      }))!;
      final doc1 = p.join(h.sandbox.path, 'doc1.txt');
      final doc2 = p.join(h.sandbox.path, 'doc2.txt');

      await tester.pumpWidget(
        h.app(DocumentToolsScreen(initialFiles: <String>[doc1, doc2])),
      );
      await stage5PumpAsync(tester);
      await stage5TapText(tester, 'Переименование');

      expect(stage5Field('Шаблон имени'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Переименовать').onPressed, isNull);
      await stage5EnterText(
        tester,
        'Шаблон имени',
        '{doc_type}_{counter:03d}_{orig_name}.{ext}',
      );
      await stage5EnterText(
        tester,
        'Метаданные (key=value; key2=value2)',
        'doc_type',
      );
      await stage5Tap(tester, find.text('Предпросмотр'));
      await stage5WaitForText(tester, 'Некорректные метаданные');
      expect(find.text('Было → Станет'), findsNothing);
      expect(stage5FilledButton(tester, 'Переименовать').onPressed, isNull);
      await stage5DismissSnackBar(tester);

      await stage5EnterText(
        tester,
        'Метаданные (key=value; key2=value2)',
        'doc_type=акт',
      );
      await stage5TapText(
        tester,
        'Транслитерировать в латиницу (ГОСТ 7.79-2000)',
      );
      await stage5Tap(tester, find.text('Предпросмотр'));
      expect(find.text('Было → Станет'), findsOneWidget);
      expect(find.text('Будет переименовано файлов: 2 из 2'), findsOneWidget);
      expect(find.text('akt_001_doc1.txt'), findsOneWidget);
      expect(find.text('akt_002_doc2_2.txt'), findsOneWidget);
      expect(find.text('коллизия'), findsOneWidget);
      expect(stage5FilledButton(tester, 'Переименовать').onPressed, isNotNull);

      // Изменение шаблона сбрасывает предпросмотр.
      await stage5EnterText(tester, 'Шаблон имени', '{orig_name}.{ext}');
      expect(find.text('Было → Станет'), findsNothing);
      expect(stage5FilledButton(tester, 'Переименовать').onPressed, isNull);
      await stage5EnterText(
        tester,
        'Шаблон имени',
        '{doc_type}_{counter:03d}_{orig_name}.{ext}',
      );
      await stage5Tap(tester, find.text('Предпросмотр'));
      expect(find.text('Было → Станет'), findsOneWidget);

      await stage5Tap(tester, find.text('Переименовать'));
      await tester.pumpAndSettle();
      expect(find.text('Подтверждение переименования'), findsOneWidget);
      expect(
        find.text(
          'Будет переименовано файлов: 2. Операция изменяет имена выбранных файлов.',
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Переименовать'),
        ),
      );
      await tester.pump();
      await stage5WaitForText(tester, 'Переименовано файлов: 2');

      final renamed1 = File(p.join(h.sandbox.path, 'akt_001_doc1.txt'));
      final renamed2 = File(p.join(h.sandbox.path, 'akt_002_doc2_2.txt'));
      final existing = File(p.join(h.sandbox.path, 'akt_002_doc2.txt'));
      expect(renamed1.existsSync(), isTrue);
      expect(renamed1.readAsStringSync(), 'one');
      expect(renamed2.existsSync(), isTrue);
      expect(renamed2.readAsStringSync(), 'two');
      expect(existing.existsSync(), isTrue);
      expect(existing.readAsStringSync(), 'busy');
      expect(File(doc1).existsSync(), isFalse);
      expect(File(doc2).existsSync(), isFalse);
      expect(find.text('akt_001_doc1.txt'), findsOneWidget);
      expect(find.text('akt_002_doc2_2.txt'), findsOneWidget);
      expect(find.text('Было → Станет'), findsNothing);
      await h.dispose(tester);
    },
  );

  testWidgets('Документы: Mail Merge — параметры и валидация двух файлов', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(800, 1800));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('template.docx', contents: 'docx');
      await harness.writeFile('data.xlsx', contents: 'xlsx');
      return harness;
    }))!;
    final template = p.join(h.sandbox.path, 'template.docx');
    final data = p.join(h.sandbox.path, 'data.xlsx');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[template, data])),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Mail Merge');

    expect(
      find.text(
        'Плейсхолдеры {{Колонка}} или {Колонка}; первая строка XLSX — заголовки.',
      ),
      findsOneWidget,
    );
    await stage5EnterText(
      tester,
      'Шаблон имени файла (необязательно)',
      'Акт_{Номер}',
    );
    await stage5EnterText(tester, 'Лист книги (необязательно)', 'Данные');
    await stage5Tap(tester, find.text('Собрать документы'));
    await stage5WaitForEnqueued(tester, h, 1);
    final job = h.enqueued.single;
    expect(job.kind, 'spreadsheet.mailMerge');
    expect(job.input['template'], template);
    expect(job.input['data'], data);
    expect(job.input['fileNameTemplate'], 'Акт_{Номер}');
    expect(job.input['sheetName'], 'Данные');
    expect(job.input.containsKey('outputDir'), isFalse);
    await stage5DismissSnackBar(tester);

    await tester.pumpWidget(
      h.app(
        DocumentToolsScreen(key: UniqueKey(), initialFiles: <String>[template]),
      ),
    );
    await stage5PumpAsync(tester);
    await stage5TapText(tester, 'Mail Merge');
    await stage5Tap(tester, find.text('Собрать документы'));
    await stage5WaitForText(
      tester,
      'Нужно ровно два файла: шаблон .docx и таблица данных .xlsx',
    );
    expect(h.enqueued, hasLength(1));
    await h.dispose(tester);
  });

  testWidgets(
    'Документы: сравнение и объединение XLSX — параметры и валидации',
    (tester) async {
      stage5SetSurface(tester, const Size(800, 1800));
      final h = (await tester.runAsync(() async {
        final harness = await Stage5Harness.create();
        await harness.writeFile('before.xlsx');
        await harness.writeFile('after.xlsx');
        await harness.writeFile('extra.xlsx');
        return harness;
      }))!;
      final before = p.join(h.sandbox.path, 'before.xlsx');
      final after = p.join(h.sandbox.path, 'after.xlsx');
      final extra = p.join(h.sandbox.path, 'extra.xlsx');

      await tester.pumpWidget(
        h.app(DocumentToolsScreen(initialFiles: <String>[before, after])),
      );
      await stage5PumpAsync(tester);
      await stage5TapText(tester, 'Сравнение таблиц');
      expect(
        find.textContaining('Отчёт сохраняется в XLSX и CSV'),
        findsOneWidget,
      );
      await stage5Tap(tester, find.text('Сравнить книги'));
      await stage5WaitForEnqueued(tester, h, 1);
      expect(h.enqueued.last.kind, 'spreadsheet.diff');
      expect(h.enqueued.last.input['left'], before);
      expect(h.enqueued.last.input['right'], after);
      expect(h.enqueued.last.input.containsKey('outputDir'), isFalse);
      await stage5DismissSnackBar(tester);

      await tester.pumpWidget(
        h.app(
          DocumentToolsScreen(
            key: UniqueKey(),
            initialFiles: <String>[before, after, extra],
          ),
        ),
      );
      await stage5PumpAsync(tester);
      await stage5TapText(tester, 'Объединение таблиц');
      await stage5SelectDropdown(
        tester,
        'Стратегия объединения',
        'Отдельные листы',
      );
      await stage5Tap(tester, find.text('Объединить книги'));
      await stage5WaitForEnqueued(tester, h, 2);
      final merge = h.enqueued.last;
      expect(merge.kind, 'spreadsheet.merge');
      expect(merge.input['inputs'], <String>[before, after, extra]);
      expect(merge.input['strategy'], 'separateSheets');
      expect(merge.input.containsKey('outputDir'), isFalse);
      await stage5DismissSnackBar(tester);

      await tester.pumpWidget(
        h.app(
          DocumentToolsScreen(key: UniqueKey(), initialFiles: <String>[before]),
        ),
      );
      await stage5PumpAsync(tester);
      await stage5TapText(tester, 'Объединение таблиц');
      await stage5Tap(tester, find.text('Объединить книги'));
      await stage5WaitForText(
        tester,
        'Нужно минимум два файла .xlsx, .csv или .tsv',
      );
      expect(h.enqueued, hasLength(2));
      await h.dispose(tester);
    },
  );

  testWidgets('Документы: конвертация изображений с опциями движка', (
    tester,
  ) async {
    stage5SetSurface(tester, const Size(900, 1800));
    final h = (await tester.runAsync(() async {
      final harness = await Stage5Harness.create();
      await harness.writeFile('photo.png', contents: 'png');
      return harness;
    }))!;
    final image = p.join(h.sandbox.path, 'photo.png');

    await tester.pumpWidget(
      h.app(DocumentToolsScreen(initialFiles: <String>[image])),
    );
    await stage5PumpAsync(tester);

    await stage5SelectDropdown(tester, 'Целевой формат', 'WEBP');
    expect(
      find.textContaining('Конвертер: Движок изображений'),
      findsOneWidget,
    );
    expect(find.text('Параметры изображения'), findsOneWidget);
    await stage5EnterText(tester, 'Качество (1–100)', '85');
    await stage5EnterText(tester, 'Максимальная ширина, px', '1280');
    await stage5TapText(tester, 'Удалить метаданные (EXIF/IPTC/XMP)');
    await stage5TapText(tester, 'В оттенки серого');
    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForEnqueued(tester, h, 1);

    final job = h.enqueued.single;
    expect(job.kind, 'convert.file');
    expect(job.input['source'], image);
    expect(job.input['targetFormat'], 'webp');
    expect(job.input['quality'], 85);
    expect(job.input['maxWidth'], 1280);
    expect(job.input['stripMetadata'], isTrue);
    expect(job.input['grayscale'], isTrue);
    expect(job.input['autoOrient'], isTrue);
    await stage5DismissSnackBar(tester);

    await stage5EnterText(tester, 'Качество (1–100)', '150');
    await stage5Tap(tester, find.text('Конвертировать'));
    await stage5WaitForText(
      tester,
      'Качество должно быть целым числом от 1 до 100.',
    );
    expect(h.enqueued, hasLength(1));
    await h.dispose(tester);
  });
}
