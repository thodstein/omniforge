import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/data/rename_template.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ГОСТ 7.79-2000 (система Б): транслитерация', () {
    test('контрольная фраза', () {
      const source = 'Съешь же ещё этих мягких французских булок, да выпей чаю';
      const expected =
          'S``esh` zhe eshhyo e`tix myagkix franczuzskix bulok, da vy`pej chayu';
      expect(RenameTemplate.transliterate(source), expected);
    });

    test('буквы й/ц/щ/ъ/ь/ы/э/ю/я, регистр и контекст ц', () {
      expect(RenameTemplate.transliterate('Русский текст'), 'Russkij tekst');
      expect(RenameTemplate.transliterate('Йод'), 'Jod');
      expect(RenameTemplate.transliterate('Хорошо'), 'Xorosho');
      expect(RenameTemplate.transliterate('Щука'), 'Shhuka');
      expect(RenameTemplate.transliterate('ёлка'), 'yolka');
      expect(RenameTemplate.transliterate('ЁЖ'), 'YoZh');
      expect(RenameTemplate.transliterate('мышь'), 'my`sh`');
      expect(RenameTemplate.transliterate('объект'), 'ob``ekt');
      expect(RenameTemplate.transliterate('мэр'), 'me`r');
      expect(RenameTemplate.transliterate('юла'), 'yula');
      expect(RenameTemplate.transliterate('яблоко'), 'yabloko');
      // ц перед и/е/ы/й → c, иначе cz.
      expect(RenameTemplate.transliterate('цирк'), 'cirk');
      expect(RenameTemplate.transliterate('центр'), 'centr');
      expect(RenameTemplate.transliterate('цифра'), 'cifra');
      expect(RenameTemplate.transliterate('конец'), 'konecz');
      expect(RenameTemplate.transliterate('цапля'), 'czaplya');
      expect(RenameTemplate.transliterate('Цирк'), 'Cirk');
      expect(RenameTemplate.transliterate('Царь'), 'Czar`');
      expect(RenameTemplate.transliterate('Французских'), 'Franczuzskix');
      // Латиница, цифры и знаки не меняются.
      expect(
        RenameTemplate.transliterate('file-2026_ok (v2).txt'),
        'file-2026_ok (v2).txt',
      );
    });
  });

  group('Санитизация имён Windows', () {
    test('запрещённые символы, управляющие, конечные точки/пробелы', () {
      expect(
        RenameTemplate.sanitizeFileName('a<b>c:d"e/f\\g|h?i*j'),
        'a_b_c_d_e_f_g_h_i_j',
      );
      expect(
        RenameTemplate.sanitizeFileName('a\u0000b\u001Fc\u007Fd'),
        'a_b_c_d',
      );
      expect(RenameTemplate.sanitizeFileName('отчёт...   '), 'отчёт');
      expect(RenameTemplate.sanitizeFileName('..'), 'file');
      expect(RenameTemplate.sanitizeFileName('.'), 'file');
      expect(RenameTemplate.sanitizeFileName(''), 'file');
      expect(RenameTemplate.sanitizeFileName('   '), 'file');
      expect(
        RenameTemplate.sanitizeFileName('', fallback: 'без_имени'),
        'без_имени',
      );
      expect(
        RenameTemplate.sanitizeFileName('Отчёт за 2026.docx'),
        'Отчёт за 2026.docx',
      );
      expect(RenameTemplate.sanitizeFileName('файл 😀.txt'), 'файл 😀.txt');
    });

    test('зарезервированные имена устройств', () {
      final reserved = <String, String>{
        'CON': '_CON',
        'con': '_con',
        'CON.txt': '_CON.txt',
        'Prn.log': '_Prn.log',
        'AUX': '_AUX',
        'nul.tar.gz': '_nul.tar.gz',
        'COM1': '_COM1',
        'com9.txt': '_com9.txt',
        'LPT1': '_LPT1',
        'lpt9.log': '_lpt9.log',
        'CONIN\$': '_CONIN\$',
        'conout\$': '_conout\$',
        'CON .txt': '_CON .txt',
      };
      reserved.forEach((input, expected) {
        expect(
          RenameTemplate.sanitizeFileName(input),
          expected,
          reason: 'Санитизация $input',
        );
      });
      // Не зарезервированные имена остаются как есть.
      for (final name in <String>[
        'COM0',
        'COM10',
        'LPT0',
        'LPT10',
        'CONSOLE',
        '.CON',
        'кон',
      ]) {
        expect(RenameTemplate.sanitizeFileName(name), name);
      }
    });
  });

  group('RenameTemplate.render: переменные и экранирование', () {
    final date = DateTime(2026, 3, 7);

    test('orig_name, ext, orig_ext, orig_filename, date, year, doc_type', () {
      expect(
        RenameTemplate.render(
          '{orig_name}_{date}_{year}_{doc_type}_{counter:03d}',
          originalName: 'Отчёт.final.pdf',
          metadata: const <String, String>{'doc_type': 'акт'},
          counter: 7,
          date: date,
        ),
        'Отчёт.final_2026-03-07_2026_акт_007',
      );
      expect(
        RenameTemplate.render(
          '{orig_name}_{ext}_{orig_ext}_{orig_filename}',
          originalName: 'document.tar.gz',
          date: date,
        ),
        'document.tar_gz_gz_document.tar.gz',
      );
      expect(
        RenameTemplate.render(
          '{orig_name}{ext}',
          originalName: 'README',
          date: date,
        ),
        'README',
      );
      expect(
        RenameTemplate.render(
          '{doc_type}_{orig_name}',
          originalName: 'a.txt',
          date: date,
        ),
        '_a',
      );
      // Дата/время без инъекции не падает и даёт YYYY-MM-DD.
      expect(
        RenameTemplate.render('{date}', originalName: 'x'),
        matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')),
      );
    });

    test('счётчик: форматы, ширина, паддинг и отрицательные значения', () {
      expect(
        RenameTemplate.render('{counter}', originalName: 'x', counter: 42),
        '42',
      );
      expect(
        RenameTemplate.render('{counter:d}', originalName: 'x', counter: 7),
        '7',
      );
      expect(
        RenameTemplate.render('{counter:03d}', originalName: 'x', counter: 7),
        '007',
      );
      expect(
        RenameTemplate.render('{counter:03}', originalName: 'x', counter: 7),
        '007',
      );
      expect(
        RenameTemplate.render(
          '{counter:03d}',
          originalName: 'x',
          counter: 1234,
        ),
        '1234',
      );
      expect(
        RenameTemplate.render('{counter:5d}', originalName: 'x', counter: 7),
        '    7',
      );
      expect(
        RenameTemplate.render('{counter:03d}', originalName: 'x', counter: -5),
        '-05',
      );
      final badFormats = <String>[
        '{counter:x}',
        '{counter:03x}',
        '{counter:-3d}',
        '{counter:1001d}',
        '{counter:0}',
      ];
      for (final template in badFormats) {
        expect(
          () => RenameTemplate.render(template, originalName: 'x'),
          throwsA(isA<RenameTemplateException>()),
          reason: template,
        );
      }
    });

    test('regex_match и группы', () {
      expect(
        RenameTemplate.render(
          '{regex_match}_{regex_match:1}_{regex_match:2}',
          originalName: 'отчёт_2026_07.pdf',
          regexPattern: r'(\d{4})_(\d{2})',
        ),
        '2026_07_2026_07',
      );
      expect(
        RenameTemplate.render(
          'x_{regex_match}',
          originalName: 'без цифр.pdf',
          regexPattern: r'\d+',
        ),
        'x_',
      );
      expect(
        RenameTemplate.render(
          '{regex_match}',
          originalName: 'файл.pdf',
          regexPattern: r'pdf$',
        ),
        'pdf',
      );
      expect(
        () => RenameTemplate.render('{regex_match}', originalName: 'a.pdf'),
        throwsA(isA<RenameTemplateException>()),
      );
      expect(
        () => RenameTemplate.render(
          '{regex_match:3}',
          originalName: 'отчёт_2026.pdf',
          regexPattern: r'(\d{4})',
        ),
        throwsA(isA<RenameTemplateException>()),
      );
      expect(
        () => RenameTemplate.render(
          '{regex_match:abc}',
          originalName: 'a.pdf',
          regexPattern: r'(a)',
        ),
        throwsA(isA<RenameTemplateException>()),
      );
      expect(
        () => RenameTemplate.render(
          '{regex_match}',
          originalName: 'a.pdf',
          regexPattern: '(',
        ),
        throwsA(isA<RenameTemplateException>()),
      );
    });

    test('произвольные метаданные и санитизация результата', () {
      expect(
        RenameTemplate.render(
          '{project}-{orig_name}',
          originalName: 'a.txt',
          metadata: const <String, String>{'project': 'OmniForge'},
        ),
        'OmniForge-a',
      );
      expect(
        RenameTemplate.render(
          '{project}',
          originalName: 'a.txt',
          metadata: const <String, String>{'project': 'a/b:c*'},
        ),
        'a_b_c_',
      );
      expect(
        RenameTemplate.render('sub/{orig_name}.{ext}', originalName: 'a.txt'),
        'sub_a.txt',
      );
      expect(
        RenameTemplate.render(
          '{name}',
          originalName: 'a.txt',
          metadata: const <String, String>{'name': '..'},
        ),
        'file',
      );
      expect(
        () => RenameTemplate.render('{unknown}', originalName: 'a.txt'),
        throwsA(isA<RenameTemplateException>()),
      );
      expect(
        () => RenameTemplate.render('{unknown:1}', originalName: 'a.txt'),
        throwsA(isA<RenameTemplateException>()),
      );
      expect(
        () => RenameTemplate.render('{date:1}', originalName: 'a.txt'),
        throwsA(isA<RenameTemplateException>()),
      );
    });

    test('экранирование фигурных скобок и ошибки синтаксиса', () {
      expect(
        RenameTemplate.render('{{literal}}-{orig_name}', originalName: 'a.txt'),
        '{literal}-a',
      );
      expect(
        RenameTemplate.render('file_{{counter}}.txt', originalName: 'a.txt'),
        'file_{counter}.txt',
      );
      expect(RenameTemplate.render('a}}b', originalName: 'a.txt'), 'a}b');
      expect(
        RenameTemplate.render('{{{{orig_name}}}}', originalName: 'a.txt'),
        '{{orig_name}}',
      );
      final bad = <String>['a{b', '{counter', 'a}b', '{}', '{date', 'a{b}}'];
      for (final template in bad) {
        expect(
          () => RenameTemplate.render(template, originalName: 'a.txt'),
          throwsA(isA<RenameTemplateException>()),
          reason: template,
        );
      }
    });

    test('опция transliterate', () {
      expect(
        RenameTemplate.render(
          '{orig_name}.{ext}',
          originalName: 'Отчёт.txt',
          transliterate: true,
        ),
        'Otchyot.txt',
      );
      expect(
        RenameTemplate.render(
          'документ_{counter:03d}',
          originalName: 'x.txt',
          counter: 7,
          transliterate: true,
        ),
        'dokument_007',
      );
      expect(
        RenameTemplate.render(
          '{orig_name}.{ext}',
          originalName:
              'Съешь же ещё этих мягких французских булок, да выпей чаю.txt',
          transliterate: true,
        ),
        'S``esh` zhe eshhyo e`tix myagkix franczuzskix bulok, '
        'da vy`pej chayu.txt',
      );
    });
  });

  group('RenameTemplate.plan: план пакетного переименования', () {
    test('базовый план, счётчик, дата, каталог и transliterate', () {
      final date = DateTime(2026, 12, 27);
      final plan = RenameTemplate.plan(
        <String>[p.join('docs', 'a.txt'), p.join('docs', 'b.txt')],
        '{date}_{counter:02d}_{orig_name}.{ext}',
        start: 5,
        date: date,
        checkExistingFiles: false,
      );
      expect(plan.items, hasLength(2));
      expect(plan.items[0].originalPath, p.join('docs', 'a.txt'));
      expect(plan.items[0].newName, '2026-12-27_05_a.txt');
      expect(plan.items[0].targetPath, p.join('docs', '2026-12-27_05_a.txt'));
      expect(plan.items[0].conflict, isFalse);
      expect(plan.items[0].changed, isTrue);
      expect(plan.items[1].newName, '2026-12-27_06_b.txt');
      expect(plan.hasConflicts, isFalse);
      expect(plan.hasChanges, isTrue);

      final translit = RenameTemplate.plan(
        <String>['Исходник.pdf'],
        '{orig_name}.{ext}',
        transliterate: true,
        checkExistingFiles: false,
      );
      expect(translit.items.single.newName, 'Isxodnik.pdf');
      // Кириллица сохраняется без transliterate.
      final cyr = RenameTemplate.plan(
        <String>['Исходник.pdf'],
        '{date}_{orig_name}.{ext}',
        date: date,
        checkExistingFiles: false,
      );
      expect(cyr.items.single.newName, '2026-12-27_Исходник.pdf');
    });

    test('неизменённое имя и пустой список', () {
      final plan = RenameTemplate.plan(
        <String>[p.join('dir', 'a.txt')],
        '{orig_filename}',
        checkExistingFiles: false,
      );
      expect(plan.items.single.newName, 'a.txt');
      expect(plan.items.single.changed, isFalse);
      expect(plan.hasChanges, isFalse);

      final empty = RenameTemplate.plan(<String>[], '{orig_name}');
      expect(empty.items, isEmpty);
      expect(empty.hasChanges, isFalse);
    });

    test('коллизии внутри пакета: суффиксы _2, _3 перед расширением', () {
      final plan = RenameTemplate.plan(
        <String>['a.txt', 'b.txt', 'c.txt'],
        'doc.tar.{ext}',
        checkExistingFiles: false,
      );
      expect(plan.items.map((item) => item.newName).toList(), <String>[
        'doc.tar.txt',
        'doc.tar_2.txt',
        'doc.tar_3.txt',
      ]);
      expect(plan.items.map((item) => item.conflict).toList(), <bool>[
        false,
        true,
        true,
      ]);
      expect(plan.hasConflicts, isTrue);

      // Без расширения суффикс добавляется в конец имени.
      final noExt = RenameTemplate.plan(
        <String>['a', 'b'],
        'README',
        checkExistingFiles: false,
      );
      expect(noExt.items.map((item) => item.newName), <String>[
        'README',
        'README_2',
      ]);
    });

    test('коллизии без учёта регистра и с исходными именами пакета', () {
      final casePlan = RenameTemplate.plan(
        <String>[p.join('d', 'doc.txt'), p.join('d', 'other.txt')],
        'DOC.txt',
        checkExistingFiles: false,
      );
      expect(casePlan.items[0].newName, 'DOC.txt');
      expect(casePlan.items[0].conflict, isFalse);
      expect(casePlan.items[1].newName, 'DOC_2.txt');
      expect(casePlan.items[1].conflict, isTrue);

      // Цель совпадает с исходным именем другого файла пакета.
      final swap = RenameTemplate.plan(
        <String>[p.join('d', 'one.txt'), p.join('d', 'two.txt')],
        'two.{ext}',
        checkExistingFiles: false,
      );
      expect(swap.items[0].newName, 'two_2.txt');
      expect(swap.items[0].conflict, isTrue);
      expect(swap.items[1].newName, 'two.txt');
      expect(swap.items[1].conflict, isFalse);

      // Разные каталоги не конфликтуют.
      final diffDirs = RenameTemplate.plan(
        <String>[p.join('d1', 'a.txt'), p.join('d2', 'b.txt')],
        'same.{ext}',
        checkExistingFiles: false,
      );
      expect(diffDirs.items[0].newName, 'same.txt');
      expect(diffDirs.items[1].newName, 'same.txt');
      expect(diffDirs.hasConflicts, isFalse);
    });

    test('regex_match в плане и санитизация/защита от выхода из каталога', () {
      final plan = RenameTemplate.plan(
        <String>['2025_отчёт.pdf', '2026_акт.pdf'],
        '{regex_match}_{orig_name}.{ext}',
        regexPattern: r'(\d{4})',
        checkExistingFiles: false,
      );
      expect(plan.items[0].newName, '2025_2025_отчёт.pdf');
      expect(plan.items[1].newName, '2026_2026_акт.pdf');

      final dir = p.join('docs');
      final evil = RenameTemplate.plan(
        <String>[p.join(dir, 'a.txt')],
        '{name}',
        metadata: const <String, String>{'name': '../../evil/bad:name*'},
        checkExistingFiles: false,
      );
      final item = evil.items.single;
      expect(item.newName.contains('/'), isFalse);
      expect(item.newName.contains(r'\'), isFalse);
      expect(item.newName.contains(':'), isFalse);
      expect(item.newName.contains('*'), isFalse);
      expect(p.dirname(item.targetPath), dir);

      final reserved = RenameTemplate.plan(
        <String>['x.txt'],
        'CON.{ext}',
        checkExistingFiles: false,
      );
      expect(reserved.items.single.newName, '_CON.txt');
    });

    test('проверка существующих файлов на диске и суффиксы', () {
      final dir = Directory.systemTemp.createTempSync('omniforge_rename_');
      try {
        File(p.join(dir.path, 'a.txt')).writeAsStringSync('A');
        File(p.join(dir.path, 'b.txt')).writeAsStringSync('B');
        File(p.join(dir.path, 'target.txt')).writeAsStringSync('old');
        File(p.join(dir.path, 'target_2.txt')).writeAsStringSync('old2');

        final plan = RenameTemplate.plan(<String>[
          p.join(dir.path, 'a.txt'),
          p.join(dir.path, 'b.txt'),
        ], 'target.{ext}');
        expect(plan.items[0].newName, 'target_3.txt');
        expect(plan.items[0].conflict, isTrue);
        expect(plan.items[1].newName, 'target_4.txt');
        expect(plan.items[1].conflict, isTrue);
        expect(plan.items[0].targetPath, p.join(dir.path, 'target_3.txt'));

        // Собственное неизменённое имя не считается коллизией.
        final unchanged = RenameTemplate.plan(<String>[
          p.join(dir.path, 'a.txt'),
        ], '{orig_filename}');
        expect(unchanged.items.single.newName, 'a.txt');
        expect(unchanged.items.single.conflict, isFalse);
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });

  group('RenameTemplate.apply', () {
    test('dryRun не меняет ФС, реальное применение переименовывает', () {
      final dir = Directory.systemTemp.createTempSync('omniforge_rename_');
      try {
        final a = File(p.join(dir.path, 'a.txt'))..writeAsStringSync('A');
        final b = File(p.join(dir.path, 'b.txt'))..writeAsStringSync('B');
        final plan = RenameTemplate.plan(
          <String>[a.path, b.path],
          'renamed_{counter:02d}_{orig_name}.{ext}',
          start: 1,
          date: DateTime(2026, 12, 27),
        );
        expect(plan.items.map((item) => item.newName).toList(), <String>[
          'renamed_01_a.txt',
          'renamed_02_b.txt',
        ]);

        final dry = RenameTemplate.apply(plan);
        expect(dry, hasLength(2));
        expect(a.existsSync(), isTrue);
        expect(b.existsSync(), isTrue);
        expect(
          File(p.join(dir.path, 'renamed_01_a.txt')).existsSync(),
          isFalse,
        );

        final applied = RenameTemplate.apply(plan, dryRun: false);
        expect(applied, hasLength(2));
        expect(a.existsSync(), isFalse);
        expect(b.existsSync(), isFalse);
        expect(
          File(p.join(dir.path, 'renamed_01_a.txt')).readAsStringSync(),
          'A',
        );
        expect(
          File(p.join(dir.path, 'renamed_02_b.txt')).readAsStringSync(),
          'B',
        );

        // Повторный dryRun после применения: элементы плана остались прежними,
        // но применять их повторно нельзя (исходников уже нет).
        expect(
          () => RenameTemplate.apply(plan, dryRun: false),
          throwsA(isA<RenameTemplateException>()),
        );
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });

    test('откат при ошибке на втором элементе', () {
      final dir = Directory.systemTemp.createTempSync('omniforge_rename_');
      try {
        final x = File(p.join(dir.path, 'x.txt'))..writeAsStringSync('X');
        final y = File(p.join(dir.path, 'y.txt'))..writeAsStringSync('Y');
        final blocker = File(p.join(dir.path, 'ny.txt'))
          ..writeAsStringSync('blocker');
        final plan = RenamePlan(
          items: <RenamePlanItem>[
            RenamePlanItem(
              originalPath: x.path,
              newName: 'nx.txt',
              targetPath: p.join(dir.path, 'nx.txt'),
            ),
            RenamePlanItem(
              originalPath: y.path,
              newName: 'ny.txt',
              targetPath: p.join(dir.path, 'ny.txt'),
            ),
          ],
        );
        expect(
          () => RenameTemplate.apply(plan, dryRun: false),
          throwsA(isA<RenameTemplateException>()),
        );
        // Первый файл откатился, второй и блокер не тронуты.
        expect(x.existsSync(), isTrue);
        expect(File(p.join(dir.path, 'nx.txt')).existsSync(), isFalse);
        expect(y.existsSync(), isTrue);
        expect(File(p.join(dir.path, 'ny.txt')).readAsStringSync(), 'blocker');
        expect(blocker.existsSync(), isTrue);
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });
}
