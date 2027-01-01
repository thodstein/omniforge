import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:omniforge/core/config/profile_codec.dart';
import 'package:omniforge/core/storage/app_database.dart';
import 'package:path/path.dart' as p;

const String _graphJson =
    '{"nodes":[{"id":"in","type":"input","operation":"input.files"},'
    '{"id":"out","type":"output","operation":"output.save"}],'
    '"edges":[{"from":"in","to":"out"}]}';

void main() {
  late Directory sandbox;
  late AppDatabase database;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_profile_test_');
    database = AppDatabase.memory();
  });

  tearDown(() async {
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<void> seed(AppDatabase db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.setSetting('ui.themeMode', 'dark');
    await db.setSetting('ui.language', 'ru');
    await db.setSetting('some_token', 'token-123');
    await db.setSetting('api_secret', 'secret-456');
    await db.setSetting('security.requirePinOnStart', 'true');
    await db.setSetting('enc.payload', 'ENC:abcdef');
    await db.upsertPipeline(
      PipelinesCompanion.insert(
        id: 'p1',
        name: 'OCR',
        description: const Value<String>('Скан в PDF'),
        version: const Value<int>(3),
        graphJson: _graphJson,
        isFavorite: const Value<bool>(true),
        createdAt: now - 5000,
        updatedAt: now - 1000,
      ),
    );
    await db.upsertPipeline(
      PipelinesCompanion.insert(
        id: 'p2',
        name: 'Сжатие',
        graphJson: _graphJson,
        createdAt: now - 4000,
        updatedAt: now - 2000,
      ),
    );
    await db.upsertCompressionProfile(
      CompressionProfilesCompanion.insert(
        id: 'pdf-5mb',
        name: 'PDF 5 МБ',
        kind: 'pdf',
        paramsJson: '{"targetMb":5}',
        isBuiltin: const Value<bool>(true),
        createdAt: now - 3000,
      ),
    );
    await db.upsertWatchFolder(
      WatchFoldersCompanion.insert(
        id: 'w1',
        sourceDir: r'C:\inbox',
        extensionFilter: const Value<String>('pdf,docx'),
        pipelineId: 'p1',
        destDir: r'C:\out',
        settleMs: const Value<int>(1200),
        enabled: const Value<bool>(true),
        lastEventAt: Value<int?>(now - 500),
      ),
    );
    await db.upsertWatchFolder(
      WatchFoldersCompanion.insert(
        id: 'w2',
        sourceDir: '/storage/inbox',
        extensionFilter: const Value<String>('*'),
        pipelineId: 'p2',
        destDir: '/storage/out',
        enabled: const Value<bool>(false),
      ),
    );
  }

  Map<String, Object?> settingsOf(Map<String, Object?> profile) =>
      Map<String, Object?>.from(profile['settings']! as Map);

  List<Map<String, Object?>> listOf(Map<String, Object?> profile, String key) =>
      (profile[key]! as List<Object?>)
          .map((item) => Map<String, Object?>.from(item! as Map))
          .toList(growable: false);

  group('ProfileCodec: экспорт', () {
    test(
      'формат, безопасные настройки, сущности и отсутствие секретов',
      () async {
        await seed(database);
        final map = await ProfileCodec.exportProfile(
          database,
          appVersion: '0.1.0+1',
        );

        expect(map[r'$schema'], ProfileCodec.schemaUrl);
        expect(map['format'], ProfileCodec.format);
        expect(map['version'], ProfileCodec.version);
        expect(map['app_version'], '0.1.0+1');
        expect(map.containsKey('secure_cards'), isFalse);
        final exportedAt = map['exported_at']! as String;
        expect(DateTime.parse(exportedAt).isUtc, isTrue);

        final settings = settingsOf(map);
        expect(settings['ui.themeMode'], 'dark');
        expect(settings['ui.language'], 'ru');
        expect(settings.containsKey('some_token'), isFalse);
        expect(settings.containsKey('api_secret'), isFalse);
        expect(settings.containsKey('security.requirePinOnStart'), isFalse);
        expect(settings.containsKey('enc.payload'), isFalse);

        final pipelines = listOf(map, 'pipelines');
        expect(pipelines, hasLength(2));
        final p1 = pipelines.firstWhere((item) => item['id'] == 'p1');
        expect(p1['name'], 'OCR');
        expect(p1['description'], 'Скан в PDF');
        expect(p1['version'], 3);
        expect(p1['graph_json'], _graphJson);
        expect(p1['is_favorite'], isTrue);
        expect(p1['created_at'], isA<int>());
        expect(p1['updated_at'], isA<int>());

        final profiles = listOf(map, 'compression_profiles');
        expect(profiles, hasLength(1));
        expect(profiles.single['id'], 'pdf-5mb');
        expect(profiles.single['name'], 'PDF 5 МБ');
        expect(profiles.single['kind'], 'pdf');
        expect(profiles.single['params_json'], '{"targetMb":5}');
        expect(profiles.single['is_builtin'], isTrue);
        expect(profiles.single['created_at'], isA<int>());

        final folders = listOf(map, 'watch_folders');
        expect(folders, hasLength(2));
        final w1 = folders.firstWhere((item) => item['id'] == 'w1');
        expect(w1['source_dir'], r'C:\inbox');
        expect(w1['extension_filter'], 'pdf,docx');
        expect(w1['pipeline_id'], 'p1');
        expect(w1['dest_dir'], r'C:\out');
        expect(w1['settle_ms'], 1200);
        expect(w1['enabled'], isTrue);
        expect(w1['last_event_at'], isA<int>());

        final serialized = jsonEncode(map);
        expect(serialized, isNot(contains('token-123')));
        expect(serialized, isNot(contains('secret-456')));
        expect(serialized, isNot(contains('ENC:abcdef')));
        expect(serialized, isNot(contains('security.requirePinOnStart')));
        expect(serialized, isNot(contains('secure_cards')));
      },
    );

    test('extraSettingsWhitelist включает ключ, но не ENC-значения', () async {
      await database.setSetting('some_token', 'visible-value');
      await database.setSetting('api_secret', 'ENC:hidden');
      final map = await ProfileCodec.exportProfile(
        database,
        extraSettingsWhitelist: const <String>{'some_token', 'api_secret'},
      );
      final settings = settingsOf(map);
      expect(settings['some_token'], 'visible-value');
      expect(settings.containsKey('api_secret'), isFalse);
    });

    test(
      'api.* и webhooks с секретами не экспортируются даже по whitelist',
      () async {
        await database.setSetting(
          'api.webhooks',
          '[{"id":"wh","url":"http://127.0.0.1:8080/hook",'
              '"secret":"hook-secret-123","enabled":true}]',
        );
        await database.setSetting('api.port', '48920');
        await database.setSetting('security.requirePinOnStart', 'true');
        await database.setSetting('ui.themeMode', 'dark');
        final map = await ProfileCodec.exportProfile(
          database,
          extraSettingsWhitelist: const <String>{
            'api.webhooks',
            'security.requirePinOnStart',
          },
        );
        final settings = settingsOf(map);
        expect(settings.containsKey('api.webhooks'), isFalse);
        expect(settings.containsKey('api.port'), isFalse);
        expect(settings.containsKey('security.requirePinOnStart'), isFalse);
        expect(settings['ui.themeMode'], 'dark');
        expect(jsonEncode(map), isNot(contains('hook-secret-123')));
      },
    );

    test(
      'encodeProfile и writeProfileFile: UTF-8 без BOM, без .tmp остатков',
      () async {
        await seed(database);
        final bytes = await ProfileCodec.encodeProfile(
          database,
          appVersion: '1.2.3',
        );
        expect(
          bytes.sublist(0, 3),
          isNot(<int>[0xEF, 0xBB, 0xBF]),
          reason: 'UTF-8 не должен содержать BOM',
        );
        final text = utf8.decode(bytes);
        expect(text, contains('\n  "format": "omniforge-profile"'));
        final decoded = jsonDecode(text) as Map<String, Object?>;
        expect(decoded['format'], ProfileCodec.format);
        expect(decoded['app_version'], '1.2.3');

        final file = File(
          p.join(sandbox.path, 'profile${ProfileCodec.fileExtension}'),
        );
        await ProfileCodec.writeProfileFile(
          file,
          database,
          appVersion: '1.2.3',
        );
        expect(await file.exists(), isTrue);
        final fileBytes = await file.readAsBytes();
        expect(fileBytes.sublist(0, 3), isNot(<int>[0xEF, 0xBB, 0xBF]));
        final parsed =
            jsonDecode(utf8.decode(fileBytes)) as Map<String, Object?>;
        expect(parsed['format'], ProfileCodec.format);
        final leftovers = sandbox
            .listSync()
            .where((entity) => p.basename(entity.path).contains('.tmp'))
            .toList(growable: false);
        expect(leftovers, isEmpty);

        await database.setSetting('ui.themeMode', 'light');
        await ProfileCodec.writeProfileFile(
          file,
          database,
          appVersion: '1.2.3',
        );
        final rewritten =
            jsonDecode(await file.readAsString()) as Map<String, Object?>;
        expect(settingsOf(rewritten)['ui.themeMode'], 'light');
        expect(
          sandbox.listSync().where(
            (entity) => p.basename(entity.path).contains('.tmp'),
          ),
          isEmpty,
        );
      },
    );
  });

  group('ProfileCodec: импорт', () {
    test(
      'импорт файла в чистую БД восстанавливает настройки и сущности',
      () async {
        await seed(database);
        final file = File(
          p.join(sandbox.path, 'transfer${ProfileCodec.fileExtension}'),
        );
        await ProfileCodec.writeProfileFile(
          file,
          database,
          appVersion: '0.1.0',
        );

        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        final result = await ProfileCodec.importProfileFile(clean, file);

        expect(result.settingsImported, 2);
        expect(result.pipelinesImported, 2);
        expect(result.compressionProfilesImported, 1);
        expect(result.watchFoldersImported, 2);
        expect(result.warnings, isEmpty);
        expect(result.profile?['format'], ProfileCodec.format);

        final settings = await clean.allSettings();
        expect(settings['ui.themeMode'], 'dark');
        expect(settings['ui.language'], 'ru');
        expect(settings.containsKey('some_token'), isFalse);
        expect(settings.containsKey('api_secret'), isFalse);
        expect(settings.containsKey('security.requirePinOnStart'), isFalse);
        expect(settings.containsKey('enc.payload'), isFalse);

        final pipelines = await clean.listPipelines();
        expect(
          pipelines.map((item) => item.id),
          containsAll(<String>['p1', 'p2']),
        );
        final p1 = pipelines.firstWhere((item) => item.id == 'p1');
        expect(p1.name, 'OCR');
        expect(p1.description, 'Скан в PDF');
        expect(p1.version, 3);
        expect(p1.graphJson, _graphJson);
        expect(p1.isFavorite, isTrue);
        expect(p1.createdAt, isA<int>());
        expect(p1.updatedAt, isA<int>());

        final profiles = await clean.listCompressionProfiles();
        expect(profiles, hasLength(1));
        expect(profiles.single.id, 'pdf-5mb');
        expect(profiles.single.name, 'PDF 5 МБ');
        expect(profiles.single.kind, 'pdf');
        expect(profiles.single.paramsJson, '{"targetMb":5}');
        expect(profiles.single.isBuiltin, isTrue);

        final folders = await clean.listWatchFolders();
        expect(folders, hasLength(2));
        final w1 = folders.firstWhere((item) => item.id == 'w1');
        expect(w1.sourceDir, r'C:\inbox');
        expect(w1.extensionFilter, 'pdf,docx');
        expect(w1.pipelineId, 'p1');
        expect(w1.destDir, r'C:\out');
        expect(w1.settleMs, 1200);
        expect(w1.enabled, isTrue);
        expect(w1.lastEventAt, isNotNull);
        final knownPipelineIds = pipelines.map((item) => item.id).toSet();
        for (final folder in folders) {
          expect(knownPipelineIds, contains(folder.pipelineId));
        }
        final w2 = folders.firstWhere((item) => item.id == 'w2');
        expect(w2.enabled, isFalse);
        expect(w2.pipelineId, 'p2');
      },
    );

    test('importProfileBytes принимает UTF-8 BOM', () async {
      await seed(database);
      final bytes = await ProfileCodec.encodeProfile(database);
      final withBom = <int>[0xEF, 0xBB, 0xBF, ...bytes];
      final clean = AppDatabase.memory();
      addTearDown(clean.close);
      final result = await ProfileCodec.importProfileBytes(clean, withBom);
      expect(result.pipelinesImported, 2);
      expect(result.watchFoldersImported, 2);
      expect((await clean.allSettings())['ui.themeMode'], 'dark');
    });

    test(
      'overwriteExisting=false не перезаписывает существующие записи',
      () async {
        await seed(database);
        final bytes = await ProfileCodec.encodeProfile(database);
        final target = AppDatabase.memory();
        addTearDown(target.close);
        final now = DateTime.now().millisecondsSinceEpoch;
        await target.setSetting('ui.themeMode', 'light');
        await target.setSetting('custom.keep', 'yes');
        await target.upsertPipeline(
          PipelinesCompanion.insert(
            id: 'p1',
            name: 'Старый пайплайн',
            graphJson: '{"nodes":[],"edges":[]}',
            createdAt: now,
            updatedAt: now,
          ),
        );

        final result = await ProfileCodec.importProfileBytes(
          target,
          bytes,
          overwriteExisting: false,
        );

        expect(result.settingsImported, 1);
        expect(result.pipelinesImported, 1);
        expect(result.compressionProfilesImported, 1);
        expect(result.watchFoldersImported, 2);
        expect(result.warnings, isNotEmpty);

        expect(await target.getSetting('ui.themeMode'), 'light');
        expect(await target.getSetting('custom.keep'), 'yes');
        expect(await target.getSetting('ui.language'), 'ru');
        final pipelines = await target.listPipelines();
        final p1 = pipelines.firstWhere((item) => item.id == 'p1');
        expect(p1.name, 'Старый пайплайн');
        expect(pipelines.map((item) => item.id), contains('p2'));
      },
    );

    test('отклоняет битый JSON, неверный формат/версию и не-объект', () async {
      await expectLater(
        ProfileCodec.importProfileBytes(database, utf8.encode('{oops')),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileBytes(database, utf8.encode('[1,2,3]')),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileBytes(database, <int>[0xFF, 0xFE, 0xFD]),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileMap(database, <String, Object?>{
          'format': 'other',
          'version': 1,
        }),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileMap(database, <String, Object?>{
          'format': ProfileCodec.format,
          'version': 99,
        }),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileMap(database, <String, Object?>{
          'format': ProfileCodec.format,
        }),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileMap(database, <String, Object?>{
          'format': ProfileCodec.format,
          'version': 1,
          'settings': <Object?>[],
        }),
        throwsA(isA<ProfileCodecException>()),
      );
      await expectLater(
        ProfileCodec.importProfileFile(
          database,
          File(p.join(sandbox.path, 'missing-profile.json')),
        ),
        throwsA(isA<ProfileCodecException>()),
      );
    });

    test(
      'при импорте пропускает секретные настройки с предупреждениями',
      () async {
        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        final result = await ProfileCodec.importProfileMap(
          clean,
          <String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'settings': <String, Object?>{
              'ui.themeMode': 'dark',
              'api_secret': 'x',
              'some_token': 'y',
              'enc.value': 'ENC:zzz',
              'plain.number': 42,
            },
            'unknown_top': true,
          },
        );
        expect(result.settingsImported, 1);
        expect(result.warnings.length, greaterThanOrEqualTo(5));
        final settings = await clean.allSettings();
        expect(settings, <String, String>{'ui.themeMode': 'dark'});
      },
    );

    test(
      'watch_folder с несуществующим pipeline_id пропускается без FK-ошибки',
      () async {
        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        final result = await ProfileCodec.importProfileMap(
          clean,
          <String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'pipelines': <Object?>[
              <String, Object?>{
                'id': 'p1',
                'name': 'P1',
                'graph_json': _graphJson,
              },
              <String, Object?>{
                'id': 'bad-graph',
                'name': 'Bad',
                'graph_json': 'not-json',
              },
              <String, Object?>{
                'id': 'array-graph',
                'name': 'Array',
                'graph_json': '[]',
              },
              <String, Object?>{
                'id': 'invalid-graph',
                'name': 'Invalid',
                'graph_json':
                    '{"nodes":[{"id":"in","type":"input",'
                    '"operation":"input.files"}],"edges":[]}',
              },
            ],
            'watch_folders': <Object?>[
              <String, Object?>{
                'id': 'w-bad',
                'source_dir': '/in',
                'dest_dir': '/out',
                'pipeline_id': 'missing',
              },
              <String, Object?>{
                'id': 'w-ok',
                'source_dir': '/in2',
                'extension_filter': 'pdf',
                'dest_dir': '/out2',
                'pipeline_id': 'p1',
                'settle_ms': 250,
                'enabled': false,
              },
            ],
          },
        );

        expect(result.pipelinesImported, 1);
        expect(result.watchFoldersImported, 1);
        expect(result.warnings, isNotEmpty);
        final pipelines = await clean.listPipelines();
        expect(pipelines.map((item) => item.id), <String>['p1']);
        final folders = await clean.listWatchFolders();
        expect(folders.map((item) => item.id), <String>['w-ok']);
        expect(folders.single.pipelineId, 'p1');
        expect(folders.single.extensionFilter, 'pdf');
        expect(folders.single.settleMs, 250);
        expect(folders.single.enabled, isFalse);
      },
    );

    test(
      'импорт пропускает невалидный граф пайплайна и не-объектный params_json',
      () async {
        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        final result = await ProfileCodec.importProfileMap(
          clean,
          <String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'pipelines': <Object?>[
              <String, Object?>{
                'id': 'valid',
                'name': 'Валидный',
                'graph_json': _graphJson,
              },
              <String, Object?>{
                'id': 'no-output',
                'name': 'Без выхода',
                'graph_json':
                    '{"nodes":[{"id":"in","type":"input",'
                    '"operation":"input.files"}],"edges":[]}',
              },
              <String, Object?>{
                'id': 'unknown-op',
                'name': 'Неизвестная операция',
                'graph_json':
                    '{"nodes":[{"id":"in","type":"input",'
                    '"operation":"input.files"},{"id":"t","type":"transform",'
                    '"operation":"no.such.op"},{"id":"out","type":"output",'
                    '"operation":"output.save"}],"edges":[{"from":"in",'
                    '"to":"t"},{"from":"t","to":"out"}]}',
              },
            ],
            'compression_profiles': <Object?>[
              <String, Object?>{
                'id': 'ok',
                'name': 'OK',
                'kind': 'pdf',
                'params_json': '{"targetMb":5}',
              },
              <String, Object?>{
                'id': 'bad-json',
                'name': 'Bad JSON',
                'kind': 'pdf',
                'params_json': 'not-json',
              },
              <String, Object?>{
                'id': 'bad-array',
                'name': 'Array',
                'kind': 'pdf',
                'params_json': '[1,2]',
              },
            ],
            'watch_folders': <Object?>[
              <String, Object?>{
                'id': 'w-invalid',
                'source_dir': '/in',
                'dest_dir': '/out',
                'pipeline_id': 'no-output',
              },
            ],
          },
        );

        expect(result.pipelinesImported, 1);
        expect(result.compressionProfilesImported, 1);
        expect(result.watchFoldersImported, 0);
        expect(
          result.warnings.any(
            (warning) =>
                warning.contains('no-output') &&
                warning.contains('некорректный граф пайплайна'),
          ),
          isTrue,
        );
        expect(
          result.warnings.any(
            (warning) =>
                warning.contains('unknown-op') &&
                warning.contains('некорректный граф пайплайна'),
          ),
          isTrue,
        );
        expect(
          result.warnings.any(
            (warning) =>
                warning.contains('bad-json') && warning.contains('params_json'),
          ),
          isTrue,
        );
        expect(
          result.warnings.any(
            (warning) =>
                warning.contains('bad-array') &&
                warning.contains('params_json'),
          ),
          isTrue,
        );
        final pipelines = await clean.listPipelines();
        expect(pipelines.map((pipeline) => pipeline.id), <String>['valid']);
        final profiles = await clean.listCompressionProfiles();
        expect(profiles.map((profile) => profile.id), <String>['ok']);
        expect(await clean.listWatchFolders(), isEmpty);
      },
    );

    test(
      'ошибка в watch_folders откатывает весь транзакционный импорт',
      () async {
        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        await clean.setSetting('ui.themeMode', 'light');
        await expectLater(
          ProfileCodec.importProfileMap(clean, <String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'settings': <String, Object?>{
              'ui.themeMode': 'dark',
              'ui.language': 'ru',
            },
            'pipelines': <Object?>[
              <String, Object?>{
                'id': 'p-rollback',
                'name': 'Откат',
                'graph_json': _graphJson,
              },
            ],
            'watch_folders': 'oops',
          }),
          throwsA(isA<ProfileCodecException>()),
        );
        expect(await clean.getSetting('ui.themeMode'), 'light');
        expect(await clean.getSetting('ui.language'), isNull);
        expect(await clean.listPipelines(), isEmpty);
      },
    );

    test(
      'импорт пропускает настройки api/integration/security/update',
      () async {
        final clean = AppDatabase.memory();
        addTearDown(clean.close);
        final result = await ProfileCodec.importProfileMap(
          clean,
          <String, Object?>{
            'format': ProfileCodec.format,
            'version': 1,
            'settings': <String, Object?>{
              'ui.themeMode': 'dark',
              'api.enabled': 'true',
              'api.allowLan': 'true',
              'api.allowedRoots': r'C:\Windows',
              'integration.apiPort': '18234',
              'integration.mode': 'lan',
              'security.requirePinOnStart': 'false',
              'update.autoCheck': 'true',
              'update.channel': 'beta',
            },
          },
        );
        expect(result.settingsImported, 1);
        expect(result.warnings.length, greaterThanOrEqualTo(8));
        expect(
          result.warnings.any((warning) => warning.contains('api.enabled')),
          isTrue,
        );
        expect(
          result.warnings.any(
            (warning) => warning.contains('update.autoCheck'),
          ),
          isTrue,
        );
        final settings = await clean.allSettings();
        expect(settings, <String, String>{'ui.themeMode': 'dark'});
      },
    );

    test('экспорт пайплайна не раскрывает секретные параметры', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final secretGraph = jsonEncode(<String, Object?>{
        'nodes': <Object?>[
          <String, Object?>{
            'id': 'enc',
            'type': 'transform',
            'operation': 'pdf.encrypt',
            'params': <String, Object?>{
              'userPassword': 'user-secret-123',
              'ownerPassword': 'owner-secret-456',
              'print': true,
            },
          },
        ],
        'edges': <Object?>[],
      });
      await database.upsertPipeline(
        PipelinesCompanion.insert(
          id: 'p-secret',
          name: 'Секретный',
          graphJson: secretGraph,
          createdAt: now,
          updatedAt: now,
        ),
      );
      final map = await ProfileCodec.exportProfile(database);
      final pipelines = listOf(map, 'pipelines');
      final exportedJson = pipelines.single['graph_json']! as String;
      expect(exportedJson, isNot(contains('user-secret-123')));
      expect(exportedJson, isNot(contains('owner-secret-456')));
      final exportedGraph = jsonDecode(exportedJson) as Map<String, Object?>;
      final params =
          ((exportedGraph['nodes']! as List<Object?>).single! as Map)['params']
              as Map;
      expect(params['userPassword'], '');
      expect(params['ownerPassword'], '');
      expect(params['print'], true);
      final stored = (await database.listPipelines()).single;
      expect(stored.graphJson, contains('user-secret-123'));
    });
  });
}
