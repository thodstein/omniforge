import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../engines/archive/sevenzip_engine.dart';
import '../engines/base_engine.dart';
import '../engines/engine_registry.dart';
import '../engines/image/android_image_codec_engine.dart';
import '../engines/image/imagemagick_engine.dart';
import '../engines/media/ffmpeg_media_engine.dart';
import '../engines/ocr/android_ocr_engine.dart';
import '../engines/ocr/ocr_engine.dart';
import '../engines/ocr/windows_ocr_engine.dart';
import '../engines/office/djvu_engine.dart';
import '../engines/office/libreoffice_engine.dart';
import '../engines/office/office_models.dart';
import '../engines/office/pandoc_engine.dart';
import '../engines/pdf/android_pdf_engine.dart';
import '../engines/pdf/pdf_engine.dart';
import '../engines/pdf/windows_pdf_engine.dart';
import '../engines/sidecar/sidecar_paths.dart';
import '../engines/speech/whisper_engine.dart';
import '../features/convert/convert_jobs.dart';
import 'deps/dependency_installer.dart';
import '../features/image_tools/image_jobs.dart';
import '../features/image_tools/vectorize_jobs.dart';
import '../features/ocr/ocr_jobs.dart';
import '../features/pdf_tools/pdf_jobs.dart';
import '../features/pipelines/pipeline_jobs.dart';
import '../features/updates/update_service.dart';
import '../integration/lan_drop/lan_drop_service.dart';
import '../platform/android_content_provider.dart';
import '../platform/android_external_intents.dart';
import '../platform/android_foreground_service.dart';
import '../platform/windows_quick_capture.dart';
import '../platform/windows_shell.dart';
import 'app_config.dart';
import 'app_version.dart';
import 'jobs/job_queue.dart';
import 'process/temp_file_manager.dart';
import 'security/api_tls.dart';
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

/// Реестр адаптеров движков (платформенные OCR/медиа/архивы/офис/whisper).
final engineRegistryProvider = Provider<EngineRegistry>((ref) {
  final paths = ref.watch(sidecarPathsProvider);
  final ocr = ref.watch(ocrEngineProvider);
  final media = ref.watch(mediaEngineProvider);
  final archive = ref.watch(archiveEngineProvider);
  final pandoc = ref.watch(pandocEngineProvider);
  final djvu = ref.watch(djvuEngineProvider);
  final libreOffice = ref.watch(libreOfficeEngineProvider);
  final whisper = ref.watch(whisperEngineProvider);
  const replacedIds = <String>{
    'rapidocr',
    'ffmpeg',
    '7zip',
    'pandoc',
    'djvulibre',
    'whisper',
  };
  final adapters = <ProcessingEngineAdapter>[
    for (final adapter in EngineRegistry.defaultSidecarAdapters(paths))
      if (!replacedIds.contains(adapter.id)) adapter,
    ocr,
    media,
    archive,
    pandoc,
    djvu,
    libreOffice,
    whisper,
  ];
  final registry = EngineRegistry(paths: paths, adapters: adapters);
  ref.onDispose(registry.dispose);
  return registry;
});

/// Health-check всех движков (кэшируется; обновляется через invalidate).
final engineHealthProvider = FutureProvider<List<EngineHealth>>(
  (ref) => ref.watch(engineRegistryProvider).probeAll(),
);

/// Установщик компонентов из нашего репозитория (манифест и архивы).
final dependencyInstallerProvider = Provider<DependencyInstaller>((ref) {
  final paths = ref.watch(sidecarPathsProvider);
  return DependencyInstaller(
    enginesDir: paths.enginesDir,
    modelsDir: paths.modelsDir,
    client: ref.watch(httpClientProvider),
  );
});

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

