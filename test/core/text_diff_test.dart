import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/text_diff.dart';
import 'package:path/path.dart' as p;

void main() {
  group('TextDiff', () {
    test('одинаковые тексты: 100% совпадение и один фрагмент equal', () {
      final result = TextDiff.compare(
        'Договор поставки № 42',
        'Договор поставки № 42',
      );
      expect(result.identical, isTrue);
      expect(result.similarity, 1.0);
      expect(result.chunks, hasLength(1));
      expect(result.chunks.single.kind, TextDiffKind.equal);
      expect(result.addedChars, 0);
      expect(result.removedChars, 0);
    });

    test('пословное сравнение находит замену и вставку', () {
      final result = TextDiff.compare(
        'Акт сверки за декабрь 2025 года',
        'Акт сверки за декабрь 2026 года подписан',
      );
      expect(result.identical, isFalse);
      expect(result.addedChars, greaterThan(0));
      expect(result.chunks.any((c) => c.kind == TextDiffKind.delete), isTrue);
      expect(result.chunks.any((c) => c.kind == TextDiffKind.insert), isTrue);
      final report = result.toReport(labelA: 'v1.pdf', labelB: 'v2.pdf');
      expect(report, contains('Сравнение документов: v1.pdf → v2.pdf'));
      expect(report, contains('2025'));
      expect(report, contains('2026'));
    });

    test('посимвольное сравнение и симметрия', () {
      final forward = TextDiff.compare(
        'abcde',
        'abXde',
        mode: TextDiffMode.chars,
      );
      expect(forward.removedChars, 1);
      expect(forward.addedChars, 1);
      final backward = TextDiff.compare(
        'abXde',
        'abcde',
        mode: TextDiffMode.chars,
      );
      expect(backward.removedChars, 1);
      expect(backward.addedChars, 1);
    });

    test('пустые строки', () {
      expect(TextDiff.compare('', '').identical, isTrue);
      final inserted = TextDiff.compare('', 'текст');
      expect(inserted.addedChars, 'текст'.length);
      expect(inserted.removedChars, 0);
      final removed = TextDiff.compare('текст', '');
      expect(removed.removedChars, 'текст'.length);
      expect(removed.addedChars, 0);
    });
  });

  group('TextDiff с кириллицей и файлами', () {
    test('сохраняет отчёт в файл во временном каталоге', () async {
      final dir = await Directory.systemTemp.createTemp('omniforge_diff_test_');
      try {
        final out = File(p.join(dir.path, 'diff.txt'));
        await out.writeAsString(
          TextDiff.compare('Привет мир', 'Привет OmniForge').toReport(),
          flush: true,
        );
        expect(await out.readAsString(), contains('OmniForge'));
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
