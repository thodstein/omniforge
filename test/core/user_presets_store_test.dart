import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/content/user_presets_store.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/storage/app_database.dart';

FileConverterPreset _preset(
  String id, {
  String outputType = 'png',
  String template = '(p)(f)',
  String postAction = 'None',
  List<String> inputs = const <String>['jpg'],
  Map<String, Object?>? jobInput,
  String title = 'Пресет',
  String description = 'Описание',
  String? ffmpegCommand,
}) {
  return FileConverterPreset(
    id: id,
    sourceName: title,
    outputType: outputType,
    titleRu: title,
    titleEn: title,
    descriptionRu: description,
    descriptionEn: description,
    inputExtensions: inputs,
    settings: const <String, String>{'ImageQuality': '80'},
    ffmpegCustomCommand: ffmpegCommand,
    jobInput:
        jobInput ??
        <String, Object?>{'targetFormat': outputType, 'quality': 80},
    outputFileNameTemplate: template,
    postAction: postAction,
  );
}

const String _sampleXml = '''
<Settings>
  <ConversionPreset Name="To Mp4 (24fps)" OutputType="Mp4">
    <InputTypes>mp4</InputTypes>
    <InputPostConversionAction>MoveInArchiveFolder</InputPostConversionAction>
    <OutputFileNameTemplate>(p)(f) (24fps)</OutputFileNameTemplate>
    <Settings Key="VideoEncodingSpeed" Value="medium" />
  </ConversionPreset>
  <ConversionPreset Name="To Png Small" OutputType="Png">
    <InputTypes>jpg</InputTypes>
    <Settings Key="ImageQuality" Value="80" />
  </ConversionPreset>
</Settings>
''';

