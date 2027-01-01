import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/pdf/pdf_redaction_planner.dart';
import 'package:omniforge/core/pdf/pii_detector.dart';
import 'package:omniforge/engines/pdf/pdf_engine.dart';

PdfStructuredText _doc(List<PdfTextLine> lines) => PdfStructuredText(
  pages: <PdfTextPage>[
    PdfTextPage(pageIndex: 0, width: 600, height: 800, lines: lines),
  ],
);

void main() {
  group('PdfRedactionPlanner', () {
    test('находит PII в строках и строит нормированные области', () {
      const text =
          'ИНН 7707083893, тел. +7 (495) 123-45-67, mail: user@example.com';
      final line = const PdfTextLine(
        pageIndex: 0,
        text: text,
        x: 60,
        y: 100,
        width: 480,
        height: 12,
        fontSize: 10,
      );
      final plan = PdfRedactionPlanner.fromPii(
        _doc(<PdfTextLine>[line]),
        padding: 2,
      );
      expect(plan.regions, hasLength(3));
      expect(plan.matches.map((m) => m.type).toSet(), <PiiType>{
        PiiType.inn,
        PiiType.phone,
        PiiType.email,
      });
      expect(plan.countsByType.values.reduce((a, b) => a + b), 3);
      for (final region in plan.regions) {
        expect(region.pageIndex, 0);
        expect(region.left, inInclusiveRange(0, 1));
        expect(region.right, inInclusiveRange(0, 1));
        expect(region.top, inInclusiveRange(0, 1));
        expect(region.bottom, inInclusiveRange(0, 1));
        expect(region.right, greaterThan(region.left));
        expect(region.bottom, greaterThan(region.top));
      }
      // Область ИНН начинается левее e-mail и не выходит за границы страницы.
      final innRegion = plan.regions.first;
      expect(innRegion.left, greaterThanOrEqualTo(0));
      expect(innRegion.left, lessThan(0.2));
      // Консервативная область: каждая совпавшая строка редактируется целиком
      // (line.x - padding .. line.x + line.width + padding), без расчёта по
      // средней ширине символа.
      const expectedLeft = (60 - 2) / 600;
      const expectedRight = (60 + 480 + 2) / 600;
      const expectedTop = (100 - 2) / 800;
      const expectedBottom = (100 + 12 + 2) / 800;
      for (final region in plan.regions) {
        expect(region.left, closeTo(expectedLeft, 1e-9));
        expect(region.right, closeTo(expectedRight, 1e-9));
        expect(region.top, closeTo(expectedTop, 1e-9));
        expect(region.bottom, closeTo(expectedBottom, 1e-9));
      }
      expect(plan.matches, hasLength(3));
    });

    test('пропорциональный шрифт: область покрывает всю строку целиком', () {
      // В пропорциональном шрифте символы разной ширины: PII в конце строки
      // при расчёте по средней ширине символа могло остаться вне области.
      const line = PdfTextLine(
        pageIndex: 0,
        text: 'WWWWWWWW префикс ИНН 7707083893 ii',
        x: 80,
        y: 200,
        width: 420,
        height: 14,
        fontSize: 11,
      );
      final plan = PdfRedactionPlanner.fromPii(
        _doc(const <PdfTextLine>[line]),
        types: const <PiiType>{PiiType.inn},
        padding: 3,
      );
      expect(plan.regions, hasLength(1));
      expect(plan.matches.single.type, PiiType.inn);
      final region = plan.regions.single;
      // Границы охватывают всю строку: от левого края текста до правого.
      expect(region.left, closeTo((80 - 3) / 600, 1e-9));
      expect(region.right, closeTo((80 + 420 + 3) / 600, 1e-9));
      expect(region.top, closeTo((200 - 3) / 800, 1e-9));
      expect(region.bottom, closeTo((200 + 14 + 3) / 800, 1e-9));
      // Заведомо шире «наивной» оценки по индексам совпадения (средняя
      // ширина символа), которая оставляла соседние символы за пределами
      // области редакции.
      final match = plan.matches.single;
      final naiveCharWidth = line.width / line.text.length;
      final naiveLeft =
          (line.x + naiveCharWidth * match.start.clamp(0, line.text.length)) /
          600;
      final naiveRight =
          (line.x + naiveCharWidth * match.end.clamp(0, line.text.length)) /
          600;
      expect(region.left, lessThan(naiveLeft));
      expect(region.right, greaterThan(naiveRight));
    });

    test('фильтрует типы PII и не выходит за границы страницы', () {
      final structured = _doc(const <PdfTextLine>[
        PdfTextLine(
          pageIndex: 0,
          text: 'СНИЛС 112-233-445 95 и mail@example.ru',
          x: 2,
          y: 2,
          width: 596,
          height: 12,
        ),
      ]);
      final onlyEmail = PdfRedactionPlanner.fromPii(
        structured,
        types: const <PiiType>{PiiType.bankCard},
      );
      expect(onlyEmail.regions, isEmpty);
      final plan = PdfRedactionPlanner.fromPii(
        structured,
        types: const <PiiType>{PiiType.snils},
        padding: 30,
      );
      expect(plan.regions, hasLength(1));
      expect(plan.matches.single.type, PiiType.snils);
      expect(plan.countsByType[PiiType.snils], 1);
      expect(plan.regions.single.top, 0);
      expect(plan.regions.single.left, inInclusiveRange(0, 1));
      expect(plan.regions.single.bottom, lessThan(0.1));
    });

    test('пустой документ и отрицательный padding', () {
      final empty = PdfRedactionPlanner.fromPii(
        const PdfStructuredText(pages: <PdfTextPage>[]),
      );
      expect(empty.isEmpty, isTrue);
      expect(empty.count, 0);
      expect(
        () => PdfRedactionPlanner.fromPii(
          _doc(const <PdfTextLine>[]),
          padding: -1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('fromCustomPatterns: regex-совпадения, объединение пересечений', () {
      final structured = _doc(<PdfTextLine>[
        const PdfTextLine(
          pageIndex: 0,
          text: 'ABC-123 и 45678',
          x: 10,
          y: 20,
          width: 120,
          height: 10,
        ),
      ]);
      final plan = PdfRedactionPlanner.fromCustomPatterns(structured, <RegExp>[
        RegExp(r'[A-Z]{3}-\d{3}'),
        RegExp(r'ABC-\d+'),
        RegExp(r'\d{5}'),
      ]);
      // Пересекающиеся диапазоны ABC-123 объединяются; 45678 — отдельно.
      expect(plan.regions, hasLength(2));
      expect(plan.matches, isEmpty);
      expect(plan.regions.every((r) => r.label == 'custom'), isTrue);
      // Каждая область custom-правила консервативно покрывает всю строку.
      for (final region in plan.regions) {
        expect(region.left, closeTo((10 - 2) / 600, 1e-9));
        expect(region.right, closeTo((10 + 120 + 2) / 600, 1e-9));
        expect(region.top, closeTo((20 - 2) / 800, 1e-9));
        expect(region.bottom, closeTo((20 + 10 + 2) / 800, 1e-9));
      }
      final again = PdfRedactionPlanner.fromCustomPatterns(structured, <RegExp>[
        RegExp('нет-совпадений'),
      ]);
      expect(again.isEmpty, isTrue);
      expect(
        () => PdfRedactionPlanner.fromCustomPatterns(structured, <RegExp>[
          RegExp('x'),
        ], padding: -1),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
