import 'dart:async';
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
import 'package:omniforge/core/deps/dependency_manifest.dart';
import 'package:omniforge/core/error/app_exception.dart';
import 'package:omniforge/core/l10n/app_localizations.dart';
import 'package:omniforge/core/process/cancellation.dart';
import 'package:omniforge/core/providers.dart';
import 'package:omniforge/core/widgets/omni_components.dart';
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

/// Управляемый установщик для проверки состояний очереди, прогресса и
/// отмены без реальной сети.
class _ScriptedInstaller extends DependencyInstaller {
  _ScriptedInstaller({
    required super.enginesDir,
    required super.modelsDir,
    this.hold = false,
    this.failuresByPackage = const <String, Object>{},
  }) : super(client: MockClient((_) async => http.Response('offline', 503)));

  final bool hold;
  final Map<String, Object> failuresByPackage;
  final List<String> started = <String>[];
  final Completer<void> gate = Completer<void>();
  CancellationToken? lastCancel;

  @override
  Future<DependencyBatchResult> installAll(
    Iterable<DependencyPackage> packages, {
    void Function(DependencyInstallProgress progress)? onProgress,
    CancellationToken? cancel,
  }) async {
    lastCancel = cancel;
    final installed = <String>[];
    final failures = <String, Object>{};
    for (final package in packages) {
      cancel?.throwIfCancelled();
      try {
        await installPackage(package, onProgress: onProgress, cancel: cancel);
        installed.add(package.id);
      } on CancelledException {
        rethrow;
      } on Object catch (error) {
        failures[package.id] = error;
      }
    }
    return DependencyBatchResult(installed: installed, failures: failures);
  }

