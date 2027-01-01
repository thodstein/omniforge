import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omniforge/core/app_config.dart';
import 'package:omniforge/core/app_version.dart';
import 'package:omniforge/features/updates/update_installer_base.dart';
import 'package:omniforge/features/updates/update_manifest.dart';
import 'package:omniforge/features/updates/update_service.dart';
import 'package:path/path.dart' as p;

class _FakeInstaller implements UpdateInstaller {
  final List<UpdateAsset> assets = <UpdateAsset>[];
  final List<String> receivedPaths = <String>[];
  final List<List<int>> receivedBytes = <List<int>>[];

  @override
  Future<InstallResult> install(UpdateAsset asset, File downloadedFile) async {
    assets.add(asset);
    receivedPaths.add(downloadedFile.path);
    receivedBytes.add(await downloadedFile.readAsBytes());
    return const InstallResult(installed: true, message: 'Установлено (тест)');
  }
}

Map<String, Object?> _manifest({
  String version = '0.2.0',
  int build = 4,
  String tag = 'auto-latest',
  Map<String, Object?>? assets,
}) {
  return <String, Object?>{
    'format': 2,
    'version': version,
    'build': build,
    'release_tag': tag,
    'released_at': '2026-12-26T12:00:00Z',
    'notes': 'Test notes',
    'assets': assets ?? <String, Object?>{},
  };
}

Map<String, Object?> _asset({
  required List<int> bytes,
  required String fileName,
  String url = 'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.bin',
  List<String> mirrors = const <String>[],
  int? sizeOverride,
  String? shaOverride,
}) {
  return <String, Object?>{
    'file_name': fileName,
    'size': sizeOverride ?? bytes.length,
    'sha256': shaOverride ?? sha256.convert(bytes).toString(),
    'url': url,
    'mirrors': mirrors,
  };
}

