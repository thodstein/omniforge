# OmniForge — Архитектура (Этапы 1–2)

> Документ фиксирует архитектурные решения, стек, схему БД, контракты движков и пайплайнов, а также скрипты
> развёртывания. Источник требований — `SPEC.md`, `INTEGRATION_API.md`, `AGENT_PLAYBOOK.md`, `FETCH_SCRIPTS.md`.
> Статус этапов и доказательства проверок — в `PROGRESS.md`.

## 1. Цели и жёсткие ограничения

| Ограничение             | Решение                                                                                                                                                                                                  |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Строго без Python       | Только Dart/Flutter, Kotlin/JNI, C/C++, Rust (guard CLI), PowerShell/Bash (скрипты загрузки). Guard `no-python` валит любой Python-файл или вызов `python` в скриптах/коде.                              |
| 100% Offline-First      | В рантайме приложения нет внешних API, телеметрии и облачной синхронизации. Единственная сетевая операция — **явная** проверка обновлений по кнопке (и локальный LAN Drop/API по решению пользователя).  |
| Без заглушек            | Запрещены `TODO`, `FIXME`, `UnimplementedError`, пустые `catch`, моковые данные в критических путях. Проверяется `of-guard stubs`.                                                                       |
| Неразрушающая обработка | Исходники только читаются. Результаты — через `.omniforge/temp/<job>/` с SHA-256, валидацией и атомарным переносом (`rename` в пределах тома).                                                           |
| Чистый след             | Временный каталог задания удаляется в `finally`; при старте выполняется «холодная» зачистка `.omniforge/temp/`; аварийный хук — `AppLifecycleListener.onExitRequested` + `TempFileManager.sweepStale()`. |
| Целевые платформы       | Windows 10/11 x64 (Flutter Windows C++ Runner) и Android API 26+ (Kotlin + Flutter).                                                                                                                     |

## 2. Стек и структура репозитория

```text
OmniForge/
├── lib/
│   ├── main.dart                  # точка входа, ProviderScope, инициализация
│   ├── app.dart                   # MaterialApp, темы, локализация, оболочка
│   ├── core/
│   │   ├── app_config.dart        # версия, источники обновлений, зеркала
│   │   ├── app_version.dart       # semver + сравнение версий
│   │   ├── error/                 # доменные ошибки (EngineException, CancelledException, PathNotAllowedException)
│   │   ├── storage/               # Drift AppDatabase, миграции, репозитории, SecureStore
│   │   ├── process/               # ProcessRunner, CancellationToken, TempFileManager, FfmpegProgressParser
│   │   ├── security/              # AuthService (биометрия/PIN), PathGuard (allowlist)
│   │   ├── theme/                 # MD3 дизайн-токены, светлая/тёмная темы
│   │   └── l10n/                  # русские строки + архитектурная поддержка локализации
│   ├── engines/                   # ProcessingEngineAdapter и реализации
│   │   ├── base_engine.dart       # ProcessingEngineAdapter, EngineHealth, EngineCapability
│   │   ├── engine_registry.dart   # обнаружение движков, health-check
│   │   ├── pdf/ ocr/ image/ media/ archive/ office/        # адаптеры (этапы 2–5)
│   ├── integration/               # локальный REST/WS API (shelf), CLI-мост, hot folders (этап 7)
│   ├── features/                  # фичи по Clean Architecture: data/domain/presentation
│   │   ├── shell/                 # адаптивный каркас (NavigationRail ↔ NavigationBar)
│   │   ├── dashboard/             # рабочая область, drag-and-drop, очередь
│   │   ├── jobs/                  # история задач
│   │   ├── settings/              # настройки, движки, обновления, безопасность
│   │   └── updates/               # явное обновление по кнопке (манифест, зеркала, SHA-256)
│   └── platform/                  # MethodChannel/FFI-мосты (Android updater, биометрия, tray)
├── android/ windows/              # нативные раннеры Flutter
├── engines/ models/               # портативные движки и ONNX/GGML-модели (git-ignored, fetch-скрипты)
├── donors/                        # 9 репозиториев-доноров (git-ignored)
├── scripts/                       # fetch_engines.ps1, fetch_android_models.sh, fetch_donors.ps1/.sh, of-guard.mjs, keep-awake.ps1
├── tools/of-guard/                # Rust CLI проверок репозитория
├── test/                          # unit/widget/integration тесты, fixtures/
├── .opencode/                     # агенты, команды, плагины, навыки OpenCode
├── .github/workflows/build.yml    # кнопка Run workflow → сборка → Releases + манифест обновлений
└── docs/                          # спецификации, память, обзоры
```