void main() {
  late AppDatabase db;
  late UserPresetStore store;

  setUp(() {
    db = AppDatabase.memory();
    store = UserPresetStore(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('UserPresetStore: CRUD', () {
    test('list/upsert/remove и замена по id', () async {
      expect(await store.list(), isEmpty);
      await store.upsert(_preset('my-preset', title: 'Первый'));
      await store.upsert(_preset('second.preset_2', title: 'Второй'));
      var presets = await store.list();
      expect(presets.map((preset) => preset.id), <String>[
        'my-preset',
        'second.preset_2',
      ]);
      expect(presets.first.titleRu, 'Первый');

      await store.upsert(_preset('my-preset', title: 'Обновлённый'));
      presets = await store.list();
      expect(presets, hasLength(2));
      expect(presets.first.titleRu, 'Обновлённый');
      expect(presets.first.jobInput['quality'], 80);

      await store.remove('my-preset');
      presets = await store.list();
      expect(presets.map((preset) => preset.id), <String>['second.preset_2']);

      // Удаление отсутствующего пресета не ошибка.
      await store.remove('missing-id');
      expect(await store.list(), hasLength(1));
    });

    test('валидация идентификатора и jobInput', () async {
      for (final badId in <String>[
        '',
        'bad id',
        'a' * 65,
        'кириллица',
        'a/b',
      ]) {
        await expectLater(
          store.upsert(_preset(badId)),
          throwsA(
            isA<UserPresetException>().having(
              (error) => error.message,
              'message',
              contains('идентификатор'),
            ),
          ),
          reason: badId,
        );
        await expectLater(
          store.remove(badId),
          throwsA(isA<UserPresetException>()),
          reason: badId,
        );
      }
      await expectLater(
        store.upsert(
          _preset(
            'bad-key',
            jobInput: const <String, Object?>{'targetFormat': 'png', 'evil': 1},
          ),
        ),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('недопустимый ключ jobInput'),
          ),
        ),
      );
      await expectLater(
        store.upsert(
          _preset(
            'bad-target',
            jobInput: const <String, Object?>{'targetFormat': '../evil'},
          ),
        ),
        throwsA(isA<UserPresetException>()),
      );
      await expectLater(
        store.upsert(_preset('no-inputs', inputs: const <String>[])),
        throwsA(isA<UserPresetException>()),
      );
    });
  });

  group('UserPresetStore: лимиты', () {
    test('лимит 200 пресетов (importJson и upsert)', () async {
      final presets = <Map<String, Object?>>[
        for (var i = 0; i < UserPresetStore.maxPresets; i++)
          <String, Object?>{
            'id': 'preset-$i',
            'outputType': 'png',
            'inputExtensions': <String>['jpg'],
            'jobInput': <String, Object?>{'targetFormat': 'png'},
          },
      ];
      final imported = await store.importJson(jsonEncode(presets));
      expect(imported, UserPresetStore.maxPresets);
      expect((await store.list()), hasLength(UserPresetStore.maxPresets));

      await expectLater(
        store.upsert(_preset('one-more')),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('лимит'),
          ),
        ),
      );

      final tooMany = <Map<String, Object?>>[
        ...presets,
        <String, Object?>{
          'id': 'overflow',
          'outputType': 'png',
          'inputExtensions': <String>['jpg'],
          'jobInput': <String, Object?>{'targetFormat': 'png'},
        },
      ];
      await expectLater(
        store.importJson(jsonEncode(tooMany), replace: true),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Слишком много пресетов'),
          ),
        ),
      );
      // Замена существующего пресета при полном списке разрешена.
      await store.upsert(_preset('preset-0', title: 'Обновлён'));
      expect((await store.list()).first.titleRu, 'Обновлён');
    });

    test('лимит размера JSON 2 МБ (импорт и запись)', () async {
      final hugeTitle = 'a' * (UserPresetStore.maxBytes + 16);
      final hugeJson = jsonEncode(<Object?>[
        <String, Object?>{
          'id': 'huge',
          'outputType': 'png',
          'inputExtensions': <String>['jpg'],
          'jobInput': <String, Object?>{'targetFormat': 'png'},
          'titleRu': hugeTitle,
        },
      ]);
      await expectLater(
        store.importJson(hugeJson),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('2 МБ'),
          ),
        ),
      );
      expect(await store.list(), isEmpty);

      // Запись через upsert: первый пресет помещается, второй превышает лимит.
      await store.upsert(
        _preset('big-1', title: 'x' * (UserPresetStore.maxBytes ~/ 4 + 1024)),
      );
      await expectLater(
        store.upsert(
          _preset('big-2', title: 'y' * (UserPresetStore.maxBytes ~/ 4 + 1024)),
        ),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('2 МБ'),
          ),
        ),
      );
    });
  });

  group('UserPresetStore: JSON import/export', () {
    test('exportJson → importJson roundtrip и слияние', () async {
      final preset = _preset(
        'custom-roundtrip',
        outputType: 'webp',
        template: '(p)(f) (small)',
        postAction: 'MoveInArchiveFolder',
        inputs: const <String>['png', 'jpg'],
        title: 'WebP Small',
        description: 'Описание пресета',
        ffmpegCommand: '-q:v 80',
        jobInput: const <String, Object?>{
          'targetFormat': 'webp',
          'quality': 80,
          'maxWidth': 1600,
        },
      );
      await store.upsert(preset);
      final exported = await store.exportJson();
      final decoded = jsonDecode(exported) as List<Object?>;
      expect(decoded, hasLength(1));
      final map = decoded.single! as Map<String, Object?>;
      expect(map['id'], 'custom-roundtrip');
      expect(map['outputFileNameTemplate'], '(p)(f) (small)');
      expect(map['postAction'], 'MoveInArchiveFolder');
      expect(map['inputExtensions'], <String>['png', 'jpg']);

      final freshDb = AppDatabase.memory();
      addTearDown(freshDb.close);
      final freshStore = UserPresetStore(freshDb);
      expect(await freshStore.importJson(exported), 1);
      final restored = (await freshStore.list()).single;
      expect(restored.id, preset.id);
      expect(restored.sourceName, preset.sourceName);
      expect(restored.outputType, preset.outputType);
      expect(restored.titleRu, preset.titleRu);
      expect(restored.titleEn, preset.titleEn);
      expect(restored.descriptionRu, preset.descriptionRu);
      expect(restored.descriptionEn, preset.descriptionEn);
      expect(restored.inputExtensions, preset.inputExtensions);
      expect(restored.settings, preset.settings);
      expect(restored.ffmpegCustomCommand, preset.ffmpegCustomCommand);
      expect(restored.jobInput, preset.jobInput);
      expect(restored.outputFileNameTemplate, preset.outputFileNameTemplate);
      expect(restored.postAction, preset.postAction);

      // replace=false: заменяет по id и добавляет новые.
      final mergeJson = jsonEncode(<Object?>[
        <String, Object?>{
          'id': 'custom-roundtrip',
          'outputType': 'webp',
          'inputExtensions': <String>['png'],
          'jobInput': <String, Object?>{'targetFormat': 'webp'},
          'titleRu': 'Обновлённый',
        },
        <String, Object?>{
          'id': 'second',
          'outputType': 'png',
          'inputExtensions': <String>['jpg'],
          'jobInput': <String, Object?>{'targetFormat': 'png'},
        },
      ]);
      expect(await freshStore.importJson(mergeJson), 2);
      final merged = await freshStore.list();
      expect(merged.map((item) => item.id), <String>[
        'custom-roundtrip',
        'second',
      ]);
      expect(merged.first.titleRu, 'Обновлённый');

      // replace=true: полная замена.
      expect(await freshStore.importJson(mergeJson, replace: true), 2);
      expect(await freshStore.list(), hasLength(2));
      expect(await freshStore.importJson('[]', replace: true), 0);
      expect(await freshStore.list(), isEmpty);
    });

    test('некорректный JSON отклоняется с понятными ошибками', () async {
      await expectLater(
        store.importJson('   '),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Пустой JSON'),
          ),
        ),
      );
      await expectLater(
        store.importJson('{'),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный JSON'),
          ),
        ),
      );
      await expectLater(
        store.importJson('{"id":"a"}'),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('JSON-массив'),
          ),
        ),
      );
      await expectLater(
        store.importJson('[1]'),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('объект пресета'),
          ),
        ),
      );
      await expectLater(
        store.importJson(
          jsonEncode(<Object?>[
            <String, Object?>{
              'id': 'bad id',
              'outputType': 'png',
              'inputExtensions': <String>['jpg'],
              'jobInput': <String, Object?>{'targetFormat': 'png'},
            },
          ]),
        ),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('недопустимый идентификатор'),
          ),
        ),
      );
      await expectLater(
        store.importJson(
          jsonEncode(<Object?>[
            <String, Object?>{
              'id': 'dup',
              'outputType': 'png',
              'inputExtensions': <String>['jpg'],
              'jobInput': <String, Object?>{'targetFormat': 'png'},
            },
            <String, Object?>{
              'id': 'dup',
              'outputType': 'png',
              'inputExtensions': <String>['jpg'],
              'jobInput': <String, Object?>{'targetFormat': 'png'},
            },
          ]),
        ),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Повторяющийся идентификатор'),
          ),
        ),
      );
      await expectLater(
        store.importJson(
          jsonEncode(<Object?>[
            <String, Object?>{
              'id': 'no-ext',
              'outputType': 'png',
              'inputExtensions': <String>[],
              'jobInput': <String, Object?>{'targetFormat': 'png'},
            },
          ]),
        ),
        throwsA(isA<UserPresetException>()),
      );
      await expectLater(
        store.importJson(
          jsonEncode(<Object?>[
            <String, Object?>{
              'id': 'bad-job',
              'outputType': 'png',
              'inputExtensions': <String>['jpg'],
              'jobInput': <String, Object?>{'targetFormat': 'png', 'evil': 1},
            },
          ]),
        ),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('недопустимый ключ jobInput'),
          ),
        ),
      );
      // После ошибок хранилище не изменилось.
      expect(await store.list(), isEmpty);
    });
  });

  group('UserPresetStore: XML import/export', () {
    test(
      'importXml: пресеты донора, template и postAction сохраняются',
      () async {
        expect(await store.importXml(_sampleXml), 2);
        final presets = await store.list();
        expect(presets.map((preset) => preset.id), <String>[
          'to-mp4-24fps',
          'to-png-small',
        ]);
        final mp4 = presets.first;
        expect(mp4.sourceName, 'To Mp4 (24fps)');
        expect(mp4.outputType, 'mp4');
        expect(mp4.outputFileNameTemplate, '(p)(f) (24fps)');
        expect(mp4.postAction, 'MoveInArchiveFolder');
        expect(mp4.postActionKind, FileConverterPostAction.moveInArchiveFolder);
        expect(mp4.jobInput['targetFormat'], 'mp4');
        expect(presets.last.jobInput['targetFormat'], 'png');
        expect(presets.last.jobInput['quality'], 80);
      },
    );

    test('importXml с namePrefix: id и заголовки с префиксом', () async {
      expect(await store.importXml(_sampleXml, namePrefix: 'Мой '), 2);
      var presets = await store.list();
      // Кириллический префикс не попадает в id (только [A-Za-z0-9._-]).
      expect(presets.map((preset) => preset.id), <String>[
        'to-mp4-24fps',
        'to-png-small',
      ]);
      expect(presets.first.titleRu, startsWith('Мой '));
      expect(presets.first.sourceName, startsWith('Мой '));

      await store.remove('to-mp4-24fps');
      await store.remove('to-png-small');
      expect(await store.importXml(_sampleXml, namePrefix: 'team-'), 2);
      presets = await store.list();
      expect(presets.map((preset) => preset.id), <String>[
        'team-to-mp4-24fps',
        'team-to-png-small',
      ]);
      expect(presets.first.titleRu, 'team-MP4 24 кадра/с');
      expect(presets.first.sourceName, 'team-To Mp4 (24fps)');

      // Повторный импорт с тем же префиксом не создаёт дубли.
      expect(await store.importXml(_sampleXml, namePrefix: 'team-'), 2);
      expect(await store.list(), hasLength(2));
    });

    test('importXml: некорректный XML и XML без пресетов', () async {
      await expectLater(
        store.importXml('   '),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Пустой XML'),
          ),
        ),
      );
      await expectLater(
        store.importXml('<Settings><ConversionPreset'),
        throwsA(
          isA<UserPresetException>().having(
            (error) => error.message,
            'message',
            contains('Некорректный XML'),
          ),
        ),
      );
      expect(await store.importXml('<Settings></Settings>'), 0);
      expect(await store.list(), isEmpty);
    });

    test('exportXml roundtrip через parseXml', () async {
      final original = FileConverterPresetCatalog.parseXml(_sampleXml).first;
      final xml = store.exportXml(original);
      final roundtrip = FileConverterPresetCatalog.parseXml(xml).single;
      expect(roundtrip.sourceName, original.sourceName);
      expect(roundtrip.outputType, original.outputType);
      expect(roundtrip.inputExtensions, original.inputExtensions);
      expect(roundtrip.outputFileNameTemplate, original.outputFileNameTemplate);
      expect(roundtrip.postAction, original.postAction);
      expect(roundtrip.settings, original.settings);
      expect(roundtrip.jobInput['targetFormat'], 'mp4');

      expect(
        () => store.exportXml(_preset('bad id')),
        throwsA(isA<UserPresetException>()),
      );
    });
  });

  group('UserPresetStore: повреждённое хранилище и merge', () {
    test('повреждённые данные в настройке не ломают list()', () async {
      await db.setSetting(UserPresetStore.settingsKey, '{bad json');
      expect(await store.list(), isEmpty);

      await db.setSetting(UserPresetStore.settingsKey, '{"not":"array"}');
      expect(await store.list(), isEmpty);

      await db.setSetting(
        UserPresetStore.settingsKey,
        jsonEncode(<Object?>[
          <String, Object?>{
            'id': 'valid',
            'outputType': 'png',
            'inputExtensions': <String>['jpg'],
            'jobInput': <String, Object?>{'targetFormat': 'png'},
          },
          <String, Object?>{'id': 'bad id'},
          'строка',
        ]),
      );
      final presets = await store.list();
      expect(presets.map((preset) => preset.id), <String>['valid']);
    });

    test(
      'mergePresets: пользовательские заменяют встроенные и добавляются',
      () {
        final builtIn = <FileConverterPreset>[
          _preset('a', title: 'A'),
          _preset('b', title: 'B'),
        ];
        final overrideB = _preset('b', title: 'B user');
        final addedC = _preset('c', title: 'C user');
        final merged = mergePresets(builtIn, <FileConverterPreset>[
          overrideB,
          addedC,
        ]);
        expect(merged.map((preset) => preset.id), <String>['a', 'b', 'c']);
        expect(merged[0].titleRu, 'A');
        expect(merged[1].titleRu, 'B user');
        expect(identical(merged[1], overrideB), isTrue);
        expect(merged[2].titleRu, 'C user');
        expect(merged, isNot(same(builtIn)));
        expect(() => merged.add(addedC), throwsUnsupportedError);

        // Пустой пользовательский список — копия встроенных.
        final sameList = mergePresets(builtIn, const <FileConverterPreset>[]);
        expect(sameList.map((preset) => preset.id), <String>['a', 'b']);
        // Дубликаты в пользовательском списке: последний побеждает.
        final dup = mergePresets(builtIn, <FileConverterPreset>[
          _preset('c', title: 'first'),
          _preset('c', title: 'second'),
        ]);
        expect(dup.map((preset) => preset.id), <String>['a', 'b', 'c']);
        expect(dup.last.titleRu, 'second');
      },
    );

    test('userConversionPresetsProvider читает пресеты из БД', () async {
      await store.upsert(_preset('provider-preset', title: 'Из провайдера'));
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWith((ref) async => db)],
      );
      addTearDown(container.dispose);
      final presets = await container.read(
        userConversionPresetsProvider.future,
      );
      expect(presets, hasLength(1));
      expect(presets.single.id, 'provider-preset');
      expect(presets.single.titleRu, 'Из провайдера');
    });
  });
}
