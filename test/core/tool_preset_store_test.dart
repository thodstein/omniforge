import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/content/tool_preset_store.dart';
import 'package:omniforge/core/storage/app_database.dart';

ToolPreset _preset({
  String id = 'p1',
  String name = 'Пресет',
  Map<String, String> params = const <String, String>{'quality': '80'},
  DateTime? createdAt,
}) {
  return ToolPreset(
    id: id,
    name: name,
    params: params,
    createdAt: createdAt ?? DateTime(2027, 1, 1, 12),
  );
}

void main() {
  group('ToolPresetStore', () {
    late AppDatabase db;
    late ToolPresetStore store;

    setUp(() {
      db = AppDatabase.memory();
      store = ToolPresetStore(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('пустое хранилище и проверка toolId', () async {
      expect(await store.list('pdf.compress'), isEmpty);
      for (final bad in <String>['', 'PDF', 'with space', 'a' * 65, 'кир']) {
        await expectLater(
          store.list(bad),
          throwsA(isA<ArgumentError>()),
          reason: bad,
        );
      }
      expect(ToolPresetStore.isValidToolId('pdf.compress'), isTrue);
      expect(ToolPresetStore.isValidToolId('image_adjust-v2'), isTrue);
      expect(ToolPresetStore.isValidToolId('bad/id'), isFalse);
    });

    test('save, list, update, rename и remove', () async {
      final saved = await store.save('image.convert', _preset());
      expect(saved.name, 'Пресет');
      await store.save(
        'image.convert',
        _preset(id: 'p2', name: 'Второй', params: const {'quality': '90'}),
      );
      await store.save('pdf.compress', _preset(id: 'p1', name: 'PDF'));

      final image = await store.list('image.convert');
      expect(image.map((item) => item.id), <String>['p1', 'p2']);
      expect(image.first.params, <String, String>{'quality': '80'});
      expect(await store.list('pdf.compress'), hasLength(1));

      // Обновление по id сохраняет позицию и не плодит дубликаты.
      await store.save(
        'image.convert',
        _preset(
          id: 'p1',
          name: 'Обновлённый',
          params: const {'quality': '75', 'format': 'webp'},
        ),
      );
      final updatedList = await store.list('image.convert');
      expect(updatedList.map((item) => item.id), <String>['p1', 'p2']);
      expect(updatedList.first.name, 'Обновлённый');
      expect(updatedList.first.params, <String, String>{
        'quality': '75',
        'format': 'webp',
      });

      final renamed = await store.rename('image.convert', 'p2', 'Новое имя');
      expect(renamed!.name, 'Новое имя');
      expect(await store.rename('image.convert', 'missing', 'x'), isNull);

      expect(await store.remove('image.convert', 'p2'), isTrue);
      expect(await store.remove('image.convert', 'p2'), isFalse);
      expect(
        (await store.list('image.convert')).map((item) => item.id),
        <String>['p1'],
      );
      expect(await store.remove('missing.tool', 'p1'), isFalse);

      // Хранилище — валидный JSON в настройке tool.presets.
      final raw = await db.getSetting(ToolPresetStore.settingsKey);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(
        decoded.keys,
        containsAll(<String>['image.convert', 'pdf.compress']),
      );
    });

    test('валидация пресетов и лимиты', () async {
      await expectLater(
        store.save('image.convert', _preset(id: 'плохой id')),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save('image.convert', _preset(id: '')),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save('image.convert', _preset(name: '   ')),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save('image.convert', _preset(name: 'x' * 81)),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save(
          'image.convert',
          _preset(
            params: <String, String>{for (var i = 0; i < 129; i++) 'k$i': '$i'},
          ),
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save(
          'image.convert',
          _preset(params: <String, String>{'k' * 65: 'v'}),
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.save(
          'image.convert',
          _preset(params: <String, String>{'k': 'v' * 4097}),
        ),
        throwsA(isA<FormatException>()),
      );
      // Имя обрезается по краям.
      final saved = await store.save(
        'image.convert',
        _preset(name: '  С именем  '),
      );
      expect(saved.name, 'С именем');

      for (var i = 0; i < ToolPresetStore.maxPresetsPerTool; i++) {
        await store.save('limit.tool', _preset(id: 'p$i', name: 'Пресет $i'));
      }
      await expectLater(
        store.save('limit.tool', _preset(id: 'extra', name: 'Лишний')),
        throwsA(isA<StateError>()),
      );
      // Замена существующего на пределе разрешена.
      await store.save('limit.tool', _preset(id: 'p0', name: 'Заменён'));
      expect((await store.list('limit.tool')).first.name, 'Заменён');
    });

    test('экспорт и импорт JSON: слияние, замена, валидация', () async {
      await store.save(
        'pdf.compress',
        _preset(
          id: 'b',
          name: 'Второй',
          params: const <String, String>{'preset': 'screen'},
        ),
      );
      await store.save(
        'pdf.compress',
        _preset(
          id: 'a',
          name: 'Первый',
          params: const <String, String>{'preset': 'ebook'},
        ),
      );
      await store.save('image.convert', _preset(id: 'p1', name: 'WebP'));

      final exported = await store.exportJson();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded.keys.toList(), <String>['image.convert', 'pdf.compress']);
      final pdfPresets = decoded['pdf.compress'] as List<dynamic>;
      expect(
        pdfPresets.map((item) => (item as Map<String, dynamic>)['id']),
        <String>['a', 'b'],
      );
      expect(await store.exportJson(toolId: 'image.convert'), contains('p1'));
      expect(await store.exportJson(toolId: 'missing'), '{}');

      // Импорт в новое хранилище (слияние добавляет пресеты).
      final db2 = AppDatabase.memory();
      addTearDown(db2.close);
      final store2 = ToolPresetStore(db2);
      await store2.save('image.convert', _preset(id: 'p1', name: 'Старый'));
      final count = await store2.importJson(exported);
      expect(count, 3);
      expect(
        (await store2.list('pdf.compress')).map((item) => item.id),
        <String>['a', 'b'],
      );
      expect((await store2.list('image.convert')).single.name, 'WebP');

      // Замена полностью очищает прежние данные.
      final replaceCount = await store2.importJson(
        '{"other.tool":[{"id":"x","name":"X","params":{"a":"1"},'
        '"createdAt":"2027-01-02T00:00:00.000"}]}',
        merge: false,
      );
      expect(replaceCount, 1);
      expect(await store2.list('pdf.compress'), isEmpty);
      expect((await store2.list('other.tool')).single.name, 'X');
    });

    test('импорт отклоняет битый JSON, неверные поля и превышение 1 МБ', () async {
      await expectLater(store.importJson(''), throwsA(isA<FormatException>()));
      await expectLater(
        store.importJson('{broken'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson('[]'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson('{"BadId":[]}'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson('{"ok.tool":{}}'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson(
          '{"ok.tool":[{"id":"p1","name":"X","params":{"a":1},'
          '"createdAt":"2027-01-01T00:00:00"}]}',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson(
          '{"ok.tool":[{"id":"p1","name":"X","params":{},'
          '"createdAt":"not-a-date"}]}',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        store.importJson(
          '{"ok.tool":['
          '{"id":"p1","name":"X","params":{},"createdAt":"2027-01-01T00:00:00"},'
          '{"id":"p1","name":"Y","params":{},"createdAt":"2027-01-01T00:00:00"}'
          ']}',
        ),
        throwsA(isA<FormatException>()),
      );
      final tooMany = jsonEncode(<String, Object?>{
        'ok.tool': <Object?>[
          for (var i = 0; i < 101; i++)
            <String, Object?>{
              'id': 'p$i',
              'name': 'Пресет $i',
              'params': <String, String>{},
              'createdAt': '2027-01-01T00:00:00',
            },
        ],
      });
      await expectLater(
        store.importJson(tooMany),
        throwsA(isA<FormatException>()),
      );
      final huge = '{"ok.tool":[]}${' ' * (1024 * 1024)}';
      await expectLater(
        store.importJson(huge),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('превышает лимит'),
          ),
        ),
      );
      expect(await store.list('ok.tool'), isEmpty);
      expect(await db.getSetting(ToolPresetStore.settingsKey), isNull);
    });

    test('повреждённая настройка не роняет хранилище', () async {
      await db.setSetting(ToolPresetStore.settingsKey, '{oops');
      expect(await store.list('image.convert'), isEmpty);
      await db.setSetting(ToolPresetStore.settingsKey, '[1,2,3]');
      expect(await store.list('image.convert'), isEmpty);
      await db.setSetting(
        ToolPresetStore.settingsKey,
        '{"image.convert":[{"id":"ok","name":"Норм","params":{},"createdAt":'
        '"2027-01-01T00:00:00"},{"id":"bad id","name":"Плох","params":{},'
        '"createdAt":"2027-01-01T00:00:00"}]}',
      );
      final list = await store.list('image.convert');
      expect(list.map((item) => item.id), <String>['ok']);
    });
  });
}