void main() {
  const current = AppVersion(0, 1, 0, build: 1);
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('omniforge_updates_test_');
  });

  tearDown(() async {
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  UpdateService serviceWith(
    MockClient client, {
    List<String>? urls,
    List<String>? mirrors,
    UpdateInstaller? installer,
    String platformKey = 'windows',
    Duration timeout = const Duration(seconds: 5),
    Duration manifestTimeout = const Duration(seconds: 2),
  }) {
    return UpdateService(
      client: client,
      currentVersion: current,
      manifestUrls:
          urls ??
          const <String>[
            'https://cdn.example/omniforge_update.json',
            'https://raw.example/omniforge_update.json',
            'https://releases.example/omniforge_update.json',
          ],
      mirrorTemplates: mirrors ?? const <String>['https://proxy.example/{url}'],
      installer: installer ?? _FakeInstaller(),
      platformKey: platformKey,
      downloadDir: sandbox,
      timeout: timeout,
      manifestTimeout: manifestTimeout,
    );
  }

  group('AppConfig', () {
    test('источники манифеста и зеркала по умолчанию соответствуют docs/08_UPDATES.md', () {
      final urls = AppConfig.manifestUrls;
      // raw.githack и raw.githubusercontent — первыми (свежий контент ветки updates сразу).
      expect(urls.take(2).toList(), <String>[
        'https://raw.githack.com/thodstein/omniforge/updates/omniforge_update.json',
        'https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json',
      ]);
      expect(
        urls.any(
          (u) => u.startsWith(
            'https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/',
          ),
        ),
        isTrue,
      );
      expect(
        urls.any(
          (u) => u.contains(
            '/releases/download/auto-latest/omniforge_update.json',
          ),
        ),
        isTrue,
      );
      expect(
        urls.any(
          (u) => u.contains('/releases/latest/download/omniforge_update.json'),
        ),
        isTrue,
      );
      expect(AppConfig.mirrorTemplates, <String>[
        'https://gh-proxy.com/{url}',
        'https://ghproxy.net/{url}',
        'https://gh-proxy.org/{url}',
        'https://ghfile.geekertao.top/{url}',
      ]);
    });

    test(
      'CDN-адреса ветки dist: raw.githack → raw.githubusercontent → jsDelivr',
      () {
        final urls = AppConfig.cdnUrlsFor('OmniForge-windows-x64.zip');
        expect(urls, <String>[
          'https://raw.githack.com/thodstein/omniforge/dist/OmniForge-windows-x64.zip',
          'https://raw.githubusercontent.com/thodstein/omniforge/dist/OmniForge-windows-x64.zip',
          'https://cdn.jsdelivr.net/gh/thodstein/omniforge@dist/OmniForge-windows-x64.zip',
        ]);
        expect(
          AppConfig.cdnUrlsFor('a b.bin').every((u) => !u.contains(' ')),
          isTrue,
        );
      },
    );
  });

  group('UpdateManifest / UpdateAsset', () {
    test('разбирает манифест и сравнивает версии', () {
      final manifest = UpdateManifest.fromJson(
        _manifest(version: '0.2.0', build: 4),
      );
      expect(manifest.parsedVersion, const AppVersion(0, 2, 0, build: 4));
      expect(manifest.isNewerThan(current), isTrue);
      expect(
        manifest.isNewerThan(const AppVersion(0, 2, 0, build: 4)),
        isFalse,
      );
      expect(manifest.displayVersion, '0.2.0 (сборка 4)');
      expect(
        UpdateManifest.fromJson(_manifest(version: 'bad')).parsedVersion,
        isNull,
      );
    });

    test('отклоняет неподдерживаемый формат манифеста', () {
      expect(
        () => UpdateManifest.fromJson(<String, dynamic>{
          ..._manifest(),
          'format': 1,
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('неподдерживаемый формат'),
          ),
        ),
      );
      expect(
        () => UpdateManifest.fromJson(<String, dynamic>{
          ..._manifest(),
          'assets': <Object?>[],
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('assets'),
          ),
        ),
      );
    });

    test('требует корректные размер, SHA-256, имя файла и URL ассета', () {
      final bytes = utf8.encode('payload');
      Map<String, Object?> manifestWithAsset(Map<String, Object?> asset) =>
          _manifest(assets: <String, Object?>{'windows': asset});

      final validAsset = _asset(bytes: bytes, fileName: 'file.zip');
      expect(
        UpdateManifest.fromJson(manifestWithAsset(validAsset)).assets.keys,
        <String>['windows'],
      );

      final cases = <String, Map<String, Object?>>{
        'нулевой размер': <String, Object?>{...validAsset, 'size': 0},
        'отрицательный размер': <String, Object?>{...validAsset, 'size': -1},
        'короткий SHA-256': <String, Object?>{...validAsset, 'sha256': 'abc'},
        'не HEX SHA-256': <String, Object?>{...validAsset, 'sha256': 'z' * 64},
        'пустое имя файла': <String, Object?>{...validAsset, 'file_name': ''},
        'путь в имени файла': <String, Object?>{
          ...validAsset,
          'file_name': '../evil.zip',
        },
        'некорректная ссылка': <String, Object?>{
          ...validAsset,
          'url': 'ftp://example.com/file.zip',
        },
        'некорректное зеркало': <String, Object?>{
          ...validAsset,
          'mirrors': <String>['not a url'],
        },
        'нет источников': <String, Object?>{
          ...validAsset,
          'url': '',
          'mirrors': <String>[],
        },
      };
      for (final entry in cases.entries) {
        expect(
          () => UpdateManifest.fromJson(manifestWithAsset(entry.value)),
          throwsFormatException,
          reason: entry.key,
        );
      }
    });

    test('требует корректные поля и SHA-256 каждой части chunked-ассета', () {
      final partBytes = utf8.encode('part');
      final part = <String, Object?>{
        'file_name': 'file.zip.part01',
        'size': partBytes.length,
        'sha256': sha256.convert(partBytes).toString(),
        'urls': <String>['https://cdn.example/file.zip.part01'],
      };
      final assetBytes = utf8.encode('whole');
      Map<String, Object?> manifestWithParts(List<Object?> parts) => _manifest(
        assets: <String, Object?>{
          'windows': <String, Object?>{
            ..._asset(bytes: assetBytes, fileName: 'file.zip'),
            'parts': parts,
          },
        },
      );
      expect(
        UpdateManifest.fromJson(manifestWithParts(<Object?>[part]))
            .assets['windows']!
            .parts,
        hasLength(1),
      );
      final badParts = <String, Map<String, Object?>>{
        'нулевой размер части': <String, Object?>{...part, 'size': 0},
        'неверный SHA части': <String, Object?>{...part, 'sha256': '0' * 63},
        'путь в имени части': <String, Object?>{
          ...part,
          'file_name': '../part01',
        },
        'некорректный URL части': <String, Object?>{
          ...part,
          'urls': <String>['file:///tmp/part'],
        },
      };
      for (final entry in badParts.entries) {
        expect(
          () => UpdateManifest.fromJson(
            manifestWithParts(<Object?>[entry.value]),
          ),
          throwsFormatException,
          reason: entry.key,
        );
      }
      expect(
        () => UpdateManifest.fromJson(manifestWithParts(<Object?>['oops'])),
        throwsFormatException,
      );
    });

    test(
      'candidateUrls: основной URL → зеркала манифеста → шаблоны без дублей',
      () {
        const asset = UpdateAsset(
          fileName: 'a.bin',
          size: 1,
          sha256: 'x',
          url: 'https://github.com/o/r/releases/download/auto-latest/a.bin',
          mirrors: <String>['https://mirror1/a.bin'],
        );
        final urls = asset.candidateUrls(const <String>[
          'https://proxy.example/{url}',
          'https://mirror1/a.bin',
          'https://plain.example/',
          '  ',
        ]);
        expect(urls, <String>[
          'https://github.com/o/r/releases/download/auto-latest/a.bin',
          'https://mirror1/a.bin',
          'https://proxy.example/https://github.com/o/r/releases/download/auto-latest/a.bin',
        ]);
      },
    );
  });

  group('UpdateService.checkForUpdates', () {
    test(
      'опрашивает все источники параллельно и выбирает самый свежий валидный',
      () async {
        final requested = <String>[];
        final client = MockClient((request) async {
          requested.add(request.url.toString());
          switch (request.url.host) {
            case 'cdn.example':
              return http.Response(
                jsonEncode(_manifest(version: '0.1.0', build: 9)),
                200,
              );
            case 'raw.example':
              return http.Response(
                jsonEncode(_manifest(version: '0.2.0', build: 4)),
                200,
              );
            default:
              return http.Response('error', 500);
          }
        });
        final service = serviceWith(client);
        final result = await service.checkForUpdates();
        expect(result.ok, isTrue);
        expect(result.manifest!.version, '0.2.0');
        expect(result.manifest!.build, 4);
        expect(result.updateAvailable, isTrue);
        expect(result.sourceUrl, 'https://raw.example/omniforge_update.json');
        expect(requested.toSet(), <String>{
          'https://cdn.example/omniforge_update.json',
          'https://raw.example/omniforge_update.json',
          'https://releases.example/omniforge_update.json',
        });
      },
    );

    test('та же версия и сборка → обновление не требуется', () async {
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode(_manifest(version: '0.1.0', build: 1)),
          200,
        ),
      );
      final result = await serviceWith(client).checkForUpdates();
      expect(result.ok, isTrue);
      expect(result.updateAvailable, isFalse);
    });

    test(
      'все источники недоступны → понятная ошибка со списком источников',
      () async {
        final client = MockClient(
          (request) async => http.Response('nope', 404),
        );
        final result = await serviceWith(client).checkForUpdates();
        expect(result.ok, isFalse);
        expect(result.error, contains('Не удалось проверить обновления'));
        expect(result.error, contains('cdn.example'));
        expect(result.error, contains('raw.example'));
      },
    );

    test('некорректный JSON и отсутствие версии пропускаются, выбирается валидный источник', () async {
      final client = MockClient((request) async {
        if (request.url.host == 'cdn.example') {
          return http.Response('not json', 200);
        }
        if (request.url.host == 'raw.example') {
          return http.Response(jsonEncode(_manifest(version: '')), 200);
        }
        return http.Response(
          jsonEncode(_manifest(version: '0.3.0', build: 2)),
          200,
        );
      });
      final result = await serviceWith(client).checkForUpdates();
      expect(result.ok, isTrue);
      expect(result.manifest!.version, '0.3.0');
    });

    test('таймаут отдельного источника не мешает остальным', () async {
      final client = MockClient((request) async {
        if (request.url.host == 'cdn.example') {
          await Future<void>.delayed(const Duration(seconds: 3));
          return http.Response(
            jsonEncode(_manifest(version: '9.9.9', build: 1)),
            200,
          );
        }
        return http.Response(
          jsonEncode(_manifest(version: '0.2.0', build: 3)),
          200,
        );
      });
      final service = serviceWith(
        client,
        manifestTimeout: const Duration(milliseconds: 150),
      );
      final result = await service.checkForUpdates();
      expect(result.ok, isTrue);
      expect(result.manifest!.version, '0.2.0');
      expect(result.error, isNull);
    });

    test('пустой список источников → ошибка', () async {
      final client = MockClient((request) async => http.Response('', 200));
      final service = UpdateService(
        client: client,
        currentVersion: current,
        manifestUrls: const <String>[],
        mirrorTemplates: const <String>[],
        installer: _FakeInstaller(),
        platformKey: 'windows',
        downloadDir: sandbox,
      );
      final result = await service.checkForUpdates();
      expect(result.ok, isFalse);
      expect(result.error, contains('Не настроены источники'));
    });
  });

  group('UpdateService.downloadAndInstall', () {
    final bytes = utf8.encode('OmniForge-update-payload-0123456789');

    test('перебирает зеркала, проверяет SHA-256 и передаёт файл установщику', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-windows-x64.zip';
      const badMirror = 'https://bad.example/file.zip';
      const goodMirror = 'https://good.example/file.zip';
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(
              bytes: bytes,
              fileName: 'OmniForge-windows-x64.zip',
              url: primary,
              mirrors: const <String>[badMirror, goodMirror],
            ),
          },
        ),
      );
      final hits = <String>[];
      final client = MockClient((request) async {
        final url = request.url.toString();
        hits.add(url);
        if (url == primary) return http.Response('server error', 503);
        if (url == badMirror) {
          return http.Response('tampered payload with same-ish size', 200);
        }
        if (url == goodMirror) return http.Response.bytes(bytes, 200);
        return http.Response('proxy fail', 502);
      });
      final installer = _FakeInstaller();
      final service = serviceWith(client, installer: installer);
      final progress = <int>[];
      final outcome = await service.downloadAndInstall(
        manifest,
        onProgress: (received, total) => progress.add(received),
      );
      expect(outcome.usedMirror, isTrue);
      expect(outcome.sourceUrl, goodMirror);
      expect(outcome.asset.fileName, 'OmniForge-windows-x64.zip');
      expect(outcome.install.installed, isTrue);
      expect(installer.assets.single.fileName, 'OmniForge-windows-x64.zip');
      expect(installer.receivedBytes.single, bytes);
      expect(progress.last, bytes.length);
      expect(
        hits,
        containsAllInOrder(<String>[primary, badMirror, goodMirror]),
      );
      // Промежуточные загрузки удалены из каталога загрузки.
      final leftovers = sandbox
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('omni_'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('использует шаблоны зеркал, если основной URL и зеркала манифеста недоступны', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(bytes: bytes, fileName: 'file.zip', url: primary),
          },
        ),
      );
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.startsWith('https://proxy.example/')) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('down', 500);
      });
      final installer = _FakeInstaller();
      final service = serviceWith(client, installer: installer);
      final outcome = await service.downloadAndInstall(manifest);
      expect(outcome.sourceUrl, 'https://proxy.example/$primary');
      expect(outcome.usedMirror, isTrue);
      expect(installer.receivedBytes.single, bytes);
    });

    test('выбирает ассет по платформенному ключу (android)', () async {
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(bytes: bytes, fileName: 'win.zip'),
            'android': _asset(
              bytes: utf8.encode('APK-DATA'),
              fileName: 'OmniForge-android-universal.apk',
              url: 'https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-android-universal.apk',
            ),
          },
        ),
      );
      final client = MockClient((request) async {
        if (request.url.toString().endsWith('.apk')) {
          return http.Response.bytes(utf8.encode('APK-DATA'), 200);
        }
        return http.Response('wrong asset', 500);
      });
      final installer = _FakeInstaller();
      final outcome = await serviceWith(
        client,
        installer: installer,
        platformKey: 'android',
      ).downloadAndInstall(manifest);
      expect(outcome.asset.fileName, 'OmniForge-android-universal.apk');
      expect(installer.receivedBytes.single, utf8.encode('APK-DATA'));
    });

    test('нет ассета для платформы → понятная ошибка', () async {
      final manifest = UpdateManifest.fromJson(
        _manifest(assets: <String, Object?>{}),
      );
      final client = MockClient((request) async => http.Response('', 200));
      await expectLater(
        serviceWith(client).downloadAndInstall(manifest),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('нет сборки'),
          ),
        ),
      );
    });

    test('несовпадение размера и SHA-256 на всех источниках → ошибка со списком', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(
              bytes: bytes,
              fileName: 'file.zip',
              url: primary,
              sizeOverride: bytes.length + 10,
            ),
          },
        ),
      );
      final client = MockClient(
        (request) async => http.Response.bytes(bytes, 200),
      );
      await expectLater(
        serviceWith(client).downloadAndInstall(manifest),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('размер'),
          ),
        ),
      );

      final badSha = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(
              bytes: bytes,
              fileName: 'file.zip',
              url: primary,
              shaOverride: 'f' * 64,
            ),
          },
        ),
      );
      await expectLater(
        serviceWith(client).downloadAndInstall(badSha),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
    });

    test('пустой ответ и отсутствие URL → ошибки', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      final emptyManifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(bytes: bytes, fileName: 'file.zip', url: primary),
          },
        ),
      );
      final emptyClient = MockClient((request) async => http.Response('', 200));
      await expectLater(
        serviceWith(emptyClient).downloadAndInstall(emptyManifest),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('пустой ответ'),
          ),
        ),
      );

      final noUrl = UpdateManifest(
        format: 2,
        version: '0.2.0',
        build: 4,
        releaseTag: 'auto-latest',
        releasedAt: '2026-12-26T12:00:00Z',
        notes: 'Test notes',
        assets: <String, UpdateAsset>{
          'windows': UpdateAsset(
            fileName: 'file.zip',
            size: 1,
            sha256: 'a' * 64,
            url: '',
            mirrors: const <String>[],
          ),
        },
      );
      await expectLater(
        serviceWith(emptyClient).downloadAndInstall(noUrl),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('не указаны ссылки'),
          ),
        ),
      );
    });

    test('таймаут загрузки с зеркала не мешает следующему кандидату', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      const slowMirror = 'https://slow.example/file.zip';
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(
              bytes: bytes,
              fileName: 'file.zip',
              url: primary,
              mirrors: const <String>[slowMirror],
            ),
          },
        ),
      );
      final client = MockClient((request) async {
        if (request.url.toString() == slowMirror) {
          await Future<void>.delayed(const Duration(seconds: 2));
          return http.Response.bytes(bytes, 200);
        }
        if (request.url.toString() == primary) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('', 404);
      });
      final installer = _FakeInstaller();
      final outcome = await serviceWith(
        client,
        installer: installer,
        timeout: const Duration(milliseconds: 300),
      ).downloadAndInstall(manifest);
      expect(outcome.sourceUrl, primary);
      expect(outcome.usedMirror, isFalse);
      expect(installer.receivedBytes.single, bytes);
    });

    test('chunked-ассет: части скачиваются из CDN с фолбэком, собираются и проверяются по SHA-256', () async {
      final part1 = utf8.encode('FIRST-PART-' * 100);
      final part2 = utf8.encode('SECOND-PART-' * 120);
      final whole = <int>[...part1, ...part2];
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'android': <String, Object?>{
              'file_name': 'OmniForge-android-universal.apk',
              'size': whole.length,
              'sha256': sha256.convert(whole).toString(),
              'url': 'https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-android-universal.apk',
              'mirrors': <String>[
                'https://gh-proxy.com/https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-android-universal.apk',
              ],
              'parts': <Map<String, Object?>>[
                <String, Object?>{
                  'file_name': 'OmniForge-android-universal.apk.part01',
                  'size': part1.length,
                  'sha256': sha256.convert(part1).toString(),
                  'urls': <String>[
                    'https://cdn.example/part01',
                    'https://cdn2.example/part01',
                  ],
                },
                <String, Object?>{
                  'file_name': 'OmniForge-android-universal.apk.part02',
                  'size': part2.length,
                  'sha256': sha256.convert(part2).toString(),
                  'urls': <String>['https://cdn.example/part02'],
                },
              ],
            },
          },
        ),
      );
      final asset = manifest.assets['android']!;
      expect(asset.isChunked, isTrue);
      expect(asset.parts, hasLength(2));
      expect(
        asset.parts.first.fileName,
        'OmniForge-android-universal.apk.part01',
      );
      expect(asset.parts.first.urls, contains('https://cdn.example/part01'));
      expect(asset.toJson()['parts'], isA<List<Object?>>());

      final hits = <String>[];
      final client = MockClient((request) async {
        final url = request.url.toString();
        hits.add(url);
        if (url == 'https://cdn.example/part01') {
          return http.Response('broken', 503);
        }
        if (url == 'https://cdn2.example/part01') {
          return http.Response.bytes(part1, 200);
        }
        if (url == 'https://cdn.example/part02') {
          return http.Response.bytes(part2, 200);
        }
        return http.Response('', 404);
      });
      final installer = _FakeInstaller();
      final progress = <int>[];
      final outcome =
          await serviceWith(
            client,
            installer: installer,
            platformKey: 'android',
          ).downloadAndInstall(
            manifest,
            onProgress: (received, total) {
              progress.add(received);
              expect(total, whole.length);
            },
          );
      expect(outcome.usedMirror, isTrue);
      expect(outcome.sourceUrl, 'cdn:2 part(s)');
      expect(outcome.install.installed, isTrue);
      expect(installer.receivedBytes.single, whole);
      expect(
        installer.receivedPaths.single,
        endsWith('OmniForge-android-universal.apk'),
      );
      // Прогресс монотонно растёт от размера первой части до общего размера.
      expect(progress, isNotEmpty);
      expect(progress.last, whole.length);
      expect(
        hits,
        containsAllInOrder(<String>[
          'https://cdn.example/part01',
          'https://cdn2.example/part01',
          'https://cdn.example/part02',
        ]),
      );
      // Временные части и собранный файл удалены после установки.
      final leftovers = sandbox
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('omni_'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test(
      'chunked-ассет: несовпадение SHA-256 части на всех CDN → ошибка',
      () async {
        final part = utf8.encode('PART-DATA-0123456789');
        final manifest = UpdateManifest.fromJson(
          _manifest(
            assets: <String, Object?>{
              'windows': <String, Object?>{
                'file_name': 'big.zip',
                'size': part.length,
                'sha256': sha256.convert(part).toString(),
                'url': 'https://github.com/thodstein/omniforge/releases/download/auto-latest/big.zip',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{
                    'file_name': 'big.zip.part01',
                    'size': part.length,
                    'sha256': 'f' * 64,
                    'urls': <String>['https://cdn.example/part01'],
                  },
                ],
              },
            },
          ),
        );
        final client = MockClient((request) async {
          if (request.url.toString() == 'https://cdn.example/part01') {
            return http.Response.bytes(part, 200);
          }
          return http.Response('', 404);
        });
        await expectLater(
          serviceWith(client).downloadAndInstall(manifest),
          throwsA(
            isA<UpdateException>().having(
              (e) => e.message,
              'message',
              contains('часть big.zip.part01'),
            ),
          ),
        );
      },
    );

    test('chunked-ассет: части валидны, но итоговый SHA-256 не совпал → ошибка сборки', () async {
      final part = utf8.encode('PART-DATA-0123456789');
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': <String, Object?>{
              'file_name': 'big.zip',
              'size': part.length,
              'sha256': '0' * 64,
              'url': 'https://github.com/thodstein/omniforge/releases/download/auto-latest/big.zip',
              'parts': <Map<String, Object?>>[
                <String, Object?>{
                  'file_name': 'big.zip.part01',
                  'size': part.length,
                  'sha256': sha256.convert(part).toString(),
                  'urls': <String>['https://cdn.example/part01'],
                },
              ],
            },
          },
        ),
      );
      final client = MockClient((request) async {
        if (request.url.toString() == 'https://cdn.example/part01') {
          return http.Response.bytes(part, 200);
        }
        return http.Response('', 404);
      });
      await expectLater(
        serviceWith(client).downloadAndInstall(manifest),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('собранного файла'),
          ),
        ),
      );
      final leftovers = sandbox
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('omni_'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('всегда проверяет размер и SHA-256, даже если поля пусты', () async {
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response.bytes(bytes, 200);
      });
      UpdateManifest directManifest(UpdateAsset asset) => UpdateManifest(
        format: 2,
        version: '0.2.0',
        build: 4,
        releaseTag: 'auto-latest',
        releasedAt: '2026-12-26T12:00:00Z',
        notes: '',
        assets: <String, UpdateAsset>{'windows': asset},
      );

      await expectLater(
        serviceWith(client).downloadAndInstall(
          directManifest(
            UpdateAsset(
              fileName: 'file.zip',
              size: bytes.length,
              sha256: '',
              url: primary,
            ),
          ),
        ),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
      await expectLater(
        serviceWith(client).downloadAndInstall(
          directManifest(
            UpdateAsset(
              fileName: 'file.zip',
              size: 0,
              sha256: sha256.convert(bytes).toString(),
              url: primary,
            ),
          ),
        ),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('размер'),
          ),
        ),
      );
      final chunked = directManifest(
        UpdateAsset(
          fileName: 'big.zip',
          size: bytes.length,
          sha256: sha256.convert(bytes).toString(),
          url: primary,
          parts: <UpdateAssetPart>[
            UpdateAssetPart(
              fileName: 'big.zip.part01',
              size: bytes.length,
              sha256: '',
              urls: const <String>[primary],
            ),
          ],
        ),
      );
      await expectLater(
        serviceWith(client).downloadAndInstall(chunked),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            contains('SHA-256'),
          ),
        ),
      );
      expect(requests, 0);
    });

    test('usedMirror отражает фактически использованный URL, включая chunked', () async {
      const mirror = 'https://mirror.example/file.zip';
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      final noPrimaryManifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(
              bytes: bytes,
              fileName: 'file.zip',
              url: '',
              mirrors: const <String>[mirror],
            ),
          },
        ),
      );
      final mirrorClient = MockClient((request) async {
        if (request.url.toString() == mirror) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('', 404);
      });
      final mirrorOutcome = await serviceWith(mirrorClient)
          .downloadAndInstall(noPrimaryManifest);
      expect(mirrorOutcome.sourceUrl, mirror);
      expect(mirrorOutcome.usedMirror, isTrue);

      final chunkedManifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': <String, Object?>{
              'file_name': 'one.bin',
              'size': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
              'url': primary,
              'parts': <Map<String, Object?>>[
                <String, Object?>{
                  'file_name': 'one.bin.part01',
                  'size': bytes.length,
                  'sha256': sha256.convert(bytes).toString(),
                  'urls': <String>[primary],
                },
              ],
            },
          },
        ),
      );
      final primaryClient = MockClient((request) async {
        if (request.url.toString() == primary) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('', 404);
      });
      final chunkedOutcome = await serviceWith(primaryClient)
          .downloadAndInstall(chunkedManifest);
      expect(chunkedOutcome.usedMirror, isFalse);
      expect(chunkedOutcome.install.installed, isTrue);
    });

    test('удаляет собственный временный каталог при downloadDir == null', () async {
      Set<String> updateTempDirs() => Directory.systemTemp
          .listSync()
          .whereType<Directory>()
          .map((dir) => p.basename(dir.path))
          .where((name) => name.startsWith('omniforge_update_'))
          .toSet();
      UpdateService service(MockClient client) => UpdateService(
        client: client,
        currentVersion: current,
        manifestUrls: const <String>[
          'https://raw.example/omniforge_update.json',
        ],
        mirrorTemplates: const <String>['https://proxy.example/{url}'],
        installer: _FakeInstaller(),
        platformKey: 'windows',
        downloadDir: null,
        timeout: const Duration(seconds: 5),
        manifestTimeout: const Duration(seconds: 2),
      );
      const primary =
          'https://github.com/thodstein/omniforge/releases/download/auto-latest/file.zip';
      final manifest = UpdateManifest.fromJson(
        _manifest(
          assets: <String, Object?>{
            'windows': _asset(bytes: bytes, fileName: 'file.zip', url: primary),
          },
        ),
      );
      final before = updateTempDirs();
      final okClient = MockClient((request) async {
        if (request.url.toString() == primary) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('', 404);
      });
      final outcome = await service(okClient).downloadAndInstall(manifest);
      expect(outcome.install.installed, isTrue);
      expect(updateTempDirs().difference(before), isEmpty);

      final failClient = MockClient(
        (request) async => http.Response('down', 500),
      );
      await expectLater(
        service(failClient).downloadAndInstall(manifest),
        throwsA(isA<UpdateException>()),
      );
      expect(updateTempDirs().difference(before), isEmpty);
    });
  });
}