  @override
  Future<DependencyInstallRecord> installPackage(
    DependencyPackage package, {
    void Function(DependencyInstallProgress progress)? onProgress,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    started.add(package.id);
    onProgress?.call(
      DependencyInstallProgress(
        packageId: package.id,
        stage: DependencyInstallStage.manifest,
      ),
    );
    final failure = failuresByPackage[package.id];
    if (failure != null) throw failure;
    cancel?.throwIfCancelled();
    onProgress?.call(
      DependencyInstallProgress(
        packageId: package.id,
        stage: DependencyInstallStage.download,
        receivedBytes: 40,
        totalBytes: 100,
      ),
    );
    if (hold) {
      final cancelled = Completer<void>();
      void onCancel() {
        if (!cancelled.isCompleted) cancelled.complete();
      }

      cancel?.onCancel(onCancel);
      try {
        await Future.any(<Future<void>>[gate.future, cancelled.future]);
      } finally {
        cancel?.removeOnCancel(onCancel);
      }
      cancel?.throwIfCancelled();
    }
    onProgress?.call(
      DependencyInstallProgress(
        packageId: package.id,
        stage: DependencyInstallStage.done,
        receivedBytes: 100,
        totalBytes: 100,
      ),
    );
    return DependencyInstallRecord(
      packageId: package.id,
      version: '1.0.0',
      sha256: 'a' * 64,
      installedAt: DateTime.utc(2027, 1, 1),
    );
  }
}

Widget _app({
  required Widget child,
  required DependencyInstaller installer,
  required List<EngineHealth> healths,
}) {
  return ProviderScope(
    overrides: [
      dependencyInstallerProvider.overrideWithValue(installer),
      engineHealthProvider.overrideWith((ref) async => healths),
    ],
    child: MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: <LocalizationsDelegate<dynamic>>[
        ...GlobalMaterialLocalizations.delegates,
        AppLocalizations.delegate,
      ],
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  String reason = 'условие не выполнилось',
  int attempts = 200,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail(reason);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ru = AppLocalizations(Locale('ru'));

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
        _app(
          child: const EnginesSection(),
          installer: installer,
          healths: _healths(missing: <String>{'ffmpeg', 'rapidocr'}),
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
      expect(
        find.byKey(const ValueKey<String>('deps-cancel-button')),
        findsNothing,
      );
      // Установленные компоненты подтверждены (зелёный статус-пилл).
      final pdfStatus = tester.widget<StatusPill>(
        find.byKey(const ValueKey<String>('dep-status-pdf')),
      );
      expect(pdfStatus.tone, PillTone.confirmed);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('dep-status-pdf')),
          matching: find.text(ru.tr('settings.deps.installed')),
        ),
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

  testWidgets(
    'EnginesSection: пакетная установка — прогресс только у активного, очередь и отмена',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sandbox = Directory.systemTemp.createTempSync('omniforge_deps_ui_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final installer = _ScriptedInstaller(
        enginesDir: Directory(p.join(sandbox.path, 'engines')),
        modelsDir: Directory(p.join(sandbox.path, 'models')),
        hold: true,
      );
      await tester.pumpWidget(
        _app(
          child: const EnginesSection(),
          installer: installer,
          healths: _healths(missing: <String>{'ffmpeg', 'rapidocr'}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('deps-install-all-button')),
      );
      await _pumpUntil(
        tester,
        () => installer.started.isNotEmpty,
        reason: 'установка не началась',
      );

      // Активен только первый компонент; у остальных — статус «в очереди»
      // без полосы прогресса.
      expect(installer.started, <String>['media']);
      expect(
        find.byKey(const ValueKey<String>('dep-progress-media')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dep-progress-ocr')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('dep-row-ocr')),
          matching: find.byType(LinearProgressIndicator),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('dep-status-ocr')),
          matching: find.text(ru.tr('settings.deps.queued')),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('deps-cancel-button')),
        findsOneWidget,
      );

      // Отмена: токен отменён, установка прервана, следующий пакет не начат.
      await tester.tap(
        find.byKey(const ValueKey<String>('deps-cancel-button')),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('deps-cancel-button'))
            .evaluate()
            .isEmpty,
        reason: 'отмена не завершила установку',
      );
      expect(installer.lastCancel?.isCancelled, isTrue);
      expect(installer.started, <String>['media']);
      expect(
        find.byKey(const ValueKey<String>('dep-progress-media')),
        findsNothing,
      );
      expect(find.text(ru.tr('settings.deps.cancelled')), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );

  testWidgets(
    'EnginesSection: понятная ошибка установки без технических деталей',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sandbox = Directory.systemTemp.createTempSync('omniforge_deps_ui_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final installer = _ScriptedInstaller(
        enginesDir: Directory(p.join(sandbox.path, 'engines')),
        modelsDir: Directory(p.join(sandbox.path, 'models')),
        failuresByPackage: <String, Object>{
          'media': TimeoutException('raw detail'),
        },
      );
      await tester.pumpWidget(
        _app(
          child: const EnginesSection(),
          installer: installer,
          healths: _healths(missing: <String>{'ffmpeg'}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('deps-install-all-button')),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('dep-error-media'))
            .evaluate()
            .isNotEmpty,
        reason: 'ошибка установки не показана',
      );
      final errorText = tester.widget<Text>(
        find.byKey(const ValueKey<String>('dep-error-media')),
      );
      expect(errorText.data, ru.tr('settings.deps.error.timeout'));
      expect(errorText.data, isNot(contains('TimeoutException')));
      expect(errorText.data, isNot(contains('raw detail')));
      expect(
        find.text(
          ru.tr(
            'settings.deps.installPartial',
            params: <String, String>{'installed': '0', 'failed': '1'},
          ),
        ),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );

  test(
    'describeDependencyInstallError: локализованное сопоставление ошибок',
    () {
      expect(
        describeDependencyInstallError(
          ru,
          const DependencyException('Компонент повреждён'),
        ),
        'Компонент повреждён',
      );
      expect(
        describeDependencyInstallError(ru, const SocketException('closed')),
        ru.tr('settings.deps.error.network'),
      );
      expect(
        describeDependencyInstallError(ru, TimeoutException('slow')),
        ru.tr('settings.deps.error.timeout'),
      );
      expect(
        describeDependencyInstallError(ru, const FormatException('bad json')),
        ru.tr('settings.deps.error.corrupt'),
      );
      expect(
        describeDependencyInstallError(
          ru,
          const FileSystemException('disk full', '/tmp/a'),
        ),
        ru.tr(
          'settings.deps.error.disk',
          params: <String, String>{'error': 'disk full'},
        ),
      );
      final unknown = describeDependencyInstallError(
        ru,
        StateError('boom detail'),
      );
      expect(unknown, ru.tr('settings.deps.error.generic'));
      expect(unknown, isNot(contains('boom detail')));
      expect(unknown, isNot(contains('StateError')));
    },
  );
}