## 3. Production-пакеты `pubspec.yaml` (зафиксированные версии)

Версии проверены через pub.dev на 2026-12-26 и разрешаются `flutter pub get` без конфликтов (Flutter 3.50.3 / Dart
3.14.3):

| Пакет                                       | Версия                    | Назначение                                                                                                   |
| ------------------------------------------- | ------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `flutter_riverpod`                          | `3.5.0`                   | Управление состоянием (Notifier/AsyncNotifier), DI провайдеров                                               |
| `drift`                                     | `2.36.0`                  | ORM SQLite, миграции, FTS5 (этап 4)                                                                          |
| `sqlite3`                                   | `3.9.4`                   | Нативная библиотека SQLite/SQLCipher через build hooks (`source: sqlcipher`)                                 |
| `path_provider` / `path`                    | `2.1.7` / `1.9.1`         | Каталоги данных/кэша/временных файлов, пути                                                                  |
| `crypto`                                    | `3.0.8`                   | SHA-256, HMAC (целостность, метаданные)                                                                      |
| `http`                                      | `1.7.0`                   | Явная проверка обновлений (манифест + загрузка с зеркал)                                                     |
| `shelf`, `shelf_router`, `shelf_web_socket` | `1.4.3`, `1.1.5`, `3.0.0` | Локальный REST/WS API (этап 7), LAN Drop                                                                     |
| `desktop_drop`                              | `0.8.4`                   | Drag-and-Drop файлов/каталогов (Windows); 0.8.x требуется `file_picker 13.x`                                 |
| `file_picker`                               | `13.6.3`                  | Выбор файлов/каталогов, сохранение результатов                                                               |
| `url_launcher`                              | `6.3.3`                   | Открытие скачанного обновления, ссылок на релиз                                                              |
| `package_info_plus`                         | `10.2.2`                  | Версия/номер сборки из раннера                                                                               |
| `window_manager`                            | `0.7.2`                   | Минимальный размер окна, заголовок, закрытие в трей (Windows)                                                |
| `tray_manager`                              | `0.9.2`                   | Системный трей (этап 6)                                                                                      |
| `shared_preferences`                        | `2.5.6`                   | Быстрые UI-настройки (не секреты)                                                                            |
| `flutter_secure_storage`                    | `11.2.0`                  | Токены, PIN-хеш, ключи (Keychain/Keystore/DPAPI-совместимое хранилище)                                       |
| `local_auth`                                | `3.0.4`                   | BiometricPrompt на Android; на Windows — платформенный канал Windows Hello (этап 1, честный fallback на PIN) |
| `uuid`                                      | `4.7.0`                   | Идентификаторы заданий и пайплайнов                                                                          |
| `intl`                                      | `0.20.3`                  | Форматирование дат/чисел ru-RU                                                                               |
| `xml`                                       | `7.4.0`                   | Разбор XML (EPUB/FB2/XML-конвертер, этапы 4–5)                                                               |

Dev-зависимости: `flutter_test`, `flutter_lints 6.0.0`, `drift_dev 2.36.0`, `build_runner 2.17.2`, `integration_test`.
**Этап 2 не добавил ни одного pub-пакета:** обработка изображений на Windows — ImageMagick CLI, на Android — нативные
кодеки Kotlin (`android.graphics.Bitmap`/`BitmapFactory`/`ImageDecoder`, AndroidX ExifInterface), EXIF-редактор JPEG —
чистый Dart. Android Gradle-зависимости этапа 2: `androidx.camera:camera-{core,camera2,lifecycle,view}:1.6.2`,
`androidx.exifinterface:exifinterface:1.4.2`, тестовая `junit:junit:4.13.2`.
Пакеты этапов 3–7 (ffi, image, pdf, zxing2, onnxruntime, shelf и т.п.) добавляются только вместе с реальной
реализацией соответствующего этапа, чтобы не тащить неиспользуемые зависимости.

