import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/search/ocr_models.dart';
import 'package:omniforge/core/storage/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.memory();
    // Открывает БД и применяет onCreate (включая FTS5-таблицу и триггеры).
    await db.customSelect('SELECT 1').get();
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> assertFtsIntegrity() async {
    // При несоответствии внешнего содержимого FTS5 бросает исключение.
    await db.customStatement(
      "INSERT INTO ocr_fts(ocr_fts) VALUES('integrity-check')",
    );
  }

  group('OCR-хранилище и FTS5', () {
    test('upsert сохраняет документ, страницы, блоки и реквизиты', () async {
      final id = await db.upsertOcrDocument(
        path: '/docs/dogovor.pdf',
        text: 'Договор поставки № 42 от 01.02.2026. Ёжик в тумане.',
        sha256: 'abc123',
        title: 'Договор поставки',
        mime: 'application/pdf',
        engine: 'rapidocr',
        language: 'ru',
        pageCount: 1,
        confidence: 0.93,
        pages: const <OcrPageRecord>[
          OcrPageRecord(
            pageNo: 1,
            width: 1240,
            height: 1754,
            text: 'Договор поставки № 42. Ёжик в тумане.',
            confidence: 0.9,
          ),
        ],
        blocks: const <OcrBlockRecord>[
          OcrBlockRecord(
            pageNo: 1,
            lineNo: 1,
            x0: 10,
            y0: 20,
            x1: 300,
            y1: 48,
            text: 'Договор поставки № 42',
            score: 0.97,
          ),
          OcrBlockRecord(
            pageNo: 1,
            lineNo: 2,
            x0: 10,
            y0: 60,
            x1: 280,
            y1: 88,
            text: 'Ёжик в тумане',
            score: 0.81,
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(
            pageNo: 1,
            kind: 'contract',
            value: '№ 42',
            normalized: '42',
            context: 'Договор поставки № 42',
            confidence: 0.95,
          ),
          OcrEntityRecord(
            pageNo: 1,
            kind: 'inn',
            value: '7707083893',
            normalized: '7707083893',
            confidence: 0.99,
          ),
        ],
      );
      expect(id, greaterThan(0));

      final row = await (db.select(
        db.ocrDocuments,
      )..where((t) => t.id.equals(id))).getSingle();
      expect(row.path, '/docs/dogovor.pdf');
      expect(row.sha256, 'abc123');
      expect(row.title, 'Договор поставки');
      expect(row.mime, 'application/pdf');
      expect(row.engine, 'rapidocr');
      expect(row.language, 'ru');
      expect(row.pageCount, 1);
      expect(row.confidence, 0.93);
      expect(row.content, contains('Ёжик в тумане'));
      expect(row.textNorm, 'договор поставки 42 от 01 02 2026 ежик в тумане');
      expect(row.createdAt, greaterThan(0));
      expect(row.updatedAt, row.createdAt);

      final pages = await db.select(db.ocrPages).get();
      expect(pages, hasLength(1));
      expect(pages.single.docId, id);
      expect(pages.single.pageNo, 1);
      expect(pages.single.width, 1240);
      expect(pages.single.height, 1754);
      expect(pages.single.confidence, 0.9);
      expect(pages.single.textNorm, 'договор поставки 42 ежик в тумане');

      final blocks = await db.select(db.ocrBlocks).get();
      expect(blocks, hasLength(2));
      expect(blocks.first.docId, id);
      expect(blocks.first.pageNo, 1);
      expect(blocks.first.lineNo, 1);
      expect(blocks.first.x0, 10);
      expect(blocks.first.y0, 20);
      expect(blocks.first.x1, 300);
      expect(blocks.first.y1, 48);
      expect(blocks.first.content, 'Договор поставки № 42');
      expect(blocks.first.score, 0.97);

      final allEntities = await db.listOcrEntities(id);
      expect(allEntities, hasLength(2));
      expect(allEntities.first.id, isNotNull);
      expect(allEntities.first.docId, id);
      expect(allEntities.map((e) => e.kind), <String>['contract', 'inn']);
      expect(allEntities.first.normalized, '42');
      expect(allEntities.first.context, 'Договор поставки № 42');

      final innOnly = await db.listOcrEntities(id, kind: 'inn');
      expect(innOnly, hasLength(1));
      expect(innOnly.single.value, '7707083893');
      expect(await db.listOcrEntities(id, kind: 'missing'), isEmpty);
      expect(await db.listOcrEntities(id + 999), isEmpty);

      await assertFtsIntegrity();
    });

    test('обновление по path заменяет текст, FTS и дочерние записи', () async {
      final id = await db.upsertOcrDocument(
        path: '/docs/note.txt',
        text: 'Старый текст про яблоки и сад.',
        sha256: 'old',
        title: 'Старый',
        pageCount: 1,
        pages: const <OcrPageRecord>[
          OcrPageRecord(pageNo: 1, width: 100, height: 100, text: 'яблоки'),
        ],
        blocks: const <OcrBlockRecord>[
          OcrBlockRecord(
            pageNo: 1,
            lineNo: 1,
            x0: 0,
            y0: 0,
            x1: 10,
            y1: 10,
            text: 'яблоки',
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(kind: 'old', value: 'яблоки'),
        ],
      );
      final original = await (db.select(
        db.ocrDocuments,
      )..where((t) => t.id.equals(id))).getSingle();

      expect(await db.searchOcrDocuments('яблоки'), hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 5));

      final sameId = await db.upsertOcrDocument(
        path: '/docs/note.txt',
        text: 'Новый текст про груши. Яблоня осталась в саду.',
        sha256: 'new',
        title: 'Новый',
        pageCount: 2,
        confidence: 0.8,
        pages: const <OcrPageRecord>[
          OcrPageRecord(
            pageNo: 2,
            width: 200,
            height: 300,
            text: 'груши',
            confidence: 0.7,
          ),
        ],
        blocks: const <OcrBlockRecord>[
          OcrBlockRecord(
            pageNo: 2,
            lineNo: 1,
            x0: 1,
            y0: 2,
            x1: 3,
            y1: 4,
            text: 'груши',
            score: 0.5,
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(pageNo: 2, kind: 'new', value: 'груши'),
        ],
      );
      expect(sameId, id);
      expect(await db.select(db.ocrDocuments).get(), hasLength(1));

      final updated = await (db.select(
        db.ocrDocuments,
      )..where((t) => t.id.equals(id))).getSingle();
      expect(updated.sha256, 'new');
      expect(updated.title, 'Новый');
      expect(updated.pageCount, 2);
      expect(updated.confidence, 0.8);
      expect(updated.createdAt, original.createdAt);
      expect(updated.updatedAt, greaterThanOrEqualTo(original.updatedAt));
      expect(updated.content, contains('груши'));
      expect(updated.textNorm, contains('груши'));

      final pages = await db.select(db.ocrPages).get();
      expect(pages, hasLength(1));
      expect(pages.single.pageNo, 2);
      expect(pages.single.width, 200);
      expect(pages.single.confidence, 0.7);

      final blocks = await db.select(db.ocrBlocks).get();
      expect(blocks, hasLength(1));
      expect(blocks.single.pageNo, 2);
      expect(blocks.single.content, 'груши');

      final entities = await db.listOcrEntities(id);
      expect(entities.map((e) => e.kind), <String>['new']);

      expect(await db.searchOcrDocuments('яблоки'), isEmpty);
      final fresh = await db.searchOcrDocuments('груши');
      expect(fresh, hasLength(1));
      expect(fresh.single.id, id);
      expect(fresh.single.title, 'Новый');
      expect(fresh.single.snippet, contains('[груши]'));
      await assertFtsIntegrity();
    });

    test('удаление документа каскадно чистит дочерние записи и FTS', () async {
      final id = await db.upsertOcrDocument(
        path: '/docs/delete-me.pdf',
        text: 'Удаляемый документ про договор.',
        title: 'Удаляемый',
        pageCount: 1,
        pages: const <OcrPageRecord>[
          OcrPageRecord(pageNo: 1, width: 10, height: 10, text: 'договор'),
        ],
        blocks: const <OcrBlockRecord>[
          OcrBlockRecord(
            pageNo: 1,
            lineNo: 1,
            x0: 0,
            y0: 0,
            x1: 1,
            y1: 1,
            text: 'договор',
          ),
        ],
        entities: const <OcrEntityRecord>[
          OcrEntityRecord(kind: 'contract', value: 'договор'),
        ],
      );
      expect(await db.searchOcrDocuments('договор'), hasLength(1));

      await db.deleteOcrDocument(id);
      expect(await db.select(db.ocrDocuments).get(), isEmpty);
      expect(await db.select(db.ocrPages).get(), isEmpty);
      expect(await db.select(db.ocrBlocks).get(), isEmpty);
      expect(await db.select(db.ocrEntities).get(), isEmpty);
      expect(await db.searchOcrDocuments('договор'), isEmpty);
      await assertFtsIntegrity();

      await db.deleteOcrDocument(id);
      expect(await db.select(db.ocrDocuments).get(), isEmpty);
    });

    test('поиск: регистр, ё/е, префиксы, несколько термов', () async {
      final id = await db.upsertOcrDocument(
        path: '/docs/russkii.txt',
        text: 'Договор поставки № 42. Ёжик в тумане. Сумма 50 000 рублей.',
        title: 'Русский документ',
      );

      final byLower = await db.searchOcrDocuments('договор');
      expect(byLower.single.id, id);
      expect(byLower.single.path, '/docs/russkii.txt');
      expect(byLower.single.title, 'Русский документ');
      expect(byLower.single.snippet, contains('[договор]'));
      expect(byLower.single.rank, lessThanOrEqualTo(0));

      expect(
        (await db.searchOcrDocuments('ДОГОВОР')).single.id,
        id,
        reason: 'регистр запроса не важен',
      );
      expect(
        (await db.searchOcrDocuments('ЕЖИК')).single.id,
        id,
        reason: 'ё в тексте находится как е',
      );
      expect((await db.searchOcrDocuments('ёжик')).single.id, id);
      expect((await db.searchOcrDocuments('дог')).single.id, id);
      expect((await db.searchOcrDocuments('до')).single.id, id);
      expect((await db.searchOcrDocuments('поставк')).single.id, id);
      expect((await db.searchOcrDocuments('поставки 42')).single.id, id);
      expect((await db.searchOcrDocuments('ежик тумане')).single.id, id);
      expect(await db.searchOcrDocuments('договор отсутствует'), isEmpty);
    });

    test('спецсимволы, операторы и SQL/FTS-инъекции не ломают поиск', () async {
      final id = await db.upsertOcrDocument(
        path: '/docs/safe.txt',
        text: 'Договор аренды офиса в Москве. Сумма 50 000 рублей. ИНН 7707083893.',
      );

      final dangerous = <String>[
        '',
        '   ',
        '!!!',
        '***',
        '"',
        "'",
        '(',
        ')',
        'OR',
        'AND NOT NEAR',
        'NEAR(договор аренды, 5)',
        '-договор',
        'договор:аренды',
        '^договор',
        'договор*',
        '"договор"*',
        'договор OR аренды',
        "договор'; DROP TABLE ocr_documents; --",
        'DROP TABLE ocr_documents',
        '" OR 1=1 --',
        '\\',
        '%',
        '_',
        '[]{}()^:*"\'',
      ];
      for (final query in dangerous) {
        final hits = await db.searchOcrDocuments(query);
        expect(hits, isA<List<OcrSearchHit>>(), reason: 'запрос: $query');
      }

      // После «инъекций» таблица и индекс целы, поиск работает.
      expect(await db.searchOcrDocuments('договор аренды'), hasLength(1));
      expect((await db.searchOcrDocuments('договор аренды')).single.id, id);
      expect(
        (await db.searchOcrDocuments('DROP')).isEmpty,
        isTrue,
        reason: 'оператор DROP не является термом документа',
      );
      // Термин «договор» из инъекции всё же ищется как обычный терм.
      expect(
        (await db.searchOcrDocuments("договор'; DROP TABLE ocr_documents; --")),
        isEmpty,
      );
      expect(await db.select(db.ocrDocuments).get(), hasLength(1));

      expect(await db.searchOcrDocuments('договор', limit: 0), isEmpty);
      expect(await db.searchOcrDocuments('договор', limit: -5), isEmpty);
      await assertFtsIntegrity();
    });

    test('релевантность bm25, сортировка и лимит', () async {
      final sparse = await db.upsertOcrDocument(
        path: '/docs/sparse.txt',
        text: 'Договор аренды помещения сроком на один год с оплатой.',
      );
      final dense = await db.upsertOcrDocument(
        path: '/docs/dense.txt',
        text: 'Договор договор договор',
      );
      final prefixed = await db.upsertOcrDocument(
        path: '/docs/prefixed.txt',
        text: 'Акт приёма-передачи к договору подряда.',
      );

      final hits = await db.searchOcrDocuments('договор');
      expect(hits.map((h) => h.id).toSet(), <int>{sparse, dense, prefixed});
      expect(
        hits.first.id,
        dense,
        reason: 'высокая частота терма в коротком документе — лучший bm25',
      );
      expect(
        hits.map((h) => h.id),
        contains(prefixed),
        reason: 'префикс «договор*» находит «договору»',
      );
      for (var i = 0; i + 1 < hits.length; i++) {
        expect(hits[i].rank, lessThanOrEqualTo(hits[i + 1].rank));
      }
      expect(hits.first.snippet, contains('['));

      final limited = await db.searchOcrDocuments('договор', limit: 2);
      expect(limited, hasLength(2));
      expect(limited.first.id, dense);

      final single = await db.searchOcrDocuments('акт');
      expect(single.single.id, prefixed);
    });
  });
}