/// LibreOffice headless (Windows x64) — офисные документы → PDF/офисные форматы.
final libreOfficeEngineProvider = Provider<DocumentConvertEngine>((ref) {
  final engine = LibreOfficeEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// Pandoc — лёгкая разметка и офисные тексты без TeX/PDF.
final pandocEngineProvider = Provider<DocumentConvertEngine>((ref) {
  final engine = PandocEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// DjVuLibre (`ddjvu`) — DjVu → PDF/TIFF.
final djvuEngineProvider = Provider<DocumentConvertEngine>((ref) {
  final engine = DjvuEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// FFmpeg/FFprobe — медиа-конвертация, обрезка, громкость, сжатие до веса.
final mediaEngineProvider = Provider<MediaEngine>((ref) {
  final engine = FfmpegMediaEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// 7-Zip CLI (`7z.exe` + `7z.dll`) — архивы ZIP/7Z/TAR/GZ/BZ2/XZ, чтение RAR/ZSTD,
/// AES-256 и тома.
final archiveEngineProvider = Provider<ArchiveEngine>((ref) {
  final engine = SevenZipEngine(paths: ref.watch(sidecarPathsProvider));
  ref.onDispose(engine.dispose);
  return engine;
});

/// whisper.cpp (`whisper-cli`) — офлайн-транскрибация в TXT/SRT/VTT/Markdown.
final whisperEngineProvider = Provider<WhisperEngine>((ref) {
  final engine = WhisperEngine(
    paths: ref.watch(sidecarPathsProvider),
    audioPreparer: buildWhisperAudioPreparer(ref.watch(mediaEngineProvider)),
  );
  ref.onDispose(engine.dispose);
  return engine;
});

/// Windows shell-интеграция: контекстное меню HKCU и системный трей.
final windowsShellProvider = Provider<WindowsShell>((ref) {
  final shell = WindowsShell();
  ref.onDispose(shell.dispose);
  return shell;
});

/// Android Foreground Service + Quick Settings Tile.
final androidForegroundServiceProvider = Provider<AndroidForegroundService>((
  ref,
) {
  final service = AndroidForegroundService();
  ref.onDispose(service.dispose);
  return service;
});

/// Android Custom Intents (RUN_PIPELINE/CONVERT/OCR) → события для Dart.
final androidExternalIntentsProvider = Provider<AndroidExternalIntents>((ref) {
  final intents = AndroidExternalIntents();
  ref.onDispose(intents.dispose);
  return intents;
});

/// Мост Android ContentProvider → Dart-обработчик запросов.
final androidContentProviderBridgeProvider =
    Provider<AndroidContentProviderBridge>((ref) {
      final bridge = AndroidContentProviderBridge();
      ref.onDispose(bridge.stop);
      return bridge;
    });

/// Instant LAN Drop: одноразовая локальная раздача файлов по QR/ссылке.
/// Использует тот же самоподписанный TLS-сертификат, что и локальный API,
/// когда в настройках включён HTTPS.
final lanDropServiceProvider = Provider<LanDropService>((ref) {
  final service = LanDropService(
    tlsContextLoader: () async {
      final database = await ref.read(databaseProvider.future);
      final enabled =
          (await database.getSetting(ApiTlsKeys.enabledSetting)) == 'true';
      if (!enabled) return null;
      final raw = await ref
          .read(keyStoreProvider)
          .read(ApiTlsKeys.certificateKey);
      final certificate = ApiTlsCertificate.fromStorageJson(raw);
      if (certificate == null) {
        throw const LanDropTlsUnavailableException(
          'HTTPS для LAN Drop включён, но сертификат не найден. '
          'Обновите сертификат в настройках HTTPS или отключите HTTPS.',
        );
      }
      if (certificate.isExpired) {
        throw const LanDropTlsUnavailableException(
          'HTTPS для LAN Drop включён, но срок действия сертификата истёк. '
          'Обновите сертификат в настройках HTTPS или отключите HTTPS.',
        );
      }
      return certificate.toServerContext();
    },
  );
  ref.onDispose(service.dispose);
  return service;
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
  final cpuExecutor = IsolatePool();
  ref.onDispose(cpuExecutor.dispose);
  final queue = JobQueueService(
    database: database,
    tempFileManager: ref.watch(tempFileManagerProvider),
    cpuExecutor: cpuExecutor,
  );
  registerImageJobHandlers(queue, ref.watch(imageEngineProvider));
  registerVectorizeJobHandlers(queue);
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
  registerStage5JobHandlers(
    queue,
    libreOffice: ref.watch(libreOfficeEngineProvider),
    pandoc: ref.watch(pandocEngineProvider),
    djvuLibre: ref.watch(djvuEngineProvider),
    mediaEngine: ref.watch(mediaEngineProvider),
    archiveEngine: ref.watch(archiveEngineProvider),
    whisperEngine: ref.watch(whisperEngineProvider),
    pdfEngine: ref.watch(pdfEngineProvider),
    imageEngine: ref.watch(imageEngineProvider),
  );
  registerPipelineJobHandlers(queue, pdfEngine: ref.watch(pdfEngineProvider));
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
