import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/search/ru_text_normalizer.dart';

void main() {
  group('RuTextNormalizer.normalizeIndex', () {
    test('нижний регистр, ё→е, пунктуация и служебные символы → пробел', () {
      expect(
        RuTextNormalizer.normalizeIndex(
          '  Ёлки-палки, ЁЖИК!  № 42; «Договор»  ',
        ),
        'елки палки ежик 42 договор',
      );
      expect(RuTextNormalizer.normalizeIndex('Привет,\n\tмир!'), 'привет мир');
      expect(
        RuTextNormalizer.normalizeIndex('ИНН: 7707083893'),
        'инн 7707083893',
      );
      expect(RuTextNormalizer.normalizeIndex('ПОДЪЕЗД ЁЛКА'), 'подъезд елка');
      expect(RuTextNormalizer.normalizeIndex('Café №5'), 'café 5');
    });

    test('пустые строки и строки только из знаков дают пустую строку', () {
      expect(RuTextNormalizer.normalizeIndex(''), '');
      expect(RuTextNormalizer.normalizeIndex('   \n\t '), '');
      expect(RuTextNormalizer.normalizeIndex('...!!! --- ***'), '');
      expect(RuTextNormalizer.normalizeIndex('«»()[]{}'), '');
    });

    test('normalizeQuery совпадает с normalizeIndex', () {
      const sample = '  Договор-поставки №7, г. Москва; Ёж! ';
      expect(
        RuTextNormalizer.normalizeQuery(sample),
        RuTextNormalizer.normalizeIndex(sample),
      );
      expect(RuTextNormalizer.normalizeQuery('ПОСТАВКИ'), 'поставки');
    });
  });

  group('RuTextNormalizer.buildFtsMatchQuery', () {
    test('токены очищаются, нормализуются и получают префикс в кавычках', () {
      expect(
        RuTextNormalizer.buildFtsMatchQuery('Привет, МИР! Ёжка'),
        '"привет"* AND "мир"* AND "ежка"*',
      );
      expect(
        RuTextNormalizer.buildFtsMatchQuery('договор поставки 42'),
        '"договор"* AND "поставки"* AND "42"*',
      );
      expect(RuTextNormalizer.buildFtsMatchQuery('"Договор"'), '"договор"*');
    });

    test('повторы токенов удаляются, порядок сохраняется', () {
      expect(
        RuTextNormalizer.buildFtsMatchQuery('Договор договор ДОГОВОР ёж ЕЖ'),
        '"договор"* AND "еж"*',
      );
    });

    test('операторы FTS5 игнорируются, слова or/and остаются термами', () {
      expect(
        RuTextNormalizer.buildFtsMatchQuery('кошка OR собака AND NOT мышь'),
        '"кошка"* AND "собака"* AND "мышь"*',
      );
      expect(
        RuTextNormalizer.buildFtsMatchQuery('кошка or собака and мышь'),
        '"кошка"* AND "or"* AND "собака"* AND "and"* AND "мышь"*',
      );
      expect(
        RuTextNormalizer.buildFtsMatchQuery('NEAR(договор аренды, 5)'),
        '"договор"* AND "аренды"* AND "5"*',
      );
    });

    test('спецсимволы и инъекции FTS5 обезвреживаются', () {
      expect(
        RuTextNormalizer.buildFtsMatchQuery(
          'договор* -акт : ^2 "кавычки" (скобки) OR NEAR/3',
        ),
        '"договор"* AND "акт"* AND "2"* AND "кавычки"* AND "скобки"* AND "3"*',
      );
      final injected = RuTextNormalizer.buildFtsMatchQuery(
        "договор'; DROP TABLE ocr_documents; --",
      );
      expect(injected, isNotNull);
      expect(injected, isNot(contains("'")));
      expect(injected, isNot(contains(';')));
      expect(injected, startsWith('"договор"*'));
    });

    test('пустой запрос и запрос без термов дают null', () {
      expect(RuTextNormalizer.buildFtsMatchQuery(''), isNull);
      expect(RuTextNormalizer.buildFtsMatchQuery('   '), isNull);
      expect(RuTextNormalizer.buildFtsMatchQuery('...!!! * "()" :::'), isNull);
      expect(RuTextNormalizer.buildFtsMatchQuery('OR AND NOT NEAR'), isNull);
      expect(RuTextNormalizer.buildFtsMatchQuery('- - -'), isNull);
      expect(RuTextNormalizer.buildFtsMatchQuery('"***"'), isNull);
    });
  });
}
