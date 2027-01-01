import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:omniforge/core/content/fileconverter_presets.dart';
import 'package:omniforge/core/content/format_catalog.dart';
import 'package:omniforge/core/deps/dependency_catalog.dart';
import 'package:omniforge/core/deps/dependency_installer.dart';
import 'package:omniforge/core/deps/dependency_manifest.dart';
import 'package:path/path.dart' as p;

const String _testManifestUrl =
    'https://raw.githubusercontent.com/thodstein/omniforge/deps/dependencies.json';
const String _testPackageUrl =
    'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip';

List<int> _zipBytes(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.add(ArchiveFile.bytes(name, utf8.encode(content)));
  });
  return ZipEncoder().encodeBytes(archive);
}

DependencyInstaller _installerFor({
  required Directory enginesDir,
  required Directory modelsDir,
  required Directory tempDir,
  required List<int> packageBytes,
  required Future<http.Response> Function(http.Request request)
  onPackageRequest,
  String packageId = 'archive',
  String fileName = 'of-dep-archive.zip',
  String packageUrl = _testPackageUrl,
}) {
  final manifest = jsonEncode(<String, Object?>{
    'format': 1,
    'release_tag': 'deps-latest',
    'packages': <Object?>[
      <String, Object?>{
        'id': packageId,
        'version': '1.0.0',
        'file_name': fileName,
        'size': packageBytes.length,
        'sha256': sha256.convert(packageBytes).toString(),
        'urls': <String>[packageUrl],
      },
    ],
  });
  return DependencyInstaller(
    enginesDir: enginesDir,
    modelsDir: modelsDir,
    client: MockClient((request) async {
      if (request.url.toString() == _testManifestUrl) {
        return http.Response(manifest, 200);
      }
      return onPackageRequest(request);
    }),
    tempDir: tempDir,
    manifestUrls: <String>[_testManifestUrl],
  );
}

/// Меняет заявленный (uncompressed) размер записи ZIP в локальном и
/// центральном заголовках, оставляя данные и CRC нетронутыми.
List<int> _patchUncompressedSize(List<int> zip, int newSize) {
  final bytes = Uint8List.fromList(zip);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i + 30 <= bytes.length; i++) {
    final signature = data.getUint32(i, Endian.little);
    if (signature == 0x04034b50 && i + 26 <= bytes.length) {
      data.setUint32(i + 22, newSize, Endian.little);
    } else if (signature == 0x02014b50 && i + 28 <= bytes.length) {
      data.setUint32(i + 24, newSize, Endian.little);
    }
  }
  return bytes;
}

/// Заменяет ASCII-подстроку той же длины в байтах (для «сырых» имён ZIP,
/// которые ZipEncoder нормализует при кодировании).
List<int> _patchAscii(List<int> data, String from, String to) {
  final fromBytes = latin1.encode(from);
  final toBytes = latin1.encode(to);
  if (fromBytes.length != toBytes.length) {
    throw ArgumentError('Длины подстрок должны совпадать');
  }
  final bytes = Uint8List.fromList(data);
  for (var i = 0; i <= bytes.length - fromBytes.length; i++) {
    var matches = true;
    for (var j = 0; j < fromBytes.length; j++) {
      if (bytes[i + j] != fromBytes[j]) {
        matches = false;
        break;
      }
    }
    if (matches) {
      bytes.setRange(i, i + toBytes.length, toBytes);
    }
  }
  return bytes;
}

