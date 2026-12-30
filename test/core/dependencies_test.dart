import 'dart:convert';
import 'dart:io';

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

List<int> _zipBytes(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.add(ArchiveFile.bytes(name, utf8.encode(content)));
  });
  return ZipEncoder().encodeBytes(archive);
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
        expect(presets, hasLength(3));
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