## 4. Схема БД Drift (`lib/core/storage/app_database.dart`)

SQLite + SQLCipher (ключ генерируется CSPRNG и хранится в `flutter_secure_storage`; при недоступности шифрованного
провайдера БД не открывается в продакшене — только явный dev-режим). `schemaVersion = 1`.

| Таблица                | Колонки                                                                                                                                                                                                                                                                                                                                                                | Назначение                                                                                   |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `app_settings`         | `key TEXT PK`, `value TEXT`, `updated_at INT`                                                                                                                                                                                                                                                                                                                          | Настройки UI/поведения (тема, режим очистки, язык, каталоги экспорта)                        |
| `pipelines`            | `id TEXT PK`, `name TEXT`, `description TEXT`, `version INT`, `graph_json TEXT`, `is_favorite BOOL`, `created_at INT`, `updated_at INT`                                                                                                                                                                                                                                | Пользовательские пайплайны (граф узлов/рёбер JSON)                                           |
| `compression_profiles` | `id TEXT PK`, `name TEXT`, `kind TEXT` (pdf/image/video/audio), `params_json TEXT`, `is_builtin BOOL`, `created_at INT`                                                                                                                                                                                                                                                | Профили сжатия (Screen/Office/Print, «до X МБ», видео 2-pass)                                |
| `jobs`                 | `id TEXT PK`, `kind TEXT`, `pipeline_id TEXT NULL`, `status TEXT` (queued/running/paused/done/failed/cancelled), `priority INT`, `progress REAL`, `stage TEXT NULL`, `input_json TEXT`, `output_json TEXT NULL`, `error TEXT NULL`, `created_at INT`, `started_at INT NULL`, `finished_at INT NULL`, `duration_ms INT NULL`, `bytes_in INT NULL`, `bytes_out INT NULL` | Очередь и журнал задач                                                                       |
| `job_logs`             | `id INTEGER PK AUTOINCREMENT`, `job_id TEXT REFERENCES jobs(id) ON DELETE CASCADE`, `level TEXT`, `message TEXT`, `created_at INT`                                                                                                                                                                                                                                     | Структурированные логи задач (ротация — 5×10 МБ в файлах + БД)                               |
| `file_hash_cache`      | `path TEXT PK`, `size INT`, `mtime_ms INT`, `sha256 TEXT`, `phash TEXT NULL`, `updated_at INT`                                                                                                                                                                                                                                                                         | LRU-кэш SHA-256 (и dHash на этапе 4), инвалидация по size/mtime                              |
| `watch_folders`        | `id TEXT PK`, `source_dir TEXT`, `extension_filter TEXT`, `pipeline_id TEXT REFERENCES pipelines(id)`, `dest_dir TEXT`, `settle_ms INT DEFAULT 1500`, `enabled BOOL`, `last_event_at INT NULL`                                                                                                                                                                         | Правила горячих папок (этап 6–7)                                                             |
| `secure_cards`         | `id TEXT PK`, `title TEXT`, `kind TEXT`, `fields_enc BLOB`, `created_at INT`, `updated_at INT`                                                                                                                                                                                                                                                                         | Карточки реквизитов (шифруются AES-GCM ключом из secure storage; доступ после биометрии/PIN) |
| `audit_log`            | `id INTEGER PK AUTOINCREMENT`, `ts INT`, `interface TEXT` (REST/CLI/INTENT/UI), `client TEXT`, `operation TEXT`, `paths TEXT`, `status TEXT`                                                                                                                                                                                                                           | Локальный аудит внешних вызовов (интеграционный слой)                                        |

Индексы: `jobs(status, priority)`, `jobs(created_at)`, `job_logs(job_id)`, `watch_folders(enabled)`.

