import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../engines/base_engine.dart';
import '../engines/engine_registry.dart';
import '../engines/image/android_image_codec_engine.dart';
import '../engines/image/imagemagick_engine.dart';
import '../engines/ocr/android_ocr_engine.dart';
import '../engines/ocr/ocr_engine.dart';
import '../engines/ocr/windows_ocr_engine.dart';
import '../engines/pdf/android_pdf_engine.dart';
import '../engines/pdf/pdf_engine.dart';
import '../engines/pdf/windows_pdf_engine.dart';
import '../engines/sidecar/sidecar_paths.dart';
import '../features/image_tools/image_jobs.dart';
import '../features/ocr/ocr_jobs.dart';
import '../features/pdf_tools/pdf_jobs.dart';
import '../features/updates/update_service.dart';
import '../platform/windows_quick_capture.dart';
import 'app_config.dart';
import 'app_version.dart';
import 'jobs/job_queue.dart';
import 'process/temp_file_manager.dart';
import 'security/auth_service.dart';
import 'security/secure_cards_service.dart';
import 'storage/app_database.dart';
import 'storage/app_paths.dart';
import 'storage/key_store.dart';

/// Пути приложения. Переопределяется в `main()` и тестах.
final appPathsProvider = Provider<AppPaths>(
  (ref) => throw StateError('appPathsProvider должен быть переопределён'),
);

/// Защищённое хранилище ОС (в тестах переопределяется на InMemoryKeyStore).
final keyStoreProvider = Provider<KeyStore>((ref) => FlutterSecureKeyStore());

/// Сервис PIN/биометрии и ключей шифрования.
final authServiceProvider = Provider<AuthService>(
  (ref) => AuthService(keyStore: ref.watch(keyStoreProvider)),
);

/// Зашифрованная база данных Drift/SQLCipher.
final databaseProvider = FutureProvider<AppDatabase>((ref) async {
  final paths = ref.watch(appPathsProvider);
  final auth = ref.watch(authServiceProvider);
  final keyHex = await auth.databaseKeyHex();
  final database = await AppDatabase.openEncrypted(
    file: paths.databaseFile,
    keyHex: keyHex,
  );
  ref.onDispose(() async {
    await database.close();
  });
  return database;
});

/// Менеджер временных файлов (`.omniforge/temp`).
final tempFileManagerProvider = Provider<TempFileManager>((ref) {
  final paths = ref.watch(appPathsProvider);
  return TempFileManager(paths.tempRoot);
});

/// Пути к каталогам движков и моделей.
final sidecarPathsProvider = Provider<SidecarPaths>(
  (ref) => SidecarPaths.locate(),
);

/// Реестр адаптеров движков (OCR-адаптер — платформенный, с health-check моделей).
final engineRegistryProvider = Provider<EngineRegistry>((ref) {
  final paths = ref.watch(sidecarPathsProvider);
  final ocr = ref.watch(ocrEngineProvider);
  final adapters = <ProcessingEngineAdapter>[
    for (final adapter in EngineRegistry.defaultSidecarAdapters(paths))
      if (adapter.id != 'rapidocr') adapter,
    ocr,
  ];
  final registry = EngineRegistry(paths: paths, adapters: adapters);
  ref.onDispose(registry.dispose);
  return registry;
});

/// Health-check всех движков (кэшируется; обновляется через invalidate).
final engineHealthProvider = FutureProvider<List<EngineHealth>>(
  (ref) => ref.watch(engineRegistryProvider).probeAll(),
);

/// Адаптер обработки изображений: ImageMagick на десктопе, нативные кодеки на Android.
final imageEngineProvider = Provider<ImageEngine>((ref) {
  final ImageEngine engine = Platform.isAndroid
      ? AndroidImageCodecEngine()
      : ImageMagickEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// Адаптер PDF-студии: MuPDF+QPDF на Windows, PDFBox-Android + PdfRenderer на Android.
final pdfEngineProvider = Provider<PdfEngine>((ref) {
  final PdfEngine engine = Platform.isAndroid
      ? AndroidPdfEngine()
      : WindowsPdfEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// Адаптер OCR: RapidOCR-json (Windows) или ONNX Runtime Android (нативный мост).
final ocrEngineProvider = Provider<OcrEngine>((ref) {
  final OcrEngine engine = Platform.isAndroid
      ? AndroidOcrEngine()
      : WindowsOcrEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// Быстрый захват экрана/буфера обмена (Win32 MethodChannel; на других ОС — заглушка
/// `isSupported == false` без платформенных вызовов).
final windowsQuickCaptureProvider = Provider<WindowsQuickCapture>((ref) {
  final capture = WindowsQuickCapture();
  ref.onDispose(capture.dispose);
  return capture;
});

/// Защищённые карточки реквизитов (AES-256-GCM, ключ из ключа БД).
final secureCardsServiceProvider = FutureProvider<SecureCardsService>((
  ref,
) async {
  final database = await ref.watch(databaseProvider.future);
  return SecureCardsService(
    database: database,
    authService: ref.watch(authServiceProvider),
  );
});

/// Очередь заданий с пулом воркеров. Создаётся после открытия зашифрованной БД;
/// обработчики модулей регистрируются при инициализации.
final jobQueueProvider = FutureProvider<JobQueueService>((ref) async {
  final database = await ref.watch(databaseProvider.future);
  final queue = JobQueueService(
    database: database,
    tempFileManager: ref.watch(tempFileManagerProvider),
  );
  registerImageJobHandlers(queue, ref.watch(imageEngineProvider));
  final secureCards = SecureCardsService(
    database: database,
    authService: ref.watch(authServiceProvider),
  );
  registerPdfJobHandlers(
    queue,
    ref.watch(pdfEngineProvider),
    secureCards: secureCards,
  );
  registerOcrJobHandlers(
    queue,
    ocrEngine: ref.watch(ocrEngineProvider),
    pdfEngine: ref.watch(pdfEngineProvider),
    imageEngine: ref.watch(imageEngineProvider),
  );
  await queue.recoverInterrupted();
  ref.onDispose(queue.dispose);
  return queue;
});

/// Текущая версия приложения (переопределяется в `main()` из package_info_plus).
final currentVersionProvider = Provider<AppVersion>((ref) => AppVersion.zero);

/// HTTP-клиент (используется только модулем обновлений по явной кнопке).
final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// Сервис обновлений по кнопке.
final updateServiceProvider = Provider<UpdateService>((ref) {
  final paths = ref.watch(appPathsProvider);
  return UpdateService(
    client: ref.watch(httpClientProvider),
    currentVersion: ref.watch(currentVersionProvider),
    manifestUrls: AppConfig.manifestUrls,
    mirrorTemplates: AppConfig.mirrorTemplates,
    downloadDir: Directory(
      '${paths.tempRoot.path}${Platform.pathSeparator}updates',
    ),
  );
});
