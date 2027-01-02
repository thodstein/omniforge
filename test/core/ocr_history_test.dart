import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/ocr/ocr_history.dart';
import 'package:omniforge/core/storage/app_database.dart';

OcrHistoryEntry _entry(
  String id, {
  String sourceName = 'doc.png',
  String jobKind = 'ocr.recognize',
  String language = 'mixed',
  int pages = 1,
  int blocks = 3,
  int chars = 120,
  List<String> outputs = const <String>['/out/doc_ocr.txt'],
  bool ok = true,
}) {
  return OcrHistoryEntry(
    id: id,
    createdAt: '2027-01-02T10:00:00.000Z',
    sourceName: sourceName,
    jobKind: jobKind,
    language: language,
    pages: pages,
    blocks: blocks,
    chars: chars,
    outputPaths: outputs,
    ok: ok,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;

  setUp(() {
    database = AppDatabase.memory();
  });

  tearDown(() async {
    await database.close();
  });

  group('OcrHistoryEntry', () {
    test('toJson/fromJson: полный round-trip и ISO-дата', () {
      final entry = _entry(
        'job_42',
        sourceName: 'книга.cbz',
        jobKind: 'ocr.books',
        language: 'cyrillic',
        pages: 12,
        blocks: 87,
        chars: 4321,
        outputs: const <String>['/out/книга_ocr.txt', '/out/книга_ocr.md'],
        ok: false,
      );
      final json = entry.toJson();
      expect(json['createdAt'], '2027-01-02T10:00:00.000Z');
      expect(DateTime.tryParse(json['createdAt']! as String), isNotNull);
      final decoded = OcrHistoryEntry.fromJson(json);
      expect(decoded, entry);
      expect(decoded.outputPaths, entry.outputPaths);
      expect(decoded.toString(), contains('job_42'));
    });

    test('fromJson: некорректные поля — FormatException', () {
      expect(
        () => OcrHistoryEntry.fromJson(<String, Object?>{
          'id': 'job_1',
          'createdAt': 'not-a-date',
          'sourceName': 'a.png',
          'jobKind': 'ocr.recognize',
          'language': 'mixed',
          'pages': 1,
          'blocks': 0,
          'chars': 0,
          'outputPaths': <String>[],
          'ok': true,
        }),
        throwsFormatException,
      );
      expect(
        () => OcrHistoryEntry.fromJson(<String, Object?>{
          'id': '',
          'createdAt': '2027-01-02T10:00:00.000Z',
          'sourceName': 'a.png',
          'jobKind': 'ocr.recognize',
          'language': 'mixed',
          'pages': 1,
          'blocks': 0,
          'chars': 0,
          'outputPaths': <String>[],
          'ok': true,
        }),
        throwsFormatException,
      );
      expect(
        () => OcrHistoryEntry.fromJson(<String, Object?>{
          'id': 'job_1',
          'createdAt': '2027-01-02T10:00:00.000Z',
          'sourceName': 'a.png',
          'jobKind': 'ocr.recognize',
          'language': 'mixed',
          'pages': 'много',
          'blocks': 0,
          'chars': 0,
          'outputPaths': <String>[],
          'ok': true,
        }),
        throwsFormatException,
      );
      expect(
        () => OcrHistoryEntry.fromJson(<String, Object?>{
          'id': 'job_1',
          'createdAt': '2027-01-02T10:00:00.000Z',
          'sourceName': 'a.png',
          'jobKind': 'ocr.recognize',
          'language': 'mixed',
          'pages': 1,
          'blocks': 0,
          'chars': 0,
          'outputPaths': 'нет',
          'ok': true,
        }),
        throwsFormatException,
      );
    });
  });

  group('OcrHistoryStore', () {
    test(
      'пустая история, добавление, лимит и порядок «новые в начале»',
      () async {
        final store = OcrHistoryStore(database, limit: 3);
        expect(await store.list(), isEmpty);
        expect(await database.getSetting(OcrHistoryStore.settingKey), isNull);

        await store.add(_entry('job_1'));
        await store.add(_entry('job_2', sourceName: 'b.png'));
        await store.add(_entry('job_3', sourceName: 'c.png'));
        var list = await store.list();
        expect(list.map((item) => item.id), <String>[
          'job_3',
          'job_2',
          'job_1',
        ]);

        await store.add(_entry('job_4', sourceName: 'd.png'));
        list = await store.list();
        expect(list.map((item) => item.id), <String>[
          'job_4',
          'job_3',
          'job_2',
        ]);
        expect(list.first.sourceName, 'd.png');

        final raw = await database.getSetting(OcrHistoryStore.settingKey);
        expect(raw, isNotNull);
        final decoded = jsonDecode(raw!) as List;
        expect(decoded, hasLength(3));
        expect((decoded.first as Map)['id'], 'job_4');
      },
    );

    test('повторный id заменяет запись и перемещает её в начало', () async {
      final store = OcrHistoryStore(database, limit: 5);
      await store.add(_entry('job_1'));
      await store.add(_entry('job_2'));
      await store.add(_entry('job_1', chars: 999));
      final list = await store.list();
      expect(list.map((item) => item.id), <String>['job_1', 'job_2']);
      expect(list.first.chars, 999);
      expect(list, hasLength(2));
    });

    test('персистентность между экземплярами хранилища и clear()', () async {
      final store = OcrHistoryStore(database);
      await store.add(
        _entry('job_book', jobKind: 'ocr.books', sourceName: 'book.epub'),
      );
      final second = OcrHistoryStore(database);
      final list = await second.list();
      expect(list, hasLength(1));
      expect(list.single.jobKind, 'ocr.books');
      expect(list.single.sourceName, 'book.epub');

      await store.clear();
      expect(await store.list(), isEmpty);
      expect(await database.getSetting(OcrHistoryStore.settingKey), '[]');
    });

    test('битые данные в настройке пропускаются без исключения', () async {
      final store = OcrHistoryStore(database);
      await database.setSetting(OcrHistoryStore.settingKey, '{не json');
      expect(await store.list(), isEmpty);

      await database.setSetting(
        OcrHistoryStore.settingKey,
        jsonEncode(<Object?>[
          _entry('job_ok').toJson(),
          <String, Object?>{'id': 'broken'},
          'строка',
          _entry('job_ok2').toJson(),
        ]),
      );
      final list = await store.list();
      expect(list.map((item) => item.id), <String>['job_ok', 'job_ok2']);

      await database.setSetting(
        OcrHistoryStore.settingKey,
        jsonEncode(<String, Object?>{'not': 'list'}),
      );
      expect(await store.list(), isEmpty);
    });

    test('последовательные add не теряют записи (очередь изменений)', () async {
      final store = OcrHistoryStore(database, limit: 10);
      final futures = <Future<Object?>>[
        for (var i = 0; i < 6; i++) store.add(_entry('job_$i')),
      ];
      await Future.wait(futures);
      final list = await store.list();
      expect(list, hasLength(6));
      expect(list.map((item) => item.id).toSet(), <String>{
        for (var i = 0; i < 6; i++) 'job_$i',
      });
    });

    test('некорректный лимит — ArgumentError', () {
      expect(() => OcrHistoryStore(database, limit: 0), throwsArgumentError);
      expect(() => OcrHistoryStore(database, limit: -5), throwsArgumentError);
    });
  });
}