## 5. Абстрактные интерфейсы движков и пайплайнов

```dart
/// Унифицированный контракт низкоуровневого движка (Windows sidecar / Android native).
abstract interface class ProcessingEngineAdapter {
  String get id;                 // 'mupdf', 'qpdf', 'ffmpeg', 'ocr', ...
  String get displayName;
  EngineKind get kind;           // pdf, ocr, image, media, archive, office, speech, qr, signature
  Future<EngineHealth> probe();  // доступность бинарника/библиотеки, версия, ускорение
  Future<EngineResult> execute(EngineRequest request, {required CancellationToken cancel, void Function(EngineProgress)? onProgress});
  Future<void> dispose();
}

abstract interface class TaskPipeline {
  String get id;
  String get name;
  PipelineGraph get graph;
  Future<PipelineRunResult> run(PipelineContext context, {required CancellationToken cancel, void Function(PipelineProgress)? onProgress});
}
```

- `EngineRequest` — типизированный запрос (`operation`, `inputs`, `outputs`, `options`), сериализуемый в JSON для
  sidecar-протокола; `EngineResult` — `outputs`, `metrics`, `metadata` (`Map<String,Object?>`), `exitCode`.
- `ProcessRunner` (Windows sidecar): неблокирующее чтение stdout/stderr, парсинг прогресса (`FfmpegProgressParser`,
  regex-проценты), `CancellationToken` → `taskkill /F /T /PID` (Windows) / `Process.kill(SIGKILL)` (POSIX), таймауты,
  гарантированное закрытие потоков и освобождение дескрипторов.
- `EngineRegistry` — реестр адаптеров, health-check при старте и по запросу; UI показывает статус движков в
  «Настройки → Движки».
- `TempFileManager` — создаёт `.omniforge/temp/<jobId>/`, выдаёт пути `input/`, `work/`, `output/`, выполняет
  атомарный `commit` (SHA-256 → rename) и `sweepStale()` при запуске; в `finally` задания — `wipe()`.

## 6. Скрипты развёртывания

- `scripts/fetch_engines.ps1` — Windows x64: 7-Zip CLI, MuPDF (`mutool.exe`), QPDF, FFmpeg/FFprobe, ImageMagick,
  Pandoc, DjVuLibre, RapidOCR-json (+ONNX Runtime), whisper.cpp CLI, ONNX-модели PP-OCRv4 и GGML-модель Whisper.
  Скачивание с ретраями и резервными зеркалами (в т.ч. `hf-mirror.com`), проверка SHA-256 по `scripts/engines.lock.json`,
  режимы `-Force`, `-UpdateLock`, `-SkipSmokeTest`, `-Proxy`, `-WhisperModel`.
- `scripts/fetch_android_models.sh` — копирует/загружает ONNX-модели в `android/app/src/main/assets/models/`,
  формирует `manifest.json` и `models.sha256`; опции `--reuse-local`, `--update-lock`, `--force`, `--with-opencv`,
  `--with-whisper`.
- `scripts/fetch_donors.ps1` / `.sh` — shallow-clone 9 проектов-доноров в `donors/` (каталог в `.gitignore`).
- Актуальные источники и версии движков фиксируются в `scripts/engines.lock.json` (см. `FETCH_SCRIPTS.md` и
  примечания в `docs/AGENTS-MEMORY.md`).

## 7. Обновления по явной кнопке (во всех версиях приложения)

- **Только по кнопке** «Настройки → Обновления → Проверить обновления». Никаких фоновых проверок.
- Манифест `omniforge_update.json` публикуется в GitHub Release (`auto-latest` — rolling prerelease для `main` и ручного
  запуска; `vX.Y.Z` — стабильный релиз по тегу), в ветку `updates` (raw + jsDelivr) и в `SHA256SUMS.txt`.
