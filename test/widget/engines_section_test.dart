import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omniforge/core/deps/dependency_catalog.dart';
import 'package:omniforge/core/deps/dependency_installer.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/engines/base_engine.dart';
import 'package:omniforge/features/settings/engines_section.dart';
import 'package:path/path.dart' as p;

List<int> _zipBytes(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.add(ArchiveFile.bytes(name, utf8.encode(content)));
  });
  return ZipEncoder().encodeBytes(archive);
}

List<EngineHealth> _healths({Set<String> missing = const <String>{}}) {
  final ids = <String>{
    for (final package in kDependencyPackages) ...package.engineIds,
  };
  return <EngineHealth>[
    for (final id in ids)
      missing.contains(id)
          ? EngineHealth.unavailable(id)
          : EngineHealth(engineId: id, available: true, version: '1.0'),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'EnginesSection: нейтральные названия, кнопки «Установить» и «Установить все»',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sandbox = Directory.systemTemp.createTempSync('omniforge_deps_ui_');
      final enginesDir = Directory(p.join(sandbox.path, 'engines'));
      final modelsDir = Directory(p.join(sandbox.path, 'models'));
      final tempDir = Directory(p.join(sandbox.path, 'tmp'));
      tempDir.createSync(recursive: true);
      addTearDown(() {
        if (sandbox.existsSync()) {
          try {
            sandbox.deleteSync(recursive: true);
          } on FileSystemException {
            // Windows может держать файл недолго после записи.
          }
        }
      });

      final mediaZip = _zipBytes(<String, String>{
        'engines/ffmpeg.exe': 'ffmpeg-bin',
        'engines/ffprobe.exe': 'ffprobe-bin',
      });
      final ocrZip = _zipBytes(<String, String>{
        'engines/RapidOCR-json.exe': 'ocr-bin',
        'models/ch_PP-OCRv4_det_infer.onnx': 'det',
        'models/ch_ppocr_mobile_v2.0_cls_infer.onnx': 'cls',
        'models/cyrillic_PP-OCRv3_rec_infer.onnx': 'cyr',
        'models/en_PP-OCRv4_rec_infer.onnx': 'en',
        'models/cyrillic_dict.txt': 'dict',
        'models/en_dict.txt': 'dict',
      });
      final manifestUrl =
          'https://raw.githack.com/thodstein/omniforge/deps/dependencies.json';
      final manifest = jsonEncode(<String, Object?>{
        'format': 1,
        'release_tag': 'deps-latest',
        'packages': <Object?>[
          <String, Object?>{
            'id': 'media',
            'version': '1.0.0',
            'file_name': 'of-dep-media.zip',
            'size': mediaZip.length,
            'sha256': sha256.convert(mediaZip).toString(),
            'urls': <String>[
              'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-media.zip',
            ],
          },
          <String, Object?>{
            'id': 'ocr',
            'version': '1.0.0',
            'file_name': 'of-dep-ocr.zip',
            'size': ocrZip.length,
            'sha256': sha256.convert(ocrZip).toString(),
            'urls': <String>[
              'https://github.com/thodstein/omniforge/releases/download/deps-latest/of-dep-ocr.zip',
            ],
          },
        ],
      });
      final installer = DependencyInstaller(
        enginesDir: enginesDir,
        modelsDir: modelsDir,
        client: MockClient((request) async {
          final url = request.url.toString();
          if (url == manifestUrl) return http.Response(manifest, 200);
          if (url.endsWith('/of-dep-media.zip')) {
            return http.Response.bytes(mediaZip, 200);
          }
          if (url.endsWith('/of-dep-ocr.zip')) {
            return http.Response.bytes(ocrZip, 200);
          }
          return http.Response('not found', 404);
        }),
        tempDir: tempDir,
        manifestUrls: <String>[manifestUrl],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dependencyInstallerProvider.overrideWithValue(installer),
            engineHealthProvider.overrideWith(
              (ref) async => _healths(missing: <String>{'ffmpeg', 'rapidocr'}),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: <LocalizationsDelegate<dynamic>>[
              ...GlobalMaterialLocalizations.delegates,
              AppLocalizations.delegate,
            ],
            home: const Scaffold(
              body: SingleChildScrollView(child: EnginesSection()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Нейтральные названия и отсутствие сторонних брендов.
      for (final package in kDependencyPackages) {
        expect(
          find.byKey(ValueKey<String>('dep-row-${package.id}')),
          findsOneWidget,
        );
      }
      expect(find.text('Медиа-пакет'), findsOneWidget);
      expect(find.text('Распознавание текста'), findsOneWidget);
      expect(find.text('Компоненты'), findsOneWidget);
      for (final foreign in <String>[
        'FFmpeg',
        'RapidOCR',
        'LibreOffice',
        'Pandoc',
        '7-Zip',
        'ImageMagick',
        'MuPDF',
        'QPDF',
        'whisper.cpp',
      ]) {
        expect(
          find.textContaining(foreign),
          findsNothing,
          reason: 'В UI компонентов не должно быть бренда $foreign',
        );
      }
      expect(
        find.byKey(const ValueKey<String>('deps-install-all-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dep-install-media')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dep-install-ocr')),
        findsOneWidget,
      );

      // Установка всех отсутствующих компонентов.
      await tester.tap(
        find.byKey(const ValueKey<String>('deps-install-all-button')),
      );
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 10));
        if (find
            .textContaining('Установлено компонентов: 2')
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('Установлено компонентов: 2'), findsOneWidget);
      expect(
        File(p.join(enginesDir.path, 'ffmpeg.exe')).readAsStringSync(),
        'ffmpeg-bin',
      );
      expect(
        File(p.join(enginesDir.path, 'RapidOCR-json.exe')).readAsStringSync(),
        'ocr-bin',
      );
      expect(
        File(p.join(modelsDir.path, 'ch_PP-OCRv4_det_infer.onnx'))
            .readAsStringSync(),
        'det',
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );
}