void main() {
  group('DependencyManifest', () {
    test('разбирает корректный манифест и отвергает опасные записи', () {
      final entryBytes = utf8.encode('payload');
      final sha = sha256.convert(entryBytes).toString();
      final manifest = DependencyManifest.parse(
        jsonEncode(<String, Object?>{
          'format': 1,
          'release_tag': 'deps-latest',
          'packages': <Object?>[
            <String, Object?>{
              'id': 'archive',
              'version': '1.0.0',
              'file_name': 'of-dep-archive.zip',
              'size': entryBytes.length,
              'sha256': sha,
              'urls': <String>[
                'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip',
              ],
            },
          ],
        }),
      );
      expect(manifest.format, 1);
      expect(manifest.releaseTag, 'deps-latest');
      expect(manifest.entryFor('archive')?.size, entryBytes.length);
      expect(manifest.entryFor('missing'), isNull);

      expect(
        () => DependencyManifest.parse(
          jsonEncode(<String, Object?>{
            'format': 1,
            'packages': <Object?>[
              <String, Object?>{
                'id': 'archive',
                'version': '1',
                'file_name': '../evil.zip',
                'size': 10,
                'sha256': 'a' * 64,
                'url': 'https://github.com/x/y.zip',
              },
            ],
          }),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse(
          jsonEncode(<String, Object?>{
            'format': 1,
            'packages': <Object?>[
              <String, Object?>{
                'id': 'archive',
                'version': '1',
                'file_name': 'ok.zip',
                'size': 10,
                'sha256': 'not-a-hash',
                'url': 'https://github.com/x/y.zip',
              },
            ],
          }),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse('{"format": 2, "packages": []}'),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse('not json'),
        throwsA(isA<DependencyException>()),
      );
    });

    test('отклоняет превышение лимитов манифеста и некорректные URL', () {
      Map<String, Object?> packageEntry({
        String id = 'archive',
        String fileName = 'of-dep-archive.zip',
        Object size = 10,
        Object urls = const <String>['https://github.com/x/y.zip'],
      }) {
        return <String, Object?>{
          'id': id,
          'version': '1.0.0',
          'file_name': fileName,
          'size': size,
          'sha256': 'a' * 64,
          'urls': urls,
        };
      }

      String manifestWith(List<Object?> packages) =>
          jsonEncode(<String, Object?>{'format': 1, 'packages': packages});

      expect(
        () => DependencyManifest.parse(manifestWith(<Object?>[packageEntry()])),
        returnsNormally,
      );
      expect(
        () => DependencyManifest.parse(
          manifestWith(<Object?>[
            packageEntry(
              urls: List<String>.generate(
                DependencyManifest.maxUrlsPerPackage + 1,
                (index) => 'https://github.com/x/y-$index.zip',
              ),
            ),
          ]),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse(
          manifestWith(<Object?>[
            packageEntry(urls: const <String>['ftp://github.com/x/y.zip']),
          ]),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse(
          manifestWith(<Object?>[
            packageEntry(size: DependencyManifest.maxPackageBytes + 1),
          ]),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse(
          manifestWith(<Object?>[packageEntry(fileName: '.hidden.zip')]),
        ),
        throwsA(isA<DependencyException>()),
      );
      expect(
        () => DependencyManifest.parse(
          manifestWith(<Object?>[
            for (var i = 0; i <= DependencyManifest.maxPackages; i++)
              packageEntry(
                id: 'pkg$i',
                fileName: 'of-dep-$i.zip',
                urls: <String>['https://github.com/x/$i.zip'],
              ),
          ]),
        ),
        throwsA(isA<DependencyException>()),
      );
    });
  });

  group('DependencyInstaller', () {
    late Directory sandbox;
    late Directory enginesDir;
    late Directory modelsDir;
    late Directory tempDir;

    setUp(() async {
      sandbox = await Directory.systemTemp.createTemp('omniforge_deps_test_');
      enginesDir = Directory(p.join(sandbox.path, 'engines'));
      modelsDir = Directory(p.join(sandbox.path, 'models'));
      tempDir = Directory(p.join(sandbox.path, 'tmp'));
      await tempDir.create(recursive: true);
    });

    tearDown(() async {
      if (await sandbox.exists()) {
        await sandbox.delete(recursive: true);
      }
    });

    test('разрешает только домены нашего репозитория', () {
      expect(
        DependencyInstaller.isAllowedUrl(
          'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip',
        ),
        isTrue,
      );
      expect(
        DependencyInstaller.isAllowedUrl(
          'https://raw.githubusercontent.com/thodstein/omniforge/deps/dependencies.json',
        ),
        isTrue,
      );
      expect(
        DependencyInstaller.isAllowedUrl(
          'https://cdn.jsdelivr.net/gh/thodstein/omniforge@deps/dependencies.json',
        ),
        isTrue,
      );
      expect(
        DependencyInstaller.isAllowedUrl(
          'https://raw.githack.com/thodstein/omniforge/deps/dependencies.json',
        ),
        isTrue,
      );
      expect(
        DependencyInstaller.isAllowedUrl('https://evil.example.com/a.zip'),
        isFalse,
      );
      expect(
        DependencyInstaller.isAllowedUrl('ftp://github.com/a.zip'),
        isFalse,
      );
    });

    test('устанавливает пакет из нашего репозитория и проверяет SHA-256', () async {
      final packageBytes = _zipBytes(<String, String>{
        'engines/7z.exe': 'fake-7z',
        'engines/7z.dll': 'fake-dll',
      });
      final digest = sha256.convert(packageBytes).toString();
      final manifestUrl =
          'https://raw.githubusercontent.com/thodstein/omniforge/deps/dependencies.json';
      final packageUrl =
          'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip';
      final manifest = jsonEncode(<String, Object?>{
        'format': 1,
        'release_tag': 'deps-latest',
        'packages': <Object?>[
          <String, Object?>{
            'id': 'archive',
            'version': '1.0.0',
            'file_name': 'of-dep-archive.zip',
            'size': packageBytes.length,
            'sha256': digest,
            'urls': <String>[packageUrl],
          },
        ],
      });
      var manifestRequests = 0;
      var packageRequests = 0;
      final client = MockClient((request) async {
        if (request.url.toString() == manifestUrl) {
          manifestRequests++;
          return http.Response(manifest, 200);
        }
        if (request.url.toString() == packageUrl) {
          packageRequests++;
          return http.Response.bytes(packageBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final installer = DependencyInstaller(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        client: client,
        tempDir: tempDir,
        manifestUrls: <String>[manifestUrl],
      );
      final stages = <DependencyInstallStage>[];
      final record = await installer.installPackage(
        dependencyPackageById('archive')!,
        onProgress: (progress) => stages.add(progress.stage),
      );
      expect(manifestRequests, 1);
      expect(packageRequests, 1);
      expect(record.packageId, 'archive');
      expect(
        await File(p.join(enginesDir.path, '7z.exe')).readAsString(),
        'fake-7z',
      );
      expect(
        await File(p.join(enginesDir.path, '7z.dll')).readAsString(),
        'fake-dll',
      );
      expect(stages, contains(DependencyInstallStage.download));
      expect(stages, contains(DependencyInstallStage.verify));
      expect(stages, contains(DependencyInstallStage.extract));
      expect(stages.last, DependencyInstallStage.done);
      expect(
        installer.hasRequiredFiles(dependencyPackageById('archive')!),
        isTrue,
      );
      final records = await installer.readRecords();
      expect(records['archive']?.sha256, digest);

      // Повторная установка использует кэш манифеста (без лишней сети).
      await installer.installPackage(dependencyPackageById('archive')!);
      expect(manifestRequests, 1);
      expect(packageRequests, 2);
      // Staging внутри переданного tempDir полностью очищается.
      expect(tempDir.listSync(), isEmpty);
    });

    test('отклоняет несовпадение SHA-256 и не распаковывает архив', () async {
      final packageBytes = _zipBytes(<String, String>{
        'engines/7z.exe': 'tampered',
      });
      final manifestUrl =
          'https://raw.githubusercontent.com/thodstein/omniforge/deps/dependencies.json';
      final packageUrl =
          'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip';
      final manifest = jsonEncode(<String, Object?>{
        'format': 1,
        'packages': <Object?>[
          <String, Object?>{
            'id': 'archive',
            'version': '1.0.0',
            'file_name': 'of-dep-archive.zip',
            'size': packageBytes.length,
            'sha256': '0' * 64,
            'urls': <String>[packageUrl],
          },
        ],
      });
      final installer = DependencyInstaller(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        client: MockClient((request) async {
          if (request.url.toString() == manifestUrl) {
            return http.Response(manifest, 200);
          }
          return http.Response.bytes(packageBytes, 200);
        }),
        tempDir: tempDir,
        manifestUrls: <String>[manifestUrl],
      );
      await expectLater(
        installer.installPackage(dependencyPackageById('archive')!),
        throwsA(isA<DependencyException>()),
      );
      expect(await File(p.join(enginesDir.path, '7z.exe')).exists(), isFalse);
    });

    test('отклоняет path traversal в ZIP и неподдерживаемый корень', () async {
      Future<DependencyInstaller> buildInstaller(List<int> bytes) async {
        final manifestUrl =
            'https://raw.githubusercontent.com/thodstein/omniforge/deps/dependencies.json';
        final packageUrl =
            'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-archive.zip';
        final manifest = jsonEncode(<String, Object?>{
          'format': 1,
          'packages': <Object?>[
            <String, Object?>{
              'id': 'archive',
              'version': '1.0.0',
              'file_name': 'of-dep-archive.zip',
              'size': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
              'urls': <String>[packageUrl],
            },
          ],
        });
        return DependencyInstaller(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          client: MockClient((request) async {
            if (request.url.toString() == manifestUrl) {
              return http.Response(manifest, 200);
            }
            return http.Response.bytes(bytes, 200);
          }),
          tempDir: tempDir,
          manifestUrls: <String>[manifestUrl],
        );
      }

      final traversal = _zipBytes(<String, String>{
        'engines/../evil.txt': 'boom',
      });
      final installer1 = await buildInstaller(traversal);
      await expectLater(
        installer1.installPackage(dependencyPackageById('archive')!),
        throwsA(isA<DependencyException>()),
      );
      expect(await File(p.join(sandbox.path, 'evil.txt')).exists(), isFalse);

      final wrongRoot = _zipBytes(<String, String>{'other/file.txt': 'x'});
      final installer2 = await buildInstaller(wrongRoot);
      await expectLater(
        installer2.installPackage(dependencyPackageById('archive')!),
        throwsA(isA<DependencyException>()),
      );
    });

    test('отклоняет .omni-deps, скрытые сегменты и обратные слэши', () async {
      final badPaths = <String>[
        'engines/.omni-deps/ocr.json',
        'models/.hidden/file.bin',
        r'engines\7z.exe',
        'engines/sub/../evil.txt',
      ];
      for (final badPath in badPaths) {
        final bytes = badPath.contains('\\')
            ? _patchAscii(
                _zipBytes(<String, String>{'engines/7z.exe': 'boom'}),
                'engines/7z.exe',
                badPath,
              )
            : _zipBytes(<String, String>{badPath: 'boom'});
        final installer = _installerFor(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          tempDir: tempDir,
          packageBytes: bytes,
          onPackageRequest: (request) async {
            if (request.url.toString() == _testPackageUrl) {
              return http.Response.bytes(bytes, 200);
            }
            return http.Response('not found', 404);
          },
        );
        await expectLater(
          installer.installPackage(dependencyPackageById('archive')!),
          throwsA(isA<DependencyException>()),
          reason: 'Путь «$badPath» должен быть отклонён',
        );
        expect(
          await File(p.join(enginesDir.path, '.omni-deps', 'ocr.json'))
              .exists(),
          isFalse,
        );
        expect(
          await File(p.join(enginesDir.path, '.omni-deps', 'archive.json'))
              .exists(),
          isFalse,
        );
        expect(tempDir.listSync(), isEmpty);
      }
    });

    test('отклоняет ZIP-бомбу по объёму распаковки', () async {
      final bigContent = 'A' * (2 * 1024 * 1024);
      final bytes = _zipBytes(<String, String>{'engines/big.bin': bigContent});
      expect(
        bytes.length * DependencyInstaller.extractionExpansionFactor,
        lessThan(bigContent.length),
      );
      final installer = _installerFor(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        tempDir: tempDir,
        packageBytes: bytes,
        onPackageRequest: (request) async {
          if (request.url.toString() == _testPackageUrl) {
            return http.Response.bytes(bytes, 200);
          }
          return http.Response('not found', 404);
        },
      );
      await expectLater(
        installer.installPackage(dependencyPackageById('archive')!),
        throwsA(
          isA<DependencyException>().having(
            (e) => e.message,
            'message',
            contains('распаковки'),
          ),
        ),
      );
      expect(await File(p.join(enginesDir.path, 'big.bin')).exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test('отклоняет архив с чрезмерным числом файлов', () async {
      final entries = <String, String>{
        for (var i = 0; i <= DependencyInstaller.maxExtractedFiles; i++)
          'engines/f$i.txt': 'x',
      };
      final bytes = _zipBytes(entries);
      final installer = _installerFor(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        tempDir: tempDir,
        packageBytes: bytes,
        onPackageRequest: (request) async {
          if (request.url.toString() == _testPackageUrl) {
            return http.Response.bytes(bytes, 200);
          }
          return http.Response('not found', 404);
        },
      );
      await expectLater(
        installer.installPackage(dependencyPackageById('archive')!),
        throwsA(
          isA<DependencyException>().having(
            (e) => e.message,
            'message',
            contains('слишком много файлов'),
          ),
        ),
      );
      expect(await Directory(p.join(enginesDir.path)).exists(), isTrue);
      expect(await File(p.join(enginesDir.path, 'f0.txt')).exists(), isFalse);
      expect(tempDir.listSync(), isEmpty);
    });

    test(
      'отклоняет запись, фактически превышающую заявленный размер',
      () async {
        final original = _zipBytes(<String, String>{
          'engines/small.txt': 'A' * 4096,
        });
        final patched = _patchUncompressedSize(original, 10);
        final installer = _installerFor(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          tempDir: tempDir,
          packageBytes: patched,
          onPackageRequest: (request) async {
            if (request.url.toString() == _testPackageUrl) {
              return http.Response.bytes(patched, 200);
            }
            return http.Response('not found', 404);
          },
        );
        await expectLater(
          installer.installPackage(dependencyPackageById('archive')!),
          throwsA(isA<DependencyException>()),
        );
        expect(
          await File(p.join(enginesDir.path, 'small.txt')).exists(),
          isFalse,
        );
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test(
      'откатывает уже перемещённые файлы и восстанавливает перезаписанные',
      () async {
        await enginesDir.create(recursive: true);
        final existingDll = File(p.join(enginesDir.path, '7z.dll'))
          ..writeAsStringSync('old-dll');
        final blocker = File(p.join(enginesDir.path, 'blocked'))
          ..writeAsStringSync('blocker');
        final bytes = _zipBytes(<String, String>{
          'engines/7z.exe': 'new-7z',
          'engines/7z.dll': 'new-dll',
          'engines/blocked/file.txt': 'boom',
        });
        final installer = _installerFor(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          tempDir: tempDir,
          packageBytes: bytes,
          onPackageRequest: (request) async {
            if (request.url.toString() == _testPackageUrl) {
              return http.Response.bytes(bytes, 200);
            }
            return http.Response('not found', 404);
          },
        );
        await expectLater(
          installer.installPackage(dependencyPackageById('archive')!),
          throwsA(isA<DependencyException>()),
        );
        expect(await File(p.join(enginesDir.path, '7z.exe')).exists(), isFalse);
        expect(await existingDll.readAsString(), 'old-dll');
        expect(await blocker.readAsString(), 'blocker');
        expect(await blocker.exists(), isTrue);
        expect(
          await File(p.join(enginesDir.path, '.omni-deps', 'archive.json'))
              .exists(),
          isFalse,
        );
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test('читает только присутствующие маркеры и проверяет SHA-256', () async {
      final packageBytes = _zipBytes(<String, String>{
        'engines/7z.exe': 'fake-7z',
        'engines/7z.dll': 'fake-dll',
      });
      final expectedSha = sha256.convert(packageBytes).toString();
      final installer = _installerFor(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        tempDir: tempDir,
        packageBytes: packageBytes,
        onPackageRequest: (request) async {
          if (request.url.toString() == _testPackageUrl) {
            return http.Response.bytes(packageBytes, 200);
          }
          return http.Response('not found', 404);
        },
      );
      await installer.installPackage(dependencyPackageById('archive')!);
      final records = await installer.readRecords();
      expect(records.keys, <String>['archive']);
      expect(records['archive']!.sha256, expectedSha);

      await File(p.join(enginesDir.path, '.omni-deps', 'pdf.json'))
          .writeAsString('not json');
      final withCorrupt = await installer.readRecords();
      expect(withCorrupt.keys, <String>['archive']);
      expect(withCorrupt.containsKey('pdf'), isFalse);

      final archivePackage = dependencyPackageById('archive')!;
      expect(
        installer.isPackageInstalled(
          archivePackage,
          records: records,
          expectedSha256: expectedSha,
        ),
        isTrue,
      );
      expect(
        installer.isPackageInstalled(
          archivePackage,
          records: records,
          expectedSha256: 'f' * 64,
        ),
        isFalse,
      );
      expect(
        installer.isPackageInstalled(
          archivePackage,
          records: <String, DependencyInstallRecord?>{'archive': null},
        ),
        isFalse,
      );
      expect(
        installer.isPackageInstalled(
          archivePackage,
          records: <String, DependencyInstallRecord?>{},
        ),
        isFalse,
      );
      expect(installer.isPackageInstalled(archivePackage), isTrue);
    });

    test(
      'следует разрешённому перенаправлению и отклоняет чужой хост',
      () async {
        final packageBytes = _zipBytes(<String, String>{
          'engines/7z.exe': 'fake-7z',
          'engines/7z.dll': 'fake-dll',
        });
        const redirectedUrl =
            'https://objects.githubusercontent.com/assets/of-dep-archive.zip';
        final hits = <String>[];
        final okInstaller = _installerFor(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          tempDir: tempDir,
          packageBytes: packageBytes,
          onPackageRequest: (request) async {
            final url = request.url.toString();
            hits.add(url);
            if (url == _testPackageUrl) {
              return http.Response(
                '',
                302,
                headers: <String, String>{'location': redirectedUrl},
              );
            }
            if (url == redirectedUrl) {
              return http.Response.bytes(packageBytes, 200);
            }
            return http.Response('not found', 404);
          },
        );
        await okInstaller.installPackage(dependencyPackageById('archive')!);
        expect(
          hits,
          containsAllInOrder(<String>[_testPackageUrl, redirectedUrl]),
        );
        expect(
          await File(p.join(enginesDir.path, '7z.exe')).readAsString(),
          'fake-7z',
        );

        final badHits = <String>[];
        final badInstaller = _installerFor(
          enginesDir: enginesDir,
          modelsDir: modelsDir,
          tempDir: tempDir,
          packageBytes: packageBytes,
          onPackageRequest: (request) async {
            final url = request.url.toString();
            badHits.add(url);
            if (url == _testPackageUrl) {
              return http.Response(
                '',
                302,
                headers: <String, String>{
                  'location': 'https://evil.example.com/of-dep-archive.zip',
                },
              );
            }
            return http.Response.bytes(packageBytes, 200);
          },
        );
        await expectLater(
          badInstaller.installPackage(dependencyPackageById('archive')!),
          throwsA(
            isA<DependencyException>().having(
              (e) => e.message,
              'message',
              contains('недопустимый адрес'),
            ),
          ),
        );
        expect(badHits.any((url) => url.contains('evil.example.com')), isFalse);
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test('ограничивает число перенаправлений при скачивании', () async {
      final packageBytes = _zipBytes(<String, String>{
        'engines/7z.exe': 'fake-7z',
      });
      final hits = <String>[];
      final installer = _installerFor(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        tempDir: tempDir,
        packageBytes: packageBytes,
        onPackageRequest: (request) async {
          final url = request.url.toString();
          hits.add(url);
          final next = hits.length;
          return http.Response(
            '',
            302,
            headers: <String, String>{
              'location':
                  'https://github.com/thodstein/omniforge/releases/download/deps-latest/redirect-$next',
            },
          );
        },
      );
      await expectLater(
        installer.installPackage(dependencyPackageById('archive')!),
        throwsA(
          isA<DependencyException>().having(
            (e) => e.message,
            'message',
            contains('перенаправлений'),
          ),
        ),
      );
      expect(hits.length, DependencyInstaller.maxRedirects + 1);
      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('Контент доноров', () {
    test(
      'FileConverter presets разбираются из XML и дают параметры convert.file',
      () async {
        final files = Directory('assets/donor/fileconverter')
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.xml'))
            .toList(growable: false);
        final presets = await FileConverterPresetCatalog.loadFromFiles(files);
        expect(presets, hasLength(79));
        final donorDefaults = await FileConverterPresetCatalog.loadFromFiles(
          files.where((file) => file.path.endsWith('Settings.default.xml')),
        );
        expect(donorDefaults, hasLength(76));
        expect(
          presets.map((preset) => preset.id).toSet(),
          hasLength(presets.length),
        );
        final byId = <String, FileConverterPreset>{
          for (final preset in presets) preset.id: preset,
        };
        final mp4 = byId['to-mp4-24fps']!;
        expect(mp4.targetFormat, 'mp4');
        expect(mp4.jobInput['videoCodec'], 'libx264');
        expect(mp4.jobInput['audioCodec'], 'aac');
        expect(mp4.jobInput['crf'], 21);
        expect(mp4.jobInput['preset'], 'medium');
        expect(mp4.jobInput['frameRate'], 24);
        expect(mp4.jobInput['audioBitrateKbps'], 155);
        expect(mp4.acceptsExtension('mkv'), isTrue);
        expect(mp4.title('ru'), 'MP4 24 кадра/с');
        expect(mp4.title('en'), 'MP4 24 fps');

        final mp3 = byId['to-low-bitrate-mp3']!;
        expect(mp3.targetFormat, 'mp3');
        expect(mp3.jobInput['audioCodec'], 'libmp3lame');
        expect(mp3.jobInput['audioBitrateKbps'], 32);
        expect(mp3.jobInput['sampleRate'], 44100);

        final wav = byId['to-48k-sample-rate-wav']!;
        expect(wav.targetFormat, 'wav');
        expect(wav.jobInput['audioCodec'], 'pcm_s16le');
        expect(wav.jobInput['sampleRate'], 48000);
      },
    );

    test('каталог форматов и подборки заполнены и согласованы', () {
      expect(kFormatFamilies, hasLength(6));
      expect(allCatalogFormatExtensions(), contains('pdf'));
      expect(allCatalogFormatExtensions(), contains('mp4'));
      expect(allCatalogFormatExtensions(), contains('json'));
      for (final family in kFormatFamilies) {
        expect(family.title('ru').trim(), isNotEmpty);
        expect(family.title('en').trim(), isNotEmpty);
        expect(family.inputs, isNotEmpty);
        expect(family.outputs, isNotEmpty);
      }
    });
  });
}