- Клиент (`lib/features/updates/`) опрашивает источники манифеста **параллельно** (raw.githack → raw.githubusercontent →
  jsDelivr → GitHub Releases `auto-latest` → `latest`), выбирает самый свежий валидный; загрузка идёт по цепочке
  «основной URL → зеркала из манифеста (CDN-ветка `dist`: raw.githack, raw.githubusercontent, jsDelivr для файлов
  ≤ 19 МиБ; части APK по 18 МиБ) → gh-прокси (`gh-proxy.com`, `ghproxy.net`, `gh-proxy.org`, `ghfile.geekertao.top`)»,
  с проверкой размера и SHA-256 (каждой части и итогового файла).
- Платформы: **Windows** — сохранение проверенного ZIP в «Загрузки», открытие в Проводнике (portable-обновление поверх
  файлов); **Android** — APK → MethodChannel `com.thodstein.omniforge/updater` (`FileProvider` + системный установщик),
  fallback — ссылка на скачивание; подпись APK стабильным ключом из секретов репозитория.
- Переопределение источников: `--dart-define=OMNIFORGE_UPDATE_MANIFEST_URLS=...` и
  `--dart-define=OMNIFORGE_UPDATE_MIRROR_TEMPLATES=...`, переменная репозитория `UPDATE_MIRROR_TEMPLATES`.

## 8. Безопасность и приватность

- Секреты (PIN-хеш PBKDF2-HMAC-SHA256 ≥ 210k итераций, соль, ключ БД, токены LAN API) — только в
  `flutter_secure_storage`; в коде и логах секретов нет (guard `secrets`).
- `PathGuard` каноникализирует пути и проверяет allowlist каталогов (защита от `../` и выхода за пределы разрешённых
  директорий) для API/CLI/интеграций.
- Временные файлы — в `.omniforge/temp/`; после `wipe()` выполняется перезапись нулями перед удалением (best-effort на
  SSD) и удаление каталога.
- В production-коде запрещён `print()` — используется `AppLogger` (структурированный, без содержимого документов).

## 9. Этап 2 — Изображения, мобильный сканер и предобработка

### 9.1. Контракт `ImageEngine` и платформенные реализации

`lib/engines/image/image_engine.dart` расширяет `ProcessingEngineAdapter` типизированным контрактом обработки
изображений: `identify`, `convert`, `resize`, `crop`, `rotate`, `stripMetadata`, `updateMetadata`, `deskew`,
`binarize`, `compressToSize`, `stitch`, `contactSheet`, а также `supportedInputExtensions`, `outputFormats`,
`compressFormats`, `canEncode`. Все операции пишут только в `target` (исходник не изменяется).

- **Windows — `ImageMagickEngine`** (`imagemagick_engine.dart`): портативный `magick.exe` 7.1.2-39 (314 форматов в
  `magick -list format`; чтение HEIC/RAW/PSD/SVG и др., запись JPG/PNG/WebP/AVIF/TIFF/BMP/GIF/JXL и др.).
  Ресайз — `-filter Lanczos -resize` (Fit `WxH>`, Fill `WxH^` + `-extent`, Pad `-extent WxH`, масштаб `%`);
  кроп — `+repage`; EXIF-теги читаются `identify -format %[EXIF:*]`, но текстовые теги IFD0 дополнительно
  перечитываются собственным Dart-парсером JPEG (ImageMagick в Windows искажает UTF-8 байты 0x80–0x9F в `%[EXIF:*]`).
  `-strip`/`+profile '*'` удаляет EXIF/IPTC/XMP/ICC. Сжатие до веса: бинарный поиск качества с проверкой фактического
  размера файла (JPEG 4:2:0/4:4:4, WebP method=6, PNG compression-level=9, AVIF), при недостижимости на `minQuality`
  пропорциональное уменьшение габаритов (до 8 раундов, минимум 32 px, Lanczos); временные файлы имеют правильное
  расширение формата и зачищаются в `finally`.
- **Android — `AndroidImageCodecEngine`** (`android_image_codec_engine.dart` + Kotlin `NativeImageProcessor.kt`):
  MethodChannel `com.thodstein.omniforge/image_tools` (`ping`, `identity`, `convert`, `resize`, `crop`, `rotate`,
  `stripMetadata`, `deskew`, `binarize`, `compressToSize`, `stitch`, `contactSheet`, `cancel`). Декодирование
  `BitmapFactory` с учётом EXIF-ориентации и downscale до 4096 px; кодирование JPEG/PNG/WebP (`WEBP_LOSSY` на API 30+);
  сжатие до лимита — бинарный поиск качества по байтам `Bitmap.compress` + масштабирование; `deskew` — проекционный
  профиль в диапазоне ±10° (шаг 1°, уточнение 0.25°); `binarize` — адаптивный локальный порог (скользящее среднее);
  `magic color`/ч-б фильтры сканера — гистограммная растяжка каналов + насыщенность / локальный порог. Отмена —
  флаг по токену запроса (`cancel`), результаты возвращаются в главный поток; лимит результата 80 Мп. Вне Android
  движок недоступен и вызовы отклоняет `EngineException`. На Android `ImageEngine` выбирается по `Platform.isAndroid`,
  на десктопе — ImageMagick.

### 9.2. Очередь заданий и обработчики изображений

- `lib/core/jobs/job_queue.dart` — `JobQueueService`: пул воркеров `max(1, numberOfProcessors - 1)`, приоритеты
  High(0)/Normal(100)/Low(200), глобальная пауза/возобновление, отмена ожидающих (сразу) и выполняющихся (через
  `CancellationToken`), изоляция сбоев, прогресс с троттлингом 150 мс, логи в Drift (`job_logs`), восстановление
  прерванных заданий прошлой сессии (`recoverInterrupted` → `failInterruptedJobs`), сводная статистика `jobSummary`.
  Временный каталог задания затирается **до** записи терминального статуса (`done`/`failed`/`cancelled`), поэтому
  терминальный статус в БД гарантирует отсутствие следов в `.omniforge/temp/`.
- `lib/core/io/output_planner.dart` — планирование пути результата: рядом с исходником с суффиксом либо в `outputDir`;
  существующие файлы не перезаписываются (`_2`, `_3`, …), путь никогда не совпадает с исходником.
- `lib/features/image_tools/image_jobs.dart` — обработчики `image.convert`, `image.toSize`, `image.resize` (режимы
  fit/fill/pad и процент), `image.crop`, `image.rotate`, `image.stripMetadata`, `image.updateMetadata`, `image.identify`,
  `image.deskew`, `image.binarize`, `image.preprocess` (deskew → binarize), `image.stitch`, `image.contactSheet`.
  Каждый обработчик валидирует параметры, пишет в `workspace.outputDir`, затем коммитит результат через
  `TempFileManager.commitFile` с SHA-256 и атомарным переносом.

### 9.3. Метаданные EXIF/GPS (чтение, редактирование, удаление, экспорт)

- `lib/core/image/jpeg_exif_editor.dart` — чистый Dart-редактор JPEG EXIF без перекодирования изображения:
  разбирает сегменты JPEG до SOS, читает TIFF/IFD0 (little/big-endian), изменяет/удаляет ASCII-теги `ImageDescription`,
  `Artist`, `Copyright`, `Software`, `DateTime`, создаёт/обновляет/удаляет GPS-блок (широта/долгота в рациональных
  DMS, refs N/S/E/W, версия GPS 2.3). Новый IFD0 и GPS IFD дописываются в конец TIFF-блока, заголовок обновляется;
  старые значения изменённых тегов, старый GPS IFD/данные и старый IFD0 затираются нулями. Устаревшие XMP-сегменты
  (APP1 XMP/XMP extension) и Photoshop APP13 удаляются, чтобы не оставалось старых копий метаданных. Сжатые данные
  изображения (от SOS до EOF) копируются потоково без изменений; лимит APP1 — 64 КБ. Поддерживается только JPEG.
- `ImageMagickEngine.identify` объединяет вывод ImageMagick с `JpegExifEditor.readTextTags` (корректный UTF-8 для
  кириллицы в EXIF).
- UI (`ImageToolsScreen` → диалог метаданных): просмотр тегов, предупреждение GPS, экспорт JSON (`*_metadata.json`
  рядом с файлом/в `outputDir`), редактирование EXIF (форма с полями и координатами, удаление GPS), полное удаление
  метаданных (`image.stripMetadata`). Для не-JPEG редактирование скрыто.

### 9.4. Мобильный сканер документов (Android)

- Flutter: `lib/features/scanner/scanner_bridge.dart` (MethodChannel `com.thodstein.omniforge/scanner`, EventChannel
  `com.thodstein.omniforge/scanner_events`, PlatformView `omniforge/scanner_view`) и `scanner_screen.dart` (экран с
  CameraX-превью, чипы фильтров Original/Magic Color/Ч-Б, разворот книги, автоспуск, ручной захват, лента страниц с
  удалением, сборка PDF; на не-Android платформах — экран-объяснение). Разрешение `CAMERA` запрашивается нативно,
  при отказе доступны повторный запрос и переход в настройки; при возврате из настроек разрешение перепроверяется.
- Kotlin (`android/app/src/main/kotlin/com/thodstein/omniforge/scanner/`):
  - `ScannerController.kt` — каналы, разрешение, аккумуляция событий, сборка PDF (Android `PdfDocument`, A4 595×842 pt,
    поля 24 pt, по странице на кадр, JPEG-страницы из `cache/scanner/pages` с проверкой канонического пути); экспорт
    в `getExternalFilesDir(DOCUMENTS)/scans/scan_<timestamp>.pdf`.
  - `ScannerPreviewView.kt` — CameraX 1.6.2 (`Preview` + `ImageAnalysis` STRATEGY_KEEP_ONLY_LATEST + `ImageCapture`,
    соотношение 4:3, `PreviewView.FIT_CENTER`), захват в `cache/scanner/raw`, декодирование с EXIF-ориентацией
    (до 4096 px), автоспуск при стабильности четырёхугольника ≥700 мс (толерантность 3.5% кадра, площадь ≥12%,
    пауза ≥2.5 с), `ImageCapture` JPEG → ректификация → фильтр → `cache/scanner/pages/page_*.jpg`.
  - `DocumentEdgeDetector.kt` — порог Оцу, связная компонента (bright/dark), выпуклая оболочка границы, упрощение
    Виcвалингейма до 4 углов, проверка выпуклости/площади и поддержки градиентом Собеля (|Gx|+|Gy| ≥ 28); координаты
    нормализованы. Покрыт JVM-юнит-тестами `DocumentEdgeDetectorTest.kt`.
  - `ScanProcessor.kt` — перспективная коррекция `Matrix.setPolyToPoly(quad→rect)` с ограничением 2200 px, разделение
    разворота книги по центру, обрезка однотонных полей (до 35% с каждой стороны, фон по углам), фильтры:
    Original; Magic Color (растяжка каналов по 1%/99% перцентилям + S-кривая + насыщенность 1.18); Ч/Б (адаптивный
    локальный порог по скользящему среднему, окно `2*radius+1`, radius = clamp(min(w,h)/30, 7..60)).
  - `ScanOverlayView.kt` — затемнение вне четырёхугольника (even-odd path), зелёный контур с маркерами углов,
    пунктирные уголки-подсказки при поиске границ; учитывает `rotationDegrees` и FIT_CENTER-геометрию превью.

### 9.5. Ограничения и осознанные решения этапа 2

- Редактирование EXIF поддерживается только для JPEG (формат APP1); PNG/WebP редактирование не заявлено, полное
  удаление метаданных работает для всех форматов, которые читает/перекодирует движок.
- Android кодирует JPEG/PNG/WebP (аппаратные кодеки платформы); HEIC/BMP/GIF/WebP декодируются, но при
  конвертации/очистке сохраняются в один из кодируемых форматов (`canEncode`/fallback на PNG).
- ImageMagick не используется для чтения PDF (нужен Ghostscript); PDF — зона `mutool`/`qpdf` этапа 3.
- Runtime-проверка камеры на физическом Android-устройстве/эмуляторе не выполнялась в этом окружении (см.
  `PROGRESS.md`, статус `BLOCKED`); логика детектора покрыта JVM-тестами, сборка APK и Kotlin-компиляция — CI/локально.
