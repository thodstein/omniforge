# OmniForge — Архитектура (Этапы 1–3)

> Документ фиксирует архитектурные решения, стек, схему БД, контракты движков и пайплайнов, а также скрипты
> развёртывания. Источник требований — `SPEC.md`, `INTEGRATION_API.md`, `AGENT_PLAYBOOK.md`, `FETCH_SCRIPTS.md`.
> Статус этапов и доказательства проверок — в `PROGRESS.md`.

## 1. Цели и жёсткие ограничения

| Ограничение                | Решение                                                                                                                                                                                                                                                                                                                                                                                                                              |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Python — только в сервисах | По разрешению пользователя (2027-01-02) Python допускается в `tools/` (обновление донорского контента и генераторы) и `assets/python/` (необязательные локальные сайдкары: векторная печать, SLANet, SVG-векторизация). Рантайм — Dart/Flutter, Kotlin/JNI, C/C++, Rust; произвольный Python в `lib/`, `android/`, `windows/`, `scripts/` и CI запрещён. Guard `no-python` пропускает только разрешённые пути и явные ссылки на них. |
| 100% Offline-First         | В рантайме приложения нет внешних API, телеметрии и облачной синхронизации. Единственная сетевая операция — **явная** проверка обновлений по кнопке (и локальный LAN Drop/API по решению пользователя).                                                                                                                                                                                                                              |
| Без заглушек               | Запрещены `TODO`, `FIXME`, `UnimplementedError`, пустые `catch`, моковые данные в критических путях. Проверяется `of-guard stubs`.                                                                                                                                                                                                                                                                                                   |
| Неразрушающая обработка    | Исходники только читаются. Результаты — через `.omniforge/temp/<job>/` с SHA-256, валидацией и атомарным переносом (`rename` в пределах тома).                                                                                                                                                                                                                                                                                       |
| Чистый след                | Временный каталог задания удаляется в `finally`; при старте выполняется «холодная» зачистка `.omniforge/temp/`; аварийный хук — `AppLifecycleListener.onExitRequested` + `TempFileManager.sweepStale()`.                                                                                                                                                                                                                             |
| Целевые платформы          | Windows 10/11 x64 (Flutter Windows C++ Runner) и Android API 26+ (Kotlin + Flutter).                                                                                                                                                                                                                                                                                                                                                 |

## 2. Стек и структура репозитория

```text
OmniForge/
├── lib/
│   ├── main.dart                  # точка входа, ProviderScope, инициализация
│   ├── app.dart                   # MaterialApp, темы, локализация, оболочка
│   ├── core/
│   │   ├── app_config.dart        # версия, источники обновлений и компонентов, зеркала
│   │   ├── app_version.dart       # semver + сравнение версий
│   │   ├── deps/                  # каталог компонентов, манифест и установщик из нашего репозитория
│   │   ├── content/               # контент доноров: подборки, советы, пресеты File Converter, каталог форматов
│   │   ├── widgets/               # общие компоненты дизайн-системы (WorkspaceHeader, SurfacePanel и др.)
│   │   ├── error/                 # доменные ошибки (EngineException, CancelledException, PathNotAllowedException)
│   │   ├── storage/               # Drift AppDatabase, миграции, репозитории, SecureStore
│   │   ├── process/               # ProcessRunner, CancellationToken, TempFileManager, FfmpegProgressParser
│   │   ├── security/              # AuthService (биометрия/PIN), PathGuard (allowlist)
│   │   ├── theme/                 # OmniTokens/AppTheme: светлая/тёмная темы, Montserrat/Roboto
│   │   └── l10n/                  # русские/английские строки, синхронные ключи
│   ├── engines/                   # ProcessingEngineAdapter и реализации
│   │   ├── base_engine.dart       # ProcessingEngineAdapter, EngineHealth, EngineCapability
│   │   ├── engine_registry.dart   # обнаружение движков, health-check
│   │   ├── pdf/ ocr/ image/ media/ archive/ office/        # адаптеры (этапы 2–5)
│   ├── integration/               # локальный REST/WS API (shelf), CLI-мост, hot folders (этап 7)
│   ├── features/                  # фичи по Clean Architecture: data/domain/presentation
│   │   ├── shell/                 # адаптивный каркас (NavigationRail ↔ NavigationBar)
│   │   ├── dashboard/             # рабочая область, drag-and-drop, очередь
│   │   ├── jobs/                  # история задач
│   │   ├── settings/              # настройки, компоненты, обновления, безопасность
│   │   ├── utilities/             # офлайн-утилиты: контрольные суммы, QR, текстовые инструменты
│   │   └── updates/               # явное обновление по кнопке (манифест, зеркала, SHA-256)
│   └── platform/                  # MethodChannel/FFI-мосты (Android updater, биометрия, tray)
├── android/ windows/              # нативные раннеры Flutter
├── engines/ models/               # портативные движки и ONNX/GGML-модели (git-ignored, fetch-скрипты)
├── donors/                        # 9 репозиториев-доноров (git-ignored)
├── assets/                        # donor/fileconverter/*.xml, fonts/Montserrat*, фонты DONORS.md
├── scripts/                       # fetch_engines.ps1, install_libreoffice.ps1, pack_dependencies.ps1, fetch_android_models.sh, fetch_donors.ps1/.sh, of-guard.mjs, keep-awake.ps1
├── tools/of-guard/                # Rust CLI проверок репозитория
├── test/                          # unit/widget/integration тесты, fixtures/
├── .opencode/                     # агенты, команды, плагины, навыки OpenCode
├── .github/workflows/build.yml    # кнопка Run workflow → сборка → Releases + манифест обновлений
├── .github/workflows/publish-deps.yml # workflow_dispatch → Release deps-latest + ветка deps
└── docs/                          # спецификации, память, обзоры
```

## 3. Production-пакеты `pubspec.yaml` (зафиксированные версии)

Версии проверены через pub.dev на 2026-12-26 и разрешаются `flutter pub get` без конфликтов (Flutter 3.50.3 / Dart
3.14.3):

Фактический набор `pubspec.yaml` (Flutter 3.50.3 / Dart 3.14.3; этапы 0–7):

| Пакет                                    | Версия                       | Назначение                                                                          |
| ---------------------------------------- | ---------------------------- | ----------------------------------------------------------------------------------- |
| `material_ui`                            | `^1.1.0`                     | Material 3 UI, совместимый с Flutter 3.50+ (вместо `package:flutter/material.dart`) |
| `flutter_riverpod`                       | `^3.5.0`                     | Управление состоянием (Notifier/AsyncNotifier), DI провайдеров                      |
| `drift` / `sqlite3`                      | `^2.36.0` / `^3.9.4`         | ORM SQLite, миграции, FTS5; SQLCipher через build hooks (`source: sqlcipher`)       |
| `path_provider` / `path`                 | `^2.1.7` / `^1.9.1`          | Каталоги данных/логов/временных файлов, пути                                        |
| `crypto`                                 | `^3.0.8`                     | SHA-256, HMAC (целостность, метаданные, обновления)                                 |
| `flutter_secure_storage`                 | `^11.2.0`                    | Токены, PIN-хеш, ключи (Keychain/Keystore/DPAPI-совместимое хранилище)              |
| `http`                                   | `^1.7.0`                     | Только явная проверка обновлений по кнопке                                          |
| `shared_preferences`                     | `^2.5.6`                     | Быстрые UI-настройки (не секреты)                                                   |
| `local_auth`                             | `^3.0.4`                     | BiometricPrompt на Android; на Windows — платформенный канал с fallback на PIN      |
| `pdf` / `image`                          | `^3.14.0` / `^4.14.0`        | PDF-запись Searchable PDF/отчётов/книг; декодирование изображений/EXIF/dHash        |
| `zxing2`                                 | `^0.2.4`                     | QR-генерация/распознавание (без сети)                                               |
| `basic_utils`, `asn1lib`, `cryptography` | `^5.8.2`, `^1.6.9`, `^2.9.0` | X.509/CMS/ЭП, ASN.1/BER, криптография (RSA/EC/ГОСТ только разбор)                   |
| `archive` / `xml`                        | `^4.8.0` / `^7.4.0`          | ZIP/7Z/EPUB/DOCX/XLSX-контейнеры; безопасный разбор XML                             |
| `desktop_drop`                           | `0.8.4`                      | Drag-and-Drop файлов/каталогов (Windows); 0.8.x требуется `file_picker 13.x`        |
| `file_picker`                            | `^13.6.3`                    | Выбор файлов/каталогов, сохранение профиля                                          |
| `package_info_plus`                      | `^10.2.2`                    | Версия/номер сборки из раннера                                                      |
| `url_launcher`                           | `^6.3.3`                     | Открытие скачанного обновления, ссылок на релиз                                     |
| `uuid` / `intl`                          | `^4.7.0` / `^0.20.3`         | Идентификаторы; форматирование дат/чисел ru-RU                                      |

Dev-зависимости: `flutter_test`, `flutter_lints ^6.0.0`, `drift_dev ^2.36.0`, `build_runner ^2.17.2`.
**Чего нет осознанно:** `shelf`/`shelf_router`/`shelf_web_socket` (локальный REST/WS и LAN Drop — на `dart:io`
`HttpServer`/`WebSocketTransformer`), `window_manager`/`tray_manager` (сворачивание в трей и контекстное меню —
нативный C++ в `windows/runner/shell_integration.*`), `integration_test` (проверки — unit/widget + ручной/эмуляторный
smoke). Android Gradle-зависимости: CameraX 1.6.2, ExifInterface 1.4.2, PDFBox-Android 2.0.27.0,
`onnxruntime-android:1.32.0`, AppCompat 1.7.1, AndroidX Core 1.20.0; тестовая JUnit 4.13.2.

## 4. Схема БД Drift (`lib/core/storage/app_database.dart`)

SQLite + SQLCipher (ключ генерируется CSPRNG и хранится в `flutter_secure_storage`; при недоступности шифрованного
провайдера БД не открывается в продакшене — только явный dev-режим). `schemaVersion = 2` (v1→v2: таблицы OCR и
внешний FTS5-индекс; миграция проверена на зашифрованном файле в `test/core/database_test.dart`).

| Таблица                | Колонки                                                                                                                                                                                                                                                                                                                                                                | Назначение                                                                                      |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| `settings_entries`     | `key TEXT PK`, `value TEXT`, `updated_at INT`                                                                                                                                                                                                                                                                                                                          | Настройки UI/интеграций (`ui.themeMode`, `api.*`, `integration.*`, `security.*`)                |
| `pipelines`            | `id TEXT PK`, `name TEXT`, `description TEXT`, `version INT`, `graph_json TEXT`, `is_favorite BOOL`, `created_at INT`, `updated_at INT`                                                                                                                                                                                                                                | Пользовательские пайплайны (граф узлов/рёбер JSON)                                              |
| `compression_profiles` | `id TEXT PK`, `name TEXT`, `kind TEXT` (pdf/image/video/audio), `params_json TEXT`, `is_builtin BOOL`, `created_at INT`                                                                                                                                                                                                                                                | Профили сжатия (Screen/Office/Print, «до X МБ», видео 2-pass)                                   |
| `jobs`                 | `id TEXT PK`, `kind TEXT`, `pipeline_id TEXT NULL`, `status TEXT` (queued/running/paused/done/failed/cancelled), `priority INT`, `progress REAL`, `stage TEXT NULL`, `input_json TEXT`, `output_json TEXT NULL`, `error TEXT NULL`, `created_at INT`, `started_at INT NULL`, `finished_at INT NULL`, `duration_ms INT NULL`, `bytes_in INT NULL`, `bytes_out INT NULL` | Очередь и журнал задач                                                                          |
| `job_logs`             | `id INTEGER PK AUTOINCREMENT`, `job_id TEXT REFERENCES jobs(id) ON DELETE CASCADE`, `level TEXT`, `message TEXT`, `created_at INT`                                                                                                                                                                                                                                     | Логи задач (файлы `app.log` ротируются 5×10 МиБ, БД ограничивается 50 000 записей)              |
| `file_hashes`          | `path TEXT PK`, `size INT`, `mtime_ms INT`, `sha256 TEXT`, `phash TEXT NULL`, `updated_at INT`                                                                                                                                                                                                                                                                         | LRU-кэш SHA-256 и dHash (этап 4), инвалидация по size/mtime, автоочистка до 5000 записей        |
| `ocr_documents`        | `id INTEGER PK AUTOINCREMENT`, `path TEXT UNIQUE`, `sha256 TEXT NULL`, `title TEXT NULL`, `mime TEXT NULL`, `engine TEXT NULL`, `language TEXT NULL`, `page_count INT DEFAULT 0`, `text TEXT`, `text_norm TEXT`, `confidence REAL NULL`, `created_at INT`, `updated_at INT`                                                                                            | Проиндексированные OCR-документы (полный и нормализованный текст для FTS5)                      |
| `ocr_pages`            | `doc_id INT REFERENCES ocr_documents(id) ON DELETE CASCADE`, `page_no INT`, `width INT`, `height INT`, `text TEXT`, `text_norm TEXT`, `confidence REAL NULL`; PK `(doc_id, page_no)`                                                                                                                                                                                   | Страницы OCR-документа                                                                          |
| `ocr_blocks`           | `id INTEGER PK AUTOINCREMENT`, `doc_id INT REFERENCES ocr_documents(id) ON DELETE CASCADE`, `page_no INT`, `line_no INT`, `x0/y0/x1/y1 REAL`, `text TEXT`, `score REAL DEFAULT 0`                                                                                                                                                                                      | Строки/блоки OCR с координатами исходного изображения                                           |
| `ocr_entities`         | `id INTEGER PK AUTOINCREMENT`, `doc_id INT REFERENCES ocr_documents(id) ON DELETE CASCADE`, `page_no INT NULL`, `kind TEXT`, `value TEXT`, `normalized TEXT NULL`, `context TEXT NULL`, `confidence REAL NULL`                                                                                                                                                         | Извлечённые реквизиты (`inn`, `kpp`, `bik`, `account`, `date`, `amount`, `org`, `fio`, …)       |
| `watch_folders`        | `id TEXT PK`, `source_dir TEXT`, `extension_filter TEXT`, `pipeline_id TEXT REFERENCES pipelines(id) ON DELETE CASCADE`, `dest_dir TEXT`, `settle_ms INT DEFAULT 1500`, `enabled BOOL`, `last_event_at INT NULL`                                                                                                                                                       | Правила горячих папок (этап 6–7)                                                                |
| `secure_cards`         | `id TEXT PK`, `title TEXT`, `kind TEXT`, `fields_enc BLOB`, `created_at INT`, `updated_at INT`                                                                                                                                                                                                                                                                         | Карточки реквизитов (шифруются AES-GCM ключом из secure storage; доступ после биометрии/PIN)    |
| `audit_logs`           | `id INTEGER PK AUTOINCREMENT`, `ts INT`, `interface TEXT` (REST/CLI/INTENT/PROVIDER), `client TEXT`, `operation TEXT`, `paths TEXT`, `status TEXT`                                                                                                                                                                                                                     | Локальный аудит внешних вызовов; троттлинг 401 клиент-IP, автоматическое ограничение 5000 строк |

Индексы: `jobs(status, priority)`, `jobs(created_at)`, `job_logs(job_id)`, `watch_folders(enabled)`,
`ocr_documents(sha256)`, `ocr_blocks(doc_id, page_no)`, `ocr_entities(doc_id, kind)`; `PRAGMA foreign_keys = ON` в
`beforeOpen`. Виртуальная таблица `ocr_fts` — внешнее содержимое `ocr_documents` (`text_norm`,
`tokenize='unicode61 remove_diacritics 2'`, `prefix='2 3'`), синхронизируется триггерами
`AFTER INSERT/DELETE/UPDATE`; raw SQL только с одинарными кавычками (`SQLITE_DQS=0`). Нормализация индекса/запроса —
`RuTextNormalizer` (lower, `ё→е`, пунктуация → пробелы); русского стеммера нет, поиск по префиксам 2–3 символов.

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
  Pandoc, DjVuLibre, RapidOCR-json v1.1.0 (из Umi-OCR Rapid 2.1.5, SHA-256 exe `616bd43a…`), whisper.cpp CLI,
  ONNX-модели PP-OCRv4 и GGML-модель Whisper. Скачивание с ретраями и резервными зеркалами (в т.ч. `hf-mirror.com`),
  проверка SHA-256 по `scripts/engines.lock.json`, режимы `-Force`, `-UpdateLock`, `-SkipSmokeTest`, `-Proxy`,
  `-WhisperModel`.
- `scripts/fetch_android_models.sh` — копирует/загружает ONNX-модели в `android/app/src/main/assets/models/`,
  формирует `manifest.json` и `models.sha256`; опции `--reuse-local`, `--update-lock`, `--force`, `--with-opencv`,
  `--with-whisper`. В CI job `android` запускает скрипт с `--update-lock` и падает, если обязательные модели
  (`det`, `cls`, `cyrillic rec`, `en rec`, словари, `manifest.json`) отсутствуют.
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

## 10. Этап 3 — PDF-студия

### 10.1. Контракт `PdfEngine`

`lib/engines/pdf/pdf_engine.dart` — единый типизированный контракт для UI, заданий и тестов; платформа скрыта за
`pdfEngineProvider` (`Platform.isAndroid ? AndroidPdfEngine() : WindowsPdfEngine`). Типы: `PdfInfo`,
`PdfPageGeometry` (отображаемые размеры с учётом `Rotate` и `CropBox`), `PdfTextLine`/`PdfStructuredText`,
`PdfOutlineItem`, `PdfPagePlanItem` (поворот, поля, автообрезка, нормализация к формату, пустой лист с подложкой
white/grid/ruled), `PdfCompressOptions` (`screen`/`office`/`print`, `targetBytes`, `jpegQuality`, `dpi`,
`bitonalOptimize`, `linearize`), `PdfEncryptOptions`/`PdfPermissions`, `PdfRedactionRegion` (нормированные
координаты 0..1 от левого верхнего угла отображаемой страницы), `PdfFormField`, `PdfOverlay`-операции.
Методы: `info`, `pageGeometries`, `renderPage`, `extractText`, `extractStructured`, `outlines`, `merge`,
`extractPages`, `applyPagePlan`, `compress`, `encrypt`, `decrypt`, `redact`, `overlay`, `sanitizeMetadata`,
`linearize`, `repair`, `validate`, `convertToPdfA`, `formFields`, `fillForm`. `execute` типизированным движком не
поддерживается и явно сообщает об этом (`EngineException`), без заглушек.

### 10.2. Windows: MuPDF 1.28.5 (`mutool`) + QPDF 12.4.4

`lib/engines/pdf/windows_pdf_engine.dart` (sidecar-бинарники из `engines/`, все вызовы через `ProcessRunner` с
отменой и таймаутами, исходники только читаются):

- **Информация и геометрия:** `qpdf --show-npages/--is-encrypted`, `mutool pages` (XML MediaBox/CropBox/Rotate),
  `mutool show trailer/<Info>` с собственным декодером PDF-строк/hex; `mutool draw -q -F stext.json` и `-F txt`
  (UTF-8), `mutool draw -r <dpi> -c rgb -o page.png`.
- **Слияние/выборка:** `qpdf --empty --pages ... 1-z` (exit code 3 — предупреждения — допустим); выборка/дубликаты
  страниц `qpdf source --pages . 3,1,1 -- target`.
- **Редактор страниц (`applyPagePlan`):** `mutool run` создаёт НОВЫЙ `PDFDocument` и копирует каждую страницу через
  `graftPage(-1, srcDoc, i)` (важно: `rearrangePages` переиспользует объект страницы для дубликатов, из-за чего
  индивидуальные CropBox/поворот/нормализация перезаписывают друг друга). Нормализация к формату — `wrapPage`:
  матрица `q a b c d e f cm x0 y0 W H re W n … Q`, `MediaBox [0,0,tw,th]`, удаление `CropBox/Rotate/BleedBox/
TrimBox/ArtBox`; сохраняются векторы и текст. Автообрезка: рендер 72 DPI, bbox отличий от среднего цвета углов
  (+6 pt), пересчёт через поворот; поля обрезки пересчитываются из отображаемых координат в PDF user space
  (`_displayRectToPdfRect`). Пустые листы — `PdfOverlayBuilder.blankPdf` (white/grid/ruled), сборка `qpdf --empty
--pages` с чередованием пустых шаблонов и диапазонов преобразованного источника.
- **Сжатие:** `mutool clean -gggg -z -f -i -e 100 --recompress-images-when always` + JPEG-пересжатие цветных/серых
  изображений (`jpeg:Q`), bicubic-субдискретизация (`--*-image-subsample-dpi threshold,dpi`), опция `bitonalOptimize`
  (`--bitonal-image-recompress-method jbig2`; сборка принимает параметр, итоговый PDF валиден — фактический кодек
  зависит от сборки MuPDF), затем `qpdf --linearize`. Пресеты: Screen 55/72 DPI, Office 75/150 DPI, Print 88/300 DPI
  (можно переопределить). Целевой вес: лестница DPI ≤ пресета, на каждом DPI бинарный поиск качества 20..92,
  ≤28 попыток, выбор наибольшего файла ≤ лимита; недостижимость — `EngineException`.
- **Шифрование/расшифровка:** `qpdf --encrypt --user-password= --owner-password= --bits=256
--print=none|low|full --modify=none|annotation|form|assembly|all --extract=y|n --accessibility=y|n
--form/--annotate/--assemble … -- in out`; пустой owner заменяется случайным. Расшифровка — `qpdf
--password=… --decrypt`. Ошибка/отсутствие пароля → `EngineException`.
- **True Redaction:** `mutool run`: `page.createAnnotation("Redact")` + `setRect` в page space (отображаемые
  координаты: `left*width, top*height, right*width, bottom*height`; проверено на повёрнутой странице),
  `page.applyRedactions(true)` физически удаляет текст/графику в областях (текст рядом сохраняется), затем
  `sanitizeMetadata`. `PdfRedactionPlanner` преобразует PII из `PdfStructuredText` в области (оценка ширины по
  числу символов строки).
- **Оверлеи:** `qpdf base --overlay|--underlay overlay --from=1-z --repeat=1|1-z --to=start-end -- target`.
  `--to` задаёт диапазон страниц основы (0-based from/to в API → 1-based), `--repeat=1` для одностраничного
  оверлея (водяной знак, номера при разных размерах страниц — многостраничный оверлей) и `--repeat=1-z` для
  многостраничного (последовательное/циклическое наложение). Проверено: страница 1..N оверлея ложится на
  соответствующие страницы, диапазон `fromPage..toPage` не затрагивает остальные.
- **Метаданные/восстановление:** `sanitizeMetadata` удаляет Info и XMP (`mutool run` delete `Info`/`Metadata`) и
  вложения (`qpdf --json-key=attachments` → `--remove-attachment=<key>`); `repair` — `qpdf --replace-input` на
  временной копии (исходник не трогается, exit 3 допустим, затем `validate`); `linearize` — `qpdf --linearize`;
  `validate` — `qpdf --check` (exit 0/3).
- **PDF/A (структурный экспорт):** проверка встроенности шрифтов по `mutool info` (имя без префикса `ABCDEF+`
  считается невстроенным → отказ); `mutool run` добавляет XMP `pdfaid:part/conformance`, `OutputIntents` с
  `/S /GTS_PDFA1` и ICC-потоком `assets/icc/sRGB2014.icc` (`/N 3`); затем `PdfAValidator` проверяет XMP,
  OutputIntent, ICC и отсутствие шифрования. Это **структурный** экспорт, не сертифицированный veraPDF.
- **AcroForm:** `mutool run` `page.getWidgets()` (типы, значения, rect, options, readOnly) → `PdfFormField`;
  заполнение `setTextValue`/`toggle`/`setChoiceValue`, `save(..., appearance=all)`, затем `qpdf
--flatten-annotations=all` при `flatten=true`. Ограничения: read-only поля пропускаются с предупреждением;
  radio-группы не заполняются автоматически (нет переносимого API выбора опции в MuPDF JS) — фиксируется в
  логе задания.
- **Оглавление:** `qpdf --json --json-key=outlines` (`destpageposfrom1` 1-based → 0-based, вложенность `kids`).

### 10.3. Android: PDFBox-Android 2.0.27.0 + PdfRenderer

`android/app/build.gradle.kts`: зависимость `com.tom-roush:pdfbox-android:2.0.27.0`,
`testOptions.unitTests.isReturnDefaultValues = true`; `MainActivity` инициализирует `PDFBoxResourceLoader` и
регистрирует `PdfToolsController` (канал `com.thodstein.omniforge/pdf_tools`).

- `PdfToolsController.kt` — MethodChannel-обработчик: пул фоновых потоков, отмена по токену (`cancel`),
  `result.error` с кодами `BAD_ARGS`/`CANCELLED`/`PASSWORD_REQUIRED`/`ENGINE_ERROR`/`UNSUPPORTED`/`FONTS_NOT_EMBEDDED`.
  Методы: `ping`, `info`, `pageGeometries`, `renderPage` (PdfRenderer/PDFRenderer с белым фоном), `extractText`,
  `extractStructured` (PDFTextStripper + TextPosition, координаты отображаемой страницы с учётом CropBox/Rotate),
  `outlines`, `merge`, `extractPages`, `applyPagePlan` (импорт страниц с дубликатами, поворот, поля, нормализация,
  пустые листы с векторной подложкой grid/ruled, автообрезка по рендеру), `compressOnce` (JPEG-пересжатие
  изображений с уменьшением DPI, битональная переупаковка CCITT/JPEG, чистка метаданных), `encrypt`/`decrypt`
  (StandardProtectionPolicy AES-256, маппинг прав `PdfEncryptionMapping`), `redact` (True Redaction: страницы с
  областями растрируются в 200 DPI JPEG с чёрными прямоугольниками и заменяются image-only страницами — текста
  под редакцией не остаётся; остальные страницы копируются векторно; метаданные/вложения/JavaScript чистятся),
  `overlay` (`ScaledOverlay`/`Overlay`; на каждую используемую страницу оверлея создаётся временный одностраничный
  `PDDocument`, поэтому страницы накладываются последовательно/циклично, как в Windows), `sanitizeMetadata`,
  `linearize`, `repair`, `validate`,
  `convertToPdfA` (XMP + `PDOutputIntent` с ICC, проверка встроенных шрифтов), `formFields`, `fillForm`
  (AcroForm: текст/чекбоксы/выбор, шрифт LiberationSans из ресурсов PDFBox для кириллицы, flatten).
- `lib/engines/pdf/android_pdf_engine.dart` — Dart-адаптер с тем же контрактом `PdfEngine`: JSON-разбор
  структурированного текста/оглавлений/форм, токены отмены (как в `AndroidImageCodecEngine`), итеративный подбор
  целевого веса сжатия в Dart поверх `compressOnce` (та же лестница DPI/качества 20..92, ≤28 попыток).
- Чистые Kotlin-помощники покрыты JVM-тестами: `PdfGeometryMath` (поворот/CropBox/нормализация/autoTrim/строки),
  `PdfEncryptionMapping` (права), `PdfImageMath` (Otsu/DPI/масштаб), `PdfJson`; интеграционные JVM-тесты
  `PdfBoxAndroidIntegrationTest` проверяют сохранение/перезагрузку PDFBox-Android (PDF/A-структуры, дубликаты
  страниц, слияние, выборочный overlay, пустые листы, перешифрование).

### 10.4. Ядро PDF-студии (чистый Dart, покрыто unit-тестами)

- `lib/core/pdf/pdf_overlay_builder.dart` — PDF-слои на `pdf 3.14` + Roboto TTF (`assets/fonts/`): пустые листы
  (white/grid/ruled), водяные знаки (плитка/по центру, прозрачность, поворот), номера страниц (`{page}/{total}`),
  Бейтс (`prefix+номер с ведущими нулями+suffix`), штамп ЭП (синяя рамка + реквизиты), штамп-изображение
  факсимиле (`stampImagePdf`, PNG с прозрачностью), текстовый оверлей, растровые страницы.
- `lib/core/pdf/stamp_image_processor.dart` — удаление белого/почти белого фона (порог R/G/B), прозрачность,
  обрезка пустых полей, PNG RGBA.
- `lib/core/pdf/pii_detector.dart` + `pdf_redaction_planner.dart` — офлайн-regex e-mail, телефонов РФ, СНИЛС, ИНН
  10/12, ОГРН 13/15, карт (Луна), 20-значных счетов, паспорта РФ (серия/номер, контроль границ цифр и приоритет
  пересечений); преобразование совпадений в нормированные области редакции с фильтром типов.
- `lib/core/pdf/text_diff.dart` / `image_diff.dart` — Diff текста (Майерс, слова/символы) и визуальный Diff
  рендеров страниц (удалённое красно-оранжевым, добавленное зелёным).
- `lib/core/pdf/booklet_planner.dart` / `pdf_print_layout.dart` — спуск полос буклета (дополнение до 4, front/back
  листы), N-up (2/4/6/9 на A4 портрет/альбом, поля/зазоры/рамки), композиция буклета с линией сгиба.
- `lib/core/qr/qr_codec.dart` — генерация/декодирование QR (`zxing2 0.2.4`, обход ошибки знаковых байт кириллицы
  через `byteSegments`), сборка PDF QR-листов-разделителей; поддержан только QR (без DataMatrix/линейных кодов).
- `lib/core/pdf/pdfa_validator.dart` — структурная проверка PDF/A (XMP `pdfaid`,
  `GTS_PDFA1`, `DestOutputProfile`, шифрование, невстроенные шрифты).
- `lib/core/pdf/pdf_signature_extractor.dart` + `lib/core/crypto/cms_inspector.dart` — разбор `/ByteRange` и
  `/Contents` встроенных подписей PDF, проверка отсоединённых/встроенных CMS (DER/PEM, signedAttrs, RSA
  PKCS#1/PSS, ECDSA SHA-1/256/384/512, несколько подписантов, X.509 реквизиты/отпечатки; ГОСТ →
  `unsupported`; без проверки цепочки доверия/CRL/OCSP/меток времени).
- `lib/core/security/secure_cards_service.dart` — карточки реквизитов: AES-256-GCM (ключ = HMAC-SHA256 от ключа
  SQLCipher-БД), nonce 12 байт, MAC, AAD = `omniforge.secure-card:<id>`, в БД только шифротекст; CRUD и
  расшифровка для подстановки в формы.

### 10.5. Задания, задания очереди и UI

- `lib/features/pdf_tools/pdf_jobs.dart` (+ `pdf_plan_codec.dart`): обработчики `pdf.merge`, `pdf.split`
  (ranges/steps/bookmarks/blank/maxsize), `pdf.compress`, `pdf.encrypt`, `pdf.decrypt`, `pdf.redact`, `pdf.toPdfA`,
  `pdf.validatePdfA`, `pdf.sanitizeMetadata`, `pdf.pagePlan`, `pdf.watermark`, `pdf.pageNumbers`, `pdf.bates`,
  `pdf.signatureStamp`, `pdf.fillForm` (значения + `cardId` из зашифрованной карточки), `pdf.diff`, `pdf.print`
  (nUp/booklet/spread), `pdf.qrSplit`, `pdf.qrSheets`, `pdf.repair`, `pdf.linearize`. Все результаты готовятся в
  `.omniforge/temp/<job>/`, проверяются SHA-256 и атомарно коммитятся (`planOutputPath` не перезаписывает файлы);
  временный каталог задания затирается до записи терминального статуса.
- `lib/features/pdf_tools/pdf_tools_screen.dart` — адаптивный экран (широкий: боковой список из 15 инструментов,
  узкий: выпадающий выбор): выбор файлов/папки результатов, общий пароль исходного PDF для зашифрованных файлов,
  все режимы, включая визуальный редактор (лента миниатюр, перемещение/поворот/дублирование/удаление/обрезка
  полей/автообрезка/нормализация A4/пустые листы с подложкой), PII-проверка и ручные области, форма AcroForm с
  подстановкой карточки, инспектор подписей с кнопкой «Создать штамп по сертификату». Каждое задание — через
  `JobQueueService`, с блокировкой повторного запуска, снекбаром и переходом к очереди задач.
- `lib/features/pdf_tools/secure_cards_screen.dart` — CRUD карточек реквизитов (пустое состояние, диалог с
  динамическими полями, подтверждение удаления); `signature_inspection_view.dart` — карточки подписантов и
  сертификатов; хаб «Инструменты» получил карточку «PDF-студия».
- Локализация: все строки добавлены в `lib/core/l10n/strings_ru.dart` и `strings_en.dart` (включая PII-типы,
  подсказки, ошибки; тест паритета ключей).

### 10.6. Ограничения и осознанные решения этапа 3

- **PDF/A:** экспорт структурный (XMP `pdfaid:part/conformance`, `OutputIntent /GTS_PDFA1` с ICC sRGB2014,
  проверка встроенности шрифтов и отказ без ICC); полная сертификация veraPDF (цветовые пространства,
  прозрачность, шрифты Type3, теги структуры) не выполняется и в UI/отчёте не заявляется (`certified: false`).
- **JBIG2:** MuPDF-сборка принимает `--bitonal-image-recompress-method jbig2`, но внешний JBIG2-энкодер не
  поставляется; фактическое сжатие битональных изображений зависит от встроенных кодеков сборки (CCITT/Flate).
- **Android и Windows различаются в деталях:** Android True Redaction растрирует только страницы с областями
  (200 DPI JPEG, лимит 8000 px) в новый `PDDocument` (закладки/ссылки/AcroForm/JS/вложения не переносятся,
  метаданные чистятся намеренно), Windows удаляет текст/графику в областях векторно через `applyRedactions`;
  Android `linearize` сохраняет чистую копию без Fast Web View (PDFBox не линеаризует); Android `repair` — ленивое
  чтение/сохранение PDFBox (не qpdf-уровень); Android `compressOnce` пересжимает XObject-изображения (inline,
  ImageMask и маски `/SMask`/`/Mask` пропускаются; цветовые профили теряются; битонал — Оцу + CCITT G4), без
  мультимейт-сжатия потоков; JPEG2000 (JPX) в PDF на Android не поддерживаются (опциональный `com.gemalto.jp2`
  исключён `-dontwarn` в `android/app/proguard-rules.pro`); Android overlay масштабирует страницы через
  `ScaledOverlay` с временными одностраничными документами (последовательное/циклическое наложение);
  `renderPage` на API 26–34 для
  зашифрованных PDF идёт через PDFBox `PDFRenderer` (PdfRenderer с паролем — API 35+); JVM-тестами не покрыты
  Bitmap/PdfRenderer- и шрифтовые AcroForm-пути. `formFields/fillForm` на Android требуют `PDFBoxResourceLoader.init`
  (выполняется в `MainActivity`); кириллица — LiberationSans/Roboto/NotoSans, radio при отказе `setValue`
  пропускается, XFA не поддерживается.
- **AcroForm:** заполнение текста/чекбоксов/выбор списков; radio-группы на Windows не выбираются через MuPDF JS
  (фиксируется в логе), read-only поля не изменяются; на Android внешний вид кириллицы обеспечивается шрифтом
  LiberationSans из ресурсов PDFBox-Android; Windows формирует appearance средствами MuPDF.
- **Подписи:** проверяется криптографическая целостность CMS и соответствие сертификату из CMS; доверие к
  корневым сертификатам, CRL/OCSP, метки времени, ГОСТ-алгоритмы (статус `unsupported`) не поддерживаются.
  Штамп ЭП/факсимиле — графический оверлей (без криптографической подписи PDF).
- **QR:** поддержан только QR-код (zxing2); DataMatrix, Aztec и линейные штрихкоды не заявлены.
- **Печать:** N-up и буклет собираются растрово (96 DPI по умолчанию) из рендеров страниц; разделение разворотов
  сохраняет векторный текст через CropBox. Диффы визуальные растровые (DPI настраивается), текстовый Diff —
  по извлечённому тексту.
- **Автообрезка:** эвристика по рендеру 72 DPI (границы контента от среднего цвета углов + поля); для страниц
  без видимого контента возвращает полный лист.
- **PDF-студия доступна только при установленных движках:** на Windows `mutool.exe`/`qpdf.exe` (fetch_engines),
  на Android — встроенные PDFBox-Android/PdfRenderer (без внешних приложений). Runtime-проверки Android-движка
  на физическом устройстве/эмуляторе не выполнялись; JVM-интеграционные тесты PDFBox-Android и mocked-channel
  тесты Dart-адаптера проходят локально/в CI.

## 11. Этап 4 — офлайн OCR, реквизиты, Searchable PDF, поиск и дедупликация

### 11.1. Контракт OCR и общие модели

- `lib/core/ocr/ocr_models.dart`: `OcrPoint`, `OcrTextBlock` (`text,left,top,right,bottom,score,pageIndex,polygon`),
  `OcrPageResult` (`width,height,blocks,pageIndex,durationMs`, `text` — блоки сверху вниз/слева направо),
  `OcrDocumentResult` (`pages,engineId,language,text,blockCount`). Координаты — пиксели исходного изображения,
  начало — левый верхний угол.
- `lib/engines/ocr/ocr_engine.dart`: `enum OcrLanguage { cyrillic, english, mixed }`, `OcrOptions`
  (`language`, `maxSideLen` 640…4096 в заданиях/UI, `numThread`, `doAngle`, `padding`, `boxScoreThresh`,
  `boxThresh`, `unClipRatio`, `timeout`), `abstract class OcrEngine implements ProcessingEngineAdapter`
  (`isInstalled`, `recognizeImage(File, {options, cancel, onProgress})`). Выбор адаптера — `ocrEngineProvider`
  (Windows — `WindowsOcrEngine`, Android — `AndroidOcrEngine`); реестр движков показывает платформенный OCR-адаптер.

### 11.2. Windows: RapidOCR-json v1.1.0 (work-loop)

- `scripts/fetch_engines.ps1` и `scripts/engines.lock.json`: `RapidOCR-json.exe` v1.1.0 (16 849 920 Б,
  SHA-256 `616bd43a4672ee9fcf4d1ca607d7d9ec413b45d489482064d97e00a7efa9d76e`) извлекается из
  `Umi-OCR_Rapid_v2.1.5.7z.exe` (архив SHA-256 `659c5589…`), модели — в `models/` (`ch_PP-OCRv4_det_infer.onnx`,
  `ch_ppocr_mobile_v2.0_cls_infer.onnx`, `cyrillic_PP-OCRv3_rec_infer.onnx`, `en_PP-OCRv4_rec_infer.onnx`,
  `cyrillic_dict.txt`, `en_dict.txt`, `ppocr_keys_v1.txt`). PP-OCRv5 rec в этом exe падает `0xC0000409` — не
  используется.
- `lib/core/process/process_runner.dart`: сессионный API `ProcessRunner.openSession` → `ProcessSession`
  (`stdoutLines/stderrLines`, `writeLine/write`, `waitForStdoutLine/waitForStderrLine`, per-wait timeout/cancel,
  kill дерева процессов `taskkill /F /T /PID`; закрытие stdin процесс не завершает).
- `lib/engines/ocr/rapidocr_protocol.dart` + `rapidocr_session.dart` + `windows_ocr_engine.dart`: ленивый
  work-loop по JSON-строкам stdin (`image_path`/`image_base64` для не-ASCII путей), ответ одной JSON-строкой
  (`code` 100/101, ошибки 200–203/299/300 → `EngineException`), handshake `RapidOCR-json v…` + `OCR init completed.`,
  профили `cyrillic`/`english`/`mixed`, сериализация запросов, таймаут/отмена/`dispose()` с убийством процесса.
  `--ensureAscii=1 --ensureLogger=0`, `maxSideLen` по умолчанию 2048 (A4 300 dpi не режется).
- `lib/core/ocr/script_normalizer.dart`: контекстная пост-коррекция омоглифов латиница↔кириллица (`Привет`/`ИНН`/
  `НДС`/`руб.`, числоподобные реквизиты), не портит англоязычные строки/бренды; CER-фикстуры и метрика —
  `test/support/ocr_cer.dart`, `test/fixtures/ocr/*` (`scripts/make_ocr_fixtures.ps1`), скрипт генерации — UTF-8 BOM.
- **Предобработка:** опция `preprocess` выполняет `ImageEngine.deskew` + `ImageEngine.binarize` (ImageMagick на
  Windows, нативные кодеки Android) над временной копией в `.omniforge/temp/<job>/work/`; `doAngle` включает
  классификатор 0°/180°.

### 11.3. Android: ONNX Runtime + Kotlin-мост

- `android/app/build.gradle.kts`: `com.microsoft.onnxruntime:onnxruntime-android:1.32.0`; модели — в
  `android/app/src/main/assets/models` (git-ignored, CI-шаг `fetch_android_models.sh --update-lock` с проверкой
  обязательных файлов). APK содержит ONNX Runtime `.so` для arm64-v8a/armeabi-v7a/x86/x86_64; релиз собирается с
  `--split-per-abi` и R8.
- `android/app/src/main/kotlin/com/thodstein/omniforge/ocr/`:
  - `OcrController.kt` — MethodChannel `com.thodstein.omniforge/ocr`: `ping` → `{version, engine, modelsAvailable}`;
    `recognize` (`path, language, maxSideLen, numThread, doAngle, boxThresh, boxScoreThresh, unclipRatio, token`) →
    JSON `{code:100|101,width,height,durationMs,blocks:[{text,score,box:[[x0,y0]…]}]}`; `cancel {token}`; один
    фоновый поток, отмена по токенам, идемпотентный `dispose()`, ошибки `BAD_ARGS/MODELS_MISSING/CANCELLED/
ENGINE_ERROR/UNSUPPORTED`.
  - `OcrModels.kt` — ленивое копирование/верификация моделей из `assets/models` в `filesDir/ocr_models` (tmp →
    SHA-256 → atomic move), кэш словарей, сессия ORT с `SessionOptions` (intra-op потоки, `ALL_OPT`, без NNAPI/
    XNNPACK); перед инициализацией `ORT_DISABLE_TELEMETRY=1`, `setTelemetry(false)`; `AndroidManifest.xml` удаляет
    `ai.onnxruntime.TelemetryInitializer` и `ACCESS_NETWORK_STATE` через `tools:node="remove"`; `proguard-rules.pro`
    сохраняет `ai.onnxruntime.**` и native-методы.
  - `OcrPipeline.kt` + чистые Kotlin-помощники `OcrGeometry.kt`, `OcrPreprocessMath.kt`, `CtcDecoder.kt`,
    `OcrJson.kt`, `OcrModelManifest.kt`: EXIF-ориентации 1–8, downscale до 4096, детектор DBNet (`det v4`, BGR +
    ImageNet mean/std, вход кратен 32), маски/компоненты/выпуклая оболочка/minAreaRect/unclip, классификатор
    `cls` (192×48) при `doAngle`, распознавание строк cyrillic v3 / en v4 (h=48, ширина ≤960, CTC greedy,
    multi-char токены, словарь + доп. пробел), сортировка блоков, clamp координат; `Bitmap`/`OnnxTensor`/сессии
    освобождаются в `finally`.
- `lib/engines/ocr/android_ocr_engine.dart`: Dart-адаптер `OcrEngine` (JSON-разбор, `ScriptNormalizer`, токены
  отмены, ошибки → `EngineException`/`CancelledException`), JVM-тесты 45, mocked-channel тесты Dart-адаптера.
- Публичный smoke на устройстве — `BLOCKED` (нет устройства/эмулятора): качество/каналы pre/post-обработки и
  потребление памяти требуют проверки на реальном APK.

### 11.4. Экспорт, таблицы и Searchable PDF (чистый Dart)

- `lib/core/ocr/text_layout.dart` (`TextLayoutEngine.reflow`, `normalizeParagraphs`): сборка строк/абзацев по
  геометрии блоков, склейка мягких переносов и дефисов (`из-за`, `по-моему`, `Санкт-Петербург`, `8-800-…`
  сохраняются), списки/пустые строки, чистка пробелов.
- `lib/core/ocr/markdown_writer.dart`: Markdown h1–h4 по высоте/позиции, абзацы, списки, цитаты, pipe-таблицы.
- `lib/core/ocr/table_extractor.dart`: проекции тёмных пикселей для сетки (склейка линий, покрытие ≥50%,
  разбиение нескольких таблиц), кластеризация безлинейных таблиц по bbox, назначение блоков по центру/пересечению,
  минимум 2×2, отсев прозы; `slanet_plus.onnx` не вызывается (без ONNX Runtime в Dart).
- `lib/core/ocr/xlsx_writer.dart`: OOXML вручную (`[Content_Types].xml`, `workbook.xml`, `styles.xml`,
  `sheetN.xml`, `inlineStr`), ZIP через `archive`; `csv_writer.dart` — RFC 4180, UTF-8 BOM, CRLF.
- `lib/core/ocr/searchable_pdf_builder.dart`: `pdf 3.14`, JPEG passthrough `/DCTDecode` (`PdfImage.file`),
  `PdfTtfFont(Roboto)` + невидимый текст `PdfTextRenderingMode.invisible` (`3 Tr`), кегль
  `max(2, min(h*0.85, w/natural))`, baseline `bottom − 0.15h`, несколько строк в блоке; валидирован в тестах
  (включая извлечение текста `mutool draw -F stext.json`).

### 11.5. Реквизиты и `.omniforge.json`

- `lib/core/extract/rf_validators.dart`: ИНН 10/12, ОГРН 13/15 (первая цифра), СНИЛС, Луна/карты, паспорт РФ,
  телефон РФ, КПП (`NNNNPPSSS`, `PP` 01–99, `SSS` 001–999, без контрольной суммы), БИК `04\d{7}`, контрольный
  ключ 20-значного счёта по БИК (ЦБ РФ №515: веса `7,1,3` на 23 позициях; РКЦ — разряды 5–6 БИК с ведущим 0,
  банк — разряды 7–9 для 407/408; режимы `rkc`/`bank`). `PiiDetector` делегирует проверки в `RfValidators`.
- `lib/core/extract/requisites_extractor.dart`: даты ISO/русские (`DD.MM.YYYY`, `14/05/2024`, «24 октября 2024 г.»,
  типы `issue_date`/`valid_until`/`document_date`), номера договоров/актов/приказов/счетов/накладных/доверенностей/
  полисов, суммы/валюты/НДС (итог, НДС, привязка ставки/суммы НДС), банковские реквизиты и счета, организации
  (ООО/АО/ИП/…), ФИО, категория документа, ключевые слова; плоский список `entities` для БД/UI.
- `lib/core/extract/metadata_writer.dart`: `OmniforgeJsonBuilder.build/write` — контракт `INTEGRATION_API.md`
  (`$schema`, `schema_version`, `job_id`, `processed_at`, `pipeline_used`, `source`, `output`, `ocr`,
  `extracted_entities` + аддитивные `amounts/vat_rate/vat_amount/bank_details/organizations/persons/entities`),
  атомарная запись UTF-8 с кириллицей без `\u`-экранирования; `suggestedSidecarPath` — рядом с исходником.

### 11.6. FTS5-поиск и dHash-дедупликация

- `lib/core/search/ru_text_normalizer.dart`: `normalizeIndex`/`normalizeQuery`/`buildFtsMatchQuery` (lower, `ё→е`,
  токены-префиксы `term*`, санитизация операторов FTS5); `lib/core/search/ocr_models.dart` — `OcrPageRecord`,
  `OcrBlockRecord`, `OcrEntityRecord`, `OcrSearchHit`.
- `AppDatabase`: `upsertOcrDocument(...)` (транзакция: документ + страницы + блоки + сущности), `searchOcrDocuments`
  (`snippet` + `bm25`, лимит), `listOcrEntities`, `deleteOcrDocument`, `putCachedHash`/`cachedHash`/`saveFileDHash`.
  Бенчмарк на 1000 документов: индексация ~934 мс, поиск ~3 мс.
- `lib/core/dedup/dhash.dart`: dHash 9×8 → 64 бита (серый 299/587/114, среднее по ячейкам, row-major старший бит),
  Hamming, сравнение aspect ratio (допуск 8%), `clusterEntries`; `duplicate_finder.dart` — `entryFromImage`,
  `findSimilarGroups`; `DuplicateFinder` сохраняет SHA-256 + dHash в `file_hashes` (`putCachedHash`).

### 11.7. Быстрый захват Windows (Screen OCR / буфер обмена)

- `windows/runner/quick_capture.{h,cpp}` + `flutter_window.cpp`/`win32_window.cpp`/`CMakeLists.txt`:
  `RegisterHotKey` (`screenOcr`, `clipboardOcr`) + `WM_HOTKEY` → `onHotkey`, `AddClipboardFormatListener`,
  скриншот `BitBlt(SRCCOPY|CAPTUREBLT)` всего виртуального экрана до показа topmost layered-оверлея
  (`WS_POPUP|WS_EX_TOPMOST|WS_EX_TOOLWINDOW|WS_EX_LAYERED`): затемнение 35% вне выделения, оригинал внутри,
  рамка 2 px; мышь/ESC/ПКМ/потеря фокуса, отмена <4×4 px, multi-monitor/DPI физические координаты; возврат — 24-бит
  BMP (top-down пиксели → bottom-up BGR); RAII-очистка DC/GDI/буфера; повторный вход → `BUSY`.
- Буфер: `readClipboardImage` (`CF_DIBV5`/`CF_DIB`: BI_RGB 8/16/24/32, BI_BITFIELDS, top-down/bottom-up, заголовки
  40/108/124; сжатые RLE/JPEG/PNG/1–4 бит → `UNSUPPORTED_CLIPBOARD_IMAGE`), `readClipboardFiles` (`CF_HDROP`,
  UTF-8), `readClipboardText` (`CF_UNICODETEXT`), `clipboardFormats`; занятый буфер → `CLIPBOARD_BUSY`.
- `lib/platform/windows_quick_capture.dart`: `QuickCaptureHotkey.parse/displayLabel`, `QuickCapturedImage.toPng()`,
  `WindowsQuickCapture` (методы канала, `configureHotkeys` → `HotkeyRegistration{ok,error,failed,registered}`,
  `hotkeys` stream, политика non-Windows `isSupported == false`), `QuickCaptureException`; 29 unit-тестов.
- Runtime-проверка интерактивного захвата/хоткеев/буфера — `BLOCKED` (CI/агент без интерактивного рабочего стола),
  есть C++-компиляция `/W4 /WX`, сборка Windows, Dart-тесты с mock-каналом.

### 11.8. Задания и UI OCR-студии

- `lib/features/ocr/ocr_jobs.dart`: `registerOcrJobHandlers(queue, ocrEngine, pdfEngine, imageEngine)`:
  - `ocr.recognize` — TXT (reflow) + Markdown, опционально `.omniforge.json` (`extractRequisites`) и FTS5-индекс
    (`index`), реквизиты/сущности в БД; `ocr.requisites` — только sidecar; `ocr.tables` — XLSX (все таблицы
    листами) + CSV (первая `_tables.csv`, остальные `_tables_N.csv`), ошибка при отсутствии таблиц;
    `ocr.searchablePdf` — PDF с текстовым слоем (изображения/PDF), опционально sidecar и индекс.
  - **Selective OCR PDF:** `PdfEngine.extractStructured` даёт строки текстового слоя; страницы с ≥20 символами
    пропускают OCR (строки переводятся в пиксельные `OcrTextBlock` по dpi/геометрии), сканируются только страницы
    без слоя; для Searchable PDF фоновое изображение рендерится для всех страниц.
  - Все результаты — в `.omniforge/temp/<job>/`, SHA-256 и `commitFile`; прогресс/логи/отмена; поддержка `password`
    для PDF на уровне API заданий (UI пока без поля пароля — ограничение).
- `lib/features/ocr/ocr_tools_screen.dart`: 6 режимов (распознать, Searchable PDF, таблицы, реквизиты, поиск,
  дубликаты), выбор изображений/PDF, язык/`maxSideLen`/`doAngle`/предобработка/индексация/sidecar/DPI/папка
  результатов, баннер недоступного движка, очередь заданий, FTS5-поиск с сниппетами, дубликаты dHash с
  чувствительностью 0–16 и сохранением hashes, раскрываемый блок «Быстрый захват» (кнопки, хоткеи, диалог
  результата с копированием). Хаб «Инструменты» → карточка «OCR и реквизиты»; все строки в `strings_ru/en`.
- `lib/core/providers.dart`: `ocrEngineProvider`, `windowsQuickCaptureProvider`, регистрация OCR-обработчиков в
  `jobQueueProvider`, включение платформенного OCR-адаптера в `engineRegistryProvider`.

### 11.9. Ограничения и осознанные решения этапа 4

- **Предобработка:** deskew + бинаризация + классификатор 180° (`doAngle`); деварпинг/разворот книг и
  автоматическая ориентация 90°/270° не реализованы (ручной поворот — «Изображения»). Binarization — существующий
  алгоритм этапа 2, без адаптивной Sauvola/подавления теней.
- **Модели:** используется PP-OCRv4 det + cls + cyrillic PP-OCRv3 rec + en PP-OCRv4 rec; PP-OCRv5 rec в
  RapidOCR-json v1.1.0 падает (`0xC0000409`); нормализация омоглифов эвристическая (CER на фикстурах ~0,10 после
  нормализатора против ~0,29 до), без словарного контекста.
- **Таблицы:** эвристика сетки/bbox без `slanet_plus.onnx`; объединённые ячейки, наклонные линии и сложные
  безлинейные таблицы могут извлекаться неточно; XLSX — только значения (`inlineStr`), без стилей/формул.
- **Searchable PDF:** только JPEG-фон (PNG перекодируется в JPEG q85), шрифт Roboto (кириллица/латиница;
  эмодзи/символы вне шрифта пропускаются — счётчик `skippedBlocks`), геометрия многострочного блока делится
  равномерно; на Android PDF-страницы рендерятся через существующий `AndroidPdfEngine`.
- **FTS5:** без русского стеммера; префиксный поиск 2–3 символа, нормализация `ё→е`; `bm25`-ранжирование.
- **Android OCR:** сборка/тесты/JVM-мост проходят, но реальный инференс ONNX Runtime, качество детекции/CTC,
  EXIF-повороты, память на 4096 px и распаковка моделей требуют smoke на устройстве (`BLOCKED`); на очень длинных
  строках rec-ширина ограничена 960 без нарезки; отмена прерывает между стадиями/строками, не внутри `OrtSession.run`.
- **Быстрый захват:** только Windows; DIB-форматы без сжатия, альфа отбрасывается; снимки защищённых
  рабочих столов/UAC могут дать чёрный кадр; реальный интерактивный smoke — `BLOCKED`.
- **Реквизиты:** эвристики без реестров ФНС (КПП `NNNN` не сверяется), только перечисленные форматы дат/ОПФ,
  отрицательные суммы/прочие падежи месяцев не поддерживаются; sidecar пишется в открытом виде рядом с файлом —
  это явное действие пользователя (настройка/предупреждение в UI).

## 12. Этап 5 — конвертация документов, книги, медиа и архивы

### 12.1. Реестр конвертаций и общая диспетчеризация

- `lib/core/convert/conversion_registry.dart`: `ConversionCategory` (`office`, `document`, `book`, `data`, `media`,
  `email`, `contacts`), `ConverterIds` (`libreoffice`, `pandoc`, `djvulibre`, `book`, `ffmpeg`, `data`, `email`,
  `vcard`, `ics`), `ConversionRoute(inputExtension, outputExtension, converterId, category, priority)` и
  `ConversionRegistry` (курируемая матрица вместо 166k объявленных пар ConvertX; алиасы `jpeg→jpg`, `tif→tiff`,
  `htm/xhtml→html`, `yml→yaml`, `markdown→md`, `text→txt`, `djv→djvu`; составные псевдо-цели `3cx.wav`,
  `h264.mp4`, `h265.mp4`, `h265.mkv`, `av1.mp4`). Методы: `normalizeExtension`, `extensionOfPath` (последнее
  расширение, для `call.3cx.wav` → `wav`), `targetsFor(ext, {category})` (сортировка по приоритету/категории),
  `routesFor(from,to)` по приоритету, `categoryFor`, `inputExtensions/outputExtensions`.
- `lib/features/convert/convert_jobs.dart` (`registerStage5JobHandlers`): `convert.file` выбирает первый доступный
  маршрут по приоритету (проверяет `isInstalled`/`supportsTarget` у LibreOffice/Pandoc/DjVuLibre/FFmpeg; чистый Dart
  всегда доступен); целевой путь `planOutputPath(..., extension: '.$targetFormat', suffix: '')` — для псевдо-целей
  получается `<base>.h265.mp4`/`<base>.3cx.wav`, что использует `MediaTargetSpec.parse` FFmpeg-движка. Остальные
  виды: `text.encoding`, `media.{extractAudio,trim,normalize,compress,frames,cover}`, `speech.transcribe`,
  `spreadsheet.{diff,merge,mailMerge}`, `archive.{create,extract}` (все результаты — `.omniforge/temp/<job>/` +
  SHA-256 `commitFile`, исходники только читаются; пароли не логируются).

### 12.2. Офисные движки и книги

- `lib/engines/office/office_models.dart`: `DocumentConvertEngine implements ProcessingEngineAdapter`
  (`isInstalled`, `supportedInputExtensions`, `supportedTargetFormats`, `supportsTarget`, `convert`, `execute` для
  `operation: 'convert'`); `OfficeFilterPair`.
- `LibreOfficeEngine` (`libreoffice`): поиск `engines/LibreOfficePortable/program/soffice.exe` → `engines/soffice.exe`
  → `OMNIFORGE_SOFFICE` → PATH (Windows only); запуск
  `--headless --norestore --nolockcheck --nodefault --nofirststartwizard -env:UserInstallation=<временный профиль>
[--infilter=<f>] --convert-to <ext>[:<filter>] --outdir <dir> <in>`; фильтры Writer/Calc/Impress из ConvertX
  (`LibreOfficeFilters.{text,calc,impress,impressPdfExport}`; `.wps` — авто/null; для цели `pdf` фильтры не
  передаются); временный профиль/каталог удаляются в `finally`, результат ищется в `outdir` и при ином имени
  переносится в target; пустой/отсутствующий результат → `EngineException`; на не-Windows `isInstalled=false`.
- `PandocEngine` (`pandoc`): `pandoc.exe`/PATH; `pandoc in -f <reader> -t <writer> -o out` (+ `--standalone` для
  html/docx/odt/epub/rtf/latex/rst/org/mediawiki/…); алиасы `md→markdown`, `tex→latex`, `txt→markdown/plain`;
  цель `pdf` запрещена (нет XeLaTeX/TeX Live, сообщение с подсказкой использовать LibreOffice); на Android/
  не-Windows недоступен.
- `DjvuEngine` (`djvulibre`): `ddjvu.exe`; `probe` через `--help` (код 1 + баннер `DjVu decompression utility`),
  версия `3.5.29`; `convert`: `-format=pdf|tiff <in> <out>`.
- `lib/core/books/`: `BookDocument`/`BookChapter`/`BookAsset` (`toPlainText`, `toMarkdown`, `toHtml`),
  `BookHtml` (HTML→Markdown/TXT: заголовки, списки, цитаты, ссылки, изображения-alt, сущности, удаление
  script/style), `EpubReader` (ZIP + container.xml + OPF spine/manifest, NAV/NCX, главы/изображения/обложка),
  `Fb2Reader` (XML, UTF-8/UTF-16 BOM/windows-1251, секции/эпиграфы/стихи/ссылки, `<binary>` пропускается),
  `BookPdfWriter` (A4, Roboto Regular/Bold через `PdfFonts`, авто-переносы/пагинация).

### 12.3. Структурированные данные, кодировки, переименование

- `lib/core/data/`: `StructuredFormat {json,yaml,xml,csv,tsv,xlsx}`, `StructuredDataCodec`/`StructuredDataConverter`
  (канонические `null/bool/int/double/String/List/Map`, `StructuredDataException`). JSON — `dart:convert`;
  YAML — собственный парсер/сериализатор (block/flow, скаляры с типами, комментарии, `|`/`>`, документ `---`;
  без якорей/алиасов/тегов/нескольких документов); XML — типизированная схема `<data type="…">`, списки `<item>`,
  экранирование и сохранение невалидных XML-имён через `name="…"`; CSV/TSV — строгий RFC 4180 с BOM/CRLF;
  XLSX — чтение `archive`+`xml` (sharedStrings/inlineStr/rich text, числа, bool, cached формулы, несколько
  листов, `sheetName`) и запись через существующий `XlsxWriter` (без стилей/дат/формул).
- `text_encoding.dart`: `TextEncodingKind {utf8,utf8Bom,utf16Le,utf16Be,windows1251,cp866,koi8r,iso88595}`,
  полные таблицы CP1251/CP866/KOI8-R/ISO-8859-5, BOM + эвристика детекции (`detectEncoding`), `decodeBytes`,
  `encodeText(strict)`, `convertBytes`, `normalizeLineEndings`/`convertLineEndingsBytes` (LF/CRLF).
- `rename_template.dart`: `RenameTemplate.{render,plan,apply,transliterate,sanitizeFileName}`; переменные
  `{orig_name}` (без расширения), `{orig_filename}`, `{ext}`/`{orig_ext}`, `{date}`, `{year}`, `{doc_type}`,
  `{counter}`/`{counter:03d}`, `{regex_match}`/`{regex_match:N}`, произвольные `{key}` из metadata, `{{`/`}}`;
  транслитерация ГОСТ 7.79-2000 система Б; санитизация Windows (запрещённые символы, reserved-имена, хвостовые
  точки/пробелы); план с уникальными именами `_2`, `_3`; `apply(dryRun:false)` с откатом при ошибке — вызывается
  из UI только после явного подтверждения.

### 12.4. Почта, контакты, календарь

- `lib/core/mail/`: `EmailAddress`/`EmailAttachment`/`EmailMessage` (`saveAttachments`, санитизация имён);
  `EmlParser`/`parseEmlFile` (RFC 5322: folded-заголовки, encoded-words B/Q, адреса, даты, multipart mixed/
  alternative/related/signed, base64/quoted-printable, filename/filename* RFC 2231/5987, charset UTF-8/ASCII/
  windows-1251/1252/KOI8-R/ISO-8859-1/5/UTF-16); минимальный CFB-ридер (`cfb_reader.dart`) и `MsgParser`
  (свойства MAPI: subject/sender/recipients/body/HTML/headers/attachments, ANSI по codepage); `EmailHtmlParser`
  (безопасный HTML→блоки/текст); `buildEmailPdf` (`pdf` + Roboto Regular/Bold: шапка От/Кому/Копия/Дата/Тема,
  HTML-заголовки/абзацы/списки/ссылки/таблицы строками, plain-текст, список вложений, «Стр. N из M»).
- `lib/core/comm/vcf_ics.dart`: `VcfParser` (FN/N/ORG/TITLE/TEL/EMAIL/ADR/BDAY/NOTE/URL, folded строки, QP,
  несколько карточек) и `IcsParser` (VEVENT: SUMMARY/DTSTART/DTEND/LOCATION/DESCRIPTION/ORGANIZER/ATTENDEE/UID/
  RRULE/CATEGORIES; VTIMEZONE пропускается); `toCsv` (UTF-8 BOM) и `toXlsxBytes` (листы «Контакты»/«События»).

### 12.5. Медиа (FFmpeg) и архивы (7-Zip)

- `lib/engines/media/`: `MediaEngine implements ProcessingEngineAdapter` (`isInstalled`, `probeMedia(File)` —
  не `probe(File)` из-за конфликта с health-check `probe()`, `convert`, `extractAudio(codec:)`, `trim`,
  `normalizeLoudness`, `compressToSize`, `extractFrames`, `extractCover`), `MediaProbe`/`MediaStreamInfo`/
  `MediaCompressResult`, `parseFfprobeJson`; `FfmpegMediaEngine` (`ffmpeg`/`ffprobe` из `SidecarPaths`).
  `ffmpeg_arguments.dart`: `MediaTargetSpec.parse` (псевдо-кодеки `h264/h265/av1` в имени цели, `3cx.wav`, `h266` →
  ошибка об отсутствии libx266), рецепты ConvertX (аудио-обложки для m4a/m4b/mp3/flac/ogg, `-vn` для wav/aac/
  3cx.wav, `-an` для кадров из аудио, ico ≤256, `3cx.wav` pcm_s16le 8 кГц mono), 2-pass libx264 до целевого веса
  (расчёт битрейта из duration, вычитание аудио/контейнера, до 3 попыток, очистка passlog в `finally`), stream-copy
  trim (`-ss -i -t -c copy -avoid_negative_ts make_zero`) и точное перекодирование, EBU R128 (`loudnorm`),
  извлечение кадров/обложки; промежуточные файлы — временный `.<name>.of_part_*` с атомарной подменой target.
- `lib/engines/archive/`: `ArchiveEngine implements ProcessingEngineAdapter` (`listArchive`, `list`, `create`,
  `extract`, `test`), `ArchiveFormat {zip, sevenZip, tar, gzip, bzip2, xz}`, `ArchiveEntryInfo`/`ArchiveListResult`/
  `ArchiveCreateOptions`/`ArchiveCreateResult`, исключения `ArchiveException/ArchiveCorruptedException/
ArchivePasswordException/ArchivePathException`; `SevenZipEngine` (`7za` 9.20, Windows): `-sccUTF-8`, пустой `-p`
  для list/extract/test, ZIP AES-256 `-mem=AES256`, 7z AES-256 + `-mhe=on`, многотомность `-v<bytes>b` с возвратом
  реальных `.001/.002/...`, проверка путей (path traversal/абсолютные/симлинки отклоняются, проверка канонического
  вхождения в outputDir), пароль вычищается из сообщений; ZSTD/RAR не поддерживаются установленным `7za 9.20`.
- `lib/engines/speech/whisper_engine.dart`: `WhisperEngine` (`whisper-cli.exe` + `models/whisper/
ggml-small-q5_1.bin`, override `OMNIFORGE_WHISPER_MODEL`), `WhisperOptions` (язык, потоки, translate, txt/srt/vtt,
  модель, таймаут), `WhisperResult`/`WhisperSegment`; всегда `-osrt` + `-pp`, парсинг SRT/прогресса, временный
  каталог удаляется; версия `1.9.6` (сборка b5907); Windows-only sidecar.

### 12.6. XLSX Diff/Merge и Mail Merge

- `lib/core/spreadsheet/`: `XlsxWorkbook.read/readBytes` (sharedStrings/inlineStr/rich text/numbers/bool/cached
  formulas/ошибки как строки/даты как строки; стили/формулы не вычисляются), `XlsxDiff.compare` (позиционное
  сравнение листов/ячеек: added/removed/changed; числа математически `1 == 1.0`, строки точно; отчёт XLSX
  «Изменения»/«Сводка» + CSV), `XlsxMerger.merge` (стратегии `appendRows` — выравнивание по заголовкам,
  `separateSheets` — уникальные имена листов, `replace` — замена содержимого), `MailMerge.run` (XLSX строки +
  DOCX-шаблон: ZIP `word/document.xml`, header/footer/footnotes/endnotes; плейсхолдеры `{{Колонка}}`/`{Колонка}`
  с пробелами, склейка `<w:t>`-ранов в абзаце, XML-экранирование, уникальные имена, неизвестные плейсхолдеры
  остаются с предупреждениями).

### 12.7. Задания, провайдеры и UI

- `lib/core/providers.dart`: `libreOfficeEngineProvider`, `pandocEngineProvider`, `djvuEngineProvider`
  (`DocumentConvertEngine`), `mediaEngineProvider` (`MediaEngine`), `archiveEngineProvider` (`ArchiveEngine`),
  `whisperEngineProvider` (`WhisperEngine`); включены в `engineRegistryProvider` вместо generic sidecar-спек
  (`rapidocr`, `ffmpeg`, `7zip`, `pandoc`, `djvulibre`, `whisper`) + `libreoffice`; `registerStage5JobHandlers`
  вызывается в `jobQueueProvider`.
- `lib/features/convert/document_tools_screen.dart` («Документы и данные», 8 режимов): универсальная конвертация
  по реестру (пересечение целей выбранных файлов, проверка доступности первого доступного маршрута, баннер
  недоступного конвертера), почта EML/MSG, VCF/ICS, перекодировка/переводы строк, шаблонное переименование с
  предпросмотром/конфликтами/подтверждением, Mail Merge, XLSX Diff и Merge.
- `lib/features/media_tools/media_tools_screen.dart` («Медиа», 8 режимов): конвертация по медиа-реестру,
  извлечение аудио, trim (HH:MM:SS или секунды, stream copy), нормализация громкости, сжатие до размера,
  кадры/обложка, транскрибация whisper с выбором языка/потоков/форматов; баннеры доступности FFmpeg/Whisper.
- `lib/features/archive_tools/archive_tools_screen.dart` («Архивы», 3 режима): создание (формат/сжатие/пароль/
  шифрование заголовков 7z/тома/папки), распаковка, просмотр содержимого через `listArchive` (формат/записи/
  размеры/шифрование, первые 200 записей).
- Хаб «Инструменты»: карточки «Медиа», «Архивы», «Документы и данные»; l10n ru/en (~214 новых ключей на язык,
  паритет проверяется тестом); все экраны — Material 3, адаптивные `ListView`/`Wrap`, снекбары через
  `removeCurrentSnackBar`, статичные индикаторы ожидания, кнопки 48 dp.

### 12.8. Ограничения и осознанные решения этапа 5

- **LibreOffice:** локально не установлен — адаптер, фильтры, изолированный профиль, ошибки/очистка проверены
  unit/fake-тестами; реальная конвертация офисных форматов в PDF остаётся `BLOCKED` до установки
  `engines/LibreOfficePortable` (или `OMNIFORGE_SOFFICE`/PATH). На Linux CI/Android движок недоступен; Pandoc
  покрывает docx/odt/rtf → md/html/txt/json, книги/разметку.
- **Книги:** EPUB/FB2 → Markdown/TXT/HTML/PDF; вложения EPUB в пакет не извлекаются; MOBI/AZW3 (KF8) и Calibre не
  поддерживаются (осознанно не добавлялись); DjVu — только probe/аргументы и `ddjvu -format=pdf|tiff` (реальная
  конвертация без DjVu-фикстуры не запускалась).
- **Данные:** YAML — подмножество без якорей/тегов/нескольких документов; XML — собственная типизированная схема
  (совместимый простой XML читается, но список — при повторе ≥2 или `type="array"`); CSV/TSV строгие RFC 4180;
  XLSX-ридер не вычисляет формулы/даты/стили; при экспорте XLSX стили/формулы/ширины не сохраняются.
- **Кодировки/имена:** KOI8-R не содержит `№` (→ `?`, strict → ошибка); детекция однобайтовых кодировок —
  эвристика; транслитерация — ГОСТ 7.79-2000 система Б; переименование in-place по подтверждению, с откатом при
  ошибке.
- **Почта:** EML — полный MIME-разбор; MSG — CFB-ридер и MAPI-свойства, проверено на синтетическом CFB, реальный
  Outlook-файл не проверялся; RTF-тело и встроенные MSG-вложения (`AttachMethod=5`) пропускаются; HTML→PDF — без
  изображений/CSS/интерактивных ссылок.
- **Медиа:** `libx266`/H.266 и `libvvenc` не заявляются (ошибка с пояснением); AV1-псевдо-цель покрыта
  тестами аргументов (реальное кодирование в тестах — h264/h265/3cx/аудио); 2-pass `compressToSize` работает для
  mp4/mov/mkv/m4v (libx264+aac) и аудио mp3/m4a/m4b/aac/ogg/oga/opus; lossless/3cx — ошибка; trim stream copy
  зависит от ключевых кадров (точность обеспечивается перекодированием); качество/скорость на больших файлах не
  профилировались.
- **Архивы:** `7za 9.20` не поддерживает ZSTD и RAR-форматы в нашем контракте (пути `.zst/.zstd` отклоняются);
  многотомность только ZIP/7Z, gzip/bzip2/xz — только один файл; пароль передаётся 7-Zip CLI аргументом `-p`
  (вычищается из логов/ошибок; в системе процессов может быть виден кратковременно); симлинки в архивах
  отклоняются.
- **Whisper:** Windows-only sidecar; модель `ggml-small-q5_1.bin` (~190 МБ) не коммитится; реальный smoke 1 с WAV
  ~8,8 с локально, качество текста/тихая тишина (галлюцинации) не оценивались; длинные файлы — по таймауту 30 мин.
- **XLSX Diff/Merge/Mail Merge:** Diff позиционный (вставка строки даёт каскад изменений), листы по точному
  имени; Merge не сохраняет стили/формулы; Mail Merge только DOCX (PDF-результат не генерируется), в абзацах с
  плейсхолдерами все `<w:t>`-раны сворачиваются в первый; качество открытия в Microsoft Word не проверялось
  (проверено ZIP/XML).
- **Android:** чистый Dart (данные/кодировки/книги EPUB/FB2/почта/контакты/spreadsheet/mail merge/переименование)
  работает; sidecar-движки LibreOffice/Pandoc/DjVuLibre/FFmpeg/7-Zip/Whisper на Android недоступны — UI показывает
  баннеры и блокирует запуск (честное ограничение платформы, runtime на устройстве не проверялся).

## 13. Этап 6 — конструктор пайплайнов, горячие папки и системная интеграция

### 13.1. Граф пайплайна и каталог операций

- `lib/core/pipeline/pipeline_catalog.dart` — декларативный каталог из 32 операций пяти типов узлов (`input`,
  `transform`, `intelligent`, `condition`, `output`): входы `input.files`/`input.directory`; OCR (`ocr.recognize`,
  `ocr.searchablePdf`, `ocr.tables`, `ocr.requisites`); `convert.file`, `text.encoding`; изображения
  (`image.toSize`, `image.resize`, `image.convert`, `image.preprocess`, `image.stripMetadata`); PDF (`pdf.compress`,
  `pdf.toPdfA`, `pdf.redact`, `pdf.encrypt`, `pdf.sanitizeMetadata`, `pdf.linearize`); архивы (`archive.create`,
  `archive.extract`); медиа (`media.compress`, `media.extractAudio`, `media.normalize`); `speech.transcribe`;
  условия (`condition.fileSize`, `condition.extensionIn`, `condition.nameMatches`, `condition.variableEquals`,
  `condition.hasTextLayer`); выходы `output.save` и `output.manifest` (sidecar `<файл>.omniforge.json` по контракту
  `INTEGRATION_API.md`). Описание операции — `PipelineOperationSpec` с параметрами `PipelineParamSpec`
  (`string`/`text`/`int`/`double`/`bool`/`enum`, значения по умолчанию, min/max, обязательность) и `jobKind`.
  Мультифайловые операции (`pdf.merge`, `spreadsheet.merge`, `image.stitch`, `spreadsheet.mailMerge`) в граф не
  входят и запускаются отдельными заданиями/UI.
- `PipelineGraph`/`PipelineNode`/`PipelineEdge` — JSON-модель (`graph_json` таблицы `pipelines`), связи с меткой
  `true`/`false` для ветвлений условия; `PipelineValidator.validate` проверяет дубли id, петли, разрыв связей,
  достижимость выходов, обязательные параметры и диапазоны; `PipelineTemplates.all` — 5 готовых шаблонов:
  `ocr-searchable-pdf`, `pdf-compress-5mb`, `convert-to-pdfa`, `archive-zip`, `transcribe-txt-srt`.
- `PipelineExecutor` (`lib/core/pipeline/pipeline_executor.dart`) исполняет граф поверх `JobQueueService.runInline`:
  каждый узел вызывает зарегистрированный обработчик задания (`ocr.*`, `convert.file`, `image.*`, `pdf.*`,
  `archive.*`, `media.*`, `speech.transcribe`) в изолированном временном каталоге, условия выбирают ветку,
  `output.save` коммитит результаты в `outputDir` через `TempFileManager.commitFile` (SHA-256 + атомарный перенос),
  `output.manifest` пишет `.omniforge.json`; прогресс/журнал/метрики (`processed_inputs`, `failed_inputs`,
  `skipped_inputs`, `nodes`, `duration_ms`, `outputs_count`, `errors_count`) транслируются в очередь. Ошибка одного
  входа пакета не прерывает остальные, пока есть успешные; `stopOnError` останавливает пакет после первой ошибки.
- Задание `pipeline.run` (`lib/features/pipelines/pipeline_jobs.dart`; регистрируется
  `registerPipelineJobHandlers(queue, pdfEngine: ...)` в `jobQueueProvider`): вход `pipelineId` (имеет приоритет)
  или `graph` (JSON/Map для запуска без сохранения), `inputs`/`inputPaths`/`source`, обязательный `outputDir`,
  `variables`, `baseDir`, `stopOnError`. Если не обработан ни один вход и есть ошибки — задание завершается ошибкой.
- Drift schema v2: таблицы `pipelines` (`savePipeline`, `pipelineById`, `listPipelines`, `deletePipeline`,
  `setPipelineFavorite`, `favoritePipelines(limit: 5)`) и `watch_folders` (`upsertWatchFolder`, `listWatchFolders`,
  `deleteWatchFolder`), `jobStatistics()` (`lib/core/jobs/job_statistics.dart`: done/failed/cancelled/queued/running,
  суммарные вход/выход/экономия, средние длительность и скорость, success rate).

### 13.2. UI пайплайнов, статистика и задачи

- `lib/features/pipelines/pipelines_screen.dart` (карточка «Пайплайны» в хабе «Инструменты»): список сохранённых
  пайплайнов с поиском, избранным (звезда), созданием/редактированием/удалением (с подтверждением), запуском и
  разделом шаблонов (`PipelineTemplates.all` → уникальные id/имя, сохранение в БД). Состояния загрузки/ошибки с
  «Повторить»/пустое с подсказкой; кнопки ≥ 48 dp, статичные индикаторы ожидания.
- `PipelineEditorScreen` (`pipeline_editor_screen.dart`) — визуальный конструктор графа: прокручиваемая canvas с
  карточками узлов и рёбрами (`CustomPainter`, подписи `true`/`false`), перетаскивание узлов, добавление/удаление
  узлов и связей (с запретом петель и дублей), инспектор с динамической формой по `PipelineParamSpec`,
  проверка `PipelineValidator.validate` с показом ошибок и сохранение в БД; запуск — `PipelineRunDialog`
  (`pipeline_run_dialog.dart`, `initialRunFiles`/`initialRunOutputDir` для тестов/переходов): входы, каталог
  результатов, постановка `pipeline.run`, снекбар с действием «Открыть задачи».
- `JobStatsHeader` (`lib/features/jobs/job_stats_header.dart`) в «Задачах»: плитки статистики из
  `jobStatistics()` (обработано/всего/с ошибкой/отменено/в очереди, байты, средние длительность и скорость,
  успешность, пауза), ручное обновление и автоинвалидация при изменениях списка задач/очереди.

### 13.3. Горячие папки (Watch Folders)

- `WatchFolderService` (`lib/core/watch/watch_folder_service.dart`) и `watchFolderServiceProvider`
  (`watch_folder_providers.dart`): для каждого включённого правила (`watch_folders`: `sourceDir`, `destDir`,
  `pipelineId`, `extensionFilter`, `settleMs`, `enabled`, `lastEventAt`) рекурсивно наблюдает `sourceDir`,
  применяет фильтр расширений, debounce по стабилизации размера/времени (`settleMs`, 100…60000 мс), игнорирует
  `destDir` и `.omniforge`, ставит `pipeline.run` (`pipelineId`, `inputs: [path]`, `source`, `outputDir: destDir`,
  `watchFolderId`) и обновляет `lastEventAt`. Статусы/ошибки правил доступны через `statuses`/`statusFor`/`lastError`;
  операции сериализованы, `reload()` пересоздаёт наблюдатели после CRUD, `dispose()` закрывает watcher'ы и таймеры.
- `WatchFoldersSection` (`lib/features/settings/watch_folders_section.dart`) в настройках: CRUD правил
  (`WatchFolderDialog`, выбор папок через FilePicker, dropdown пайплайна, фильтр `*`, `settleMs`), переключатель
  `enabled`, вывод статусов/ошибок сервиса, `reload()` после изменений; при отсутствии правил сервис не поднимается.
  `.omniforge.json` формируется узлом `output.manifest` пайплайна (или реквизитами OCR).

### 13.4. Профиль `.omniforge-config.json`

- `ProfileCodec` (`lib/core/config/profile_codec.dart`): экспорт/импорт `format: omniforge-profile`, `version: 1`
  (настройки, пайплайны, профили сжатия, горячие папки) с атомарной записью `writeProfileFile`. Ключи настроек с
  `secret`/`token`/`password`/`passwd`/`pin`/`key`/`biometric`/`credential`/`salt`/`hash` и значения `ENC:`
  исключаются при экспорте и пропускаются с предупреждениями при импорте; префиксы `api.*`/`integration.*`/
  `security.*`/`update.*` (включая `api.webhooks`) не экспортируются и не импортируются даже по whitelist; защищённые
  карточки и журналы не переносятся. Импорт возвращает `ProfileImportResult` (счётчики + предупреждения), `overwriteExisting` управляет
  заменой записей с совпадающими id; `watch_folder` с несуществующим `pipeline_id` пропускается без FK-ошибки.
- `ProfileSection` (`lib/features/settings/profile_section.dart`) в настройках: экспорт через
  `ProfileCodec.encodeProfile` + `FilePicker.saveFile` (имя `omniforge-<timestamp>.omniforge-config.json`), импорт
  с подтверждением, ограничением 8 МБ, показом результата/предупреждений; после импорта инвалидируются
  `settingsProvider`/`apiServerControllerProvider` и перезагружается `watchFolderServiceProvider`. Для тестов
  предусмотрены колбэки `saveFile`/`pickFile`.

### 13.5. Системная интеграция

- **Windows:** `windows/runner/shell_integration.{h,cpp}` + `lib/platform/windows_shell.dart` (канал
  `com.thodstein.omniforge/windows_shell`): запись `HKCU\Software\Classes\*\shell\OmniForge` (каскад с командой
  `--pipeline "<id>" "%1"`, топ-5 избранных пайплайнов, без прав администратора, `SHChangeNotify`), системный трей
  (иконка/меню «Показать OmniForge»/«Выход», сворачивание при закрытии по настройке, скрытие при
  `integration.tray=true`); `IntegrationSection` настроек (`IntegrationKeys.contextMenu`, `IntegrationKeys.tray`)
  управляет регистрацией и показывает русские ошибки; `IntegrationBootstrap` восстанавливает трей/меню при старте
  только при сохранённых `true`. Ограничение: одна копия приложения не форсируется (без single-instance mutex),
  drag-and-drop на иконку трея и Win11 top-меню не реализованы.
- **Android:** `ForegroundService.kt` (тип `dataSync`, канал `com.thodstein.omniforge/foreground`, методы
  `ping`/`start`/`update`/`stop`/`takeOpenScanner`, событие `onOpenScanner`), `NotificationState.kt` (прогресс
  очереди), `ScannerTileService.kt` (Quick Settings Tile «Сканер OCR», `ACTION_OPEN_SCANNER`), `MainActivity`
  (каналы `com.thodstein.omniforge/external` и `com.thodstein.omniforge/provider`), `AndroidForegroundService` в
  `lib/platform/android_foreground_service.dart`; `IntegrationBootstrap` синхронизирует FGS с очередью
  (`start`/`update`/`stop` по `runningCount`/`pendingCount`) и по `openScanner` открывает `ScannerScreen`.
  Runtime-smoke на устройстве/эмуляторе — `BLOCKED` (проверены JVM/Dart-тесты и компиляция).

### 13.6. Ограничения этапа 6

- Мультифайловые операции, ветвления по нескольким входам и параллельное исполнение узлов внутри одного пайплайна
  не поддерживаются (узлы выполняются последовательно для каждого входа; ветвление — по условиям с метками
  `true`/`false`).
- Позиции узлов на canvas локальны для редактора (в `graph_json` не сохраняются); drag-жесты мышью покрыты
  реализацией, но не автоматизированы в widget-тестах.
- `WatchFolderService` использует `Directory.watch` (рекурсивно); на сетевых/экзотических ФС события могут
  теряться (для надёжности можно пересканировать правила через `reload()`); runtime-проверка выполнена на
  временных каталогах локально, Windows-уведомления контекстного меню/трея и Android FGS/плитка — `BLOCKED`.
- Профиль не переносит секреты, ключи, PIN, защищённые карточки, журналы, кэши, настройки обновлений и токен API
  (он хранится в KeyStore); шаблоны переименования не сохраняются в БД как отдельные сущности (вводятся в форме).

## 14. Этап 7 — интеграционный слой, стресс-тесты и релиз

### 14.1. Локальный REST/WebSocket API

- `lib/integration/api/` реализован на `dart:io` (`HttpServer`, `WebSocketTransformer`) без внешних зависимостей
  (`shelf` не добавлялся): `ApiConfig` (loopback `127.0.0.1:48920` по умолчанию; `allowLan` → `0.0.0.0`, требует
  непустой токен; порт 0…65535; `generateApiToken()` ≥ 256 бит), `ApiModels` (ошибки `ApiHttpException`),
  `LocalApiServer` (`start`/`stop`/`port`/`loopbackUrl`/`lanUrls`).
- Аутентификация: `GET /api/v1/health` открыт; для остальных эндпоинтов при заданном токене (а также в LAN-режиме,
  где непустой токен обязателен по `ApiConfig`) требуется `Authorization: Bearer <token>` или `X-API-Token`;
  `ApiServerController` всегда передаёт сохранённый токен, поэтому в приложении авторизация действует и на
  loopback. Запросы пишутся в `audit_logs` (`interface='REST'`), тело ограничено `maxBodyBytes` (1 МиБ), пути
  проверяются `PathGuard`/`allowedRoots` при наличии.
- Эндпоинты: `GET /api/v1/health`, `GET /api/v1/presets`, `GET /api/v1/search`, `POST /api/v1/jobs/ocr`,
  `/jobs/convert`, `/jobs/pipeline/<id|name>`, `/jobs/diff`, `/jobs/redact`, `/jobs/transcribe`, `/jobs/mail-merge`,
  `/jobs/verify-signature`, `/jobs/merge` (несколько PDF → `pdf.merge`), `/jobs/compress` (только PDF →
  `pdf.compress`; `max_size_bytes`/`target_size_kb`, `preset` `screen|office|ebook|print|prepress`,
  `jpeg_quality`, `dpi`, `bitonal_optimize`, `linearize`), `POST /api/v1/lan-drop/share`,
  `GET /api/v1/jobs/<job_id>`, `WS /api/v1/events` (снимки состояния по таймеру `eventPollInterval`). Все
  job-эндпоинты ставят задания в `JobQueueService`; ошибки валидации → JSON-ошибка с кодом
  400/401/403/404/405/409/413/422 (часть проверок `diff`/`redact`/`transcribe`/`verify-signature` — в обработчиках).
- `ApiServerController`/`apiServerControllerProvider` (`api_providers.dart`): настройки `api.enabled`,
  `api.allowLan`, `api.port` в `app_settings`, токен только в `KeyStore` (`omniforge.api.token`, при отсутствии
  генерируется; не логируется), последовательный перезапуск сервера при изменении конфигурации, сохранение ошибок
  bind в состоянии, `onDispose → stop()`, `lanDropShareHandler` для `/api/v1/lan-drop/share`. UI
  `ApiSection` (`lib/features/settings/api_section.dart`) — статус/адреса/порт/переключатели/токен
  (SelectableText, копирование, регенерация с подтверждением)/обновление; предупреждение об отсутствии TLS.

### 14.2. CLI `omniforge-cli`

- Чистый Dart (`lib/integration/cli/`): `omniforge_cli.dart` (парсер аргументов, команды, опрос заданий, вывод),
  `cli_api_client.dart` (HTTP-транспорт `dart:io HttpClient`, таймауты, Bearer только при заданном токене,
  закрытие в `finally`), `cli_size_parser.dart` (`B/KB/MB/GB`, `KiB/MiB/GiB`, запятая/точка). Точки входа:
  `bin/omniforge_cli.dart` и `tool/omniforge_cli_entry.dart` — обёртка для `dart compile exe` (в корневом
  Flutter-пакете `bin/` активирует build hooks `sqlite3`/`objective_c`, из-за чего компиляция из `bin/` падает;
  `tool/` не активирует hooks, CLI использует только `dart:*`).
- Команды: `health`, `search`, `ocr`, `convert`, `compress`, `merge`, `pipeline`, `transcribe`, `diff`, `redact`,
  `mail-merge`, `verify-signature` (алиас `verify-sig`); флаги `--json`, `--api-url`/`OMNIFORGE_API_URL`,
  `--token`/`OMNIFORGE_API_TOKEN`, `--async`, `--timeout <сек>`, `--help`, `--version`. Коды выхода:
  `0` успех, `1` сеть/IO/недоступен API, `2` задание failed/cancelled или 409/5xx, `3` таймаут ожидания,
  `4` ошибка аргументов/HTTP 400/401/403/404/405/413/422. В `--json` режиме печатается одна строка JSON
  (ошибки — конверт `{"ok":false,"error":{"code":...,"message":"..."}}`), токен не выводится; LAN-URL без токена
  отклоняется до подключения. Сборка: `dart compile exe tool/omniforge_cli_entry.dart -o build/omniforge-cli.exe`
  (7,0 МБ), упаковывается в Windows ZIP, установщик и CI (шаг `Build omniforge-cli.exe`).

### 14.3. Instant LAN Drop и Safe Preview

- `LanDropService`/`LanDropSession` (`lib/integration/lan_drop/lan_drop_service.dart`): одноразовая раздача файлов
  по локальной сети — случайный токен (≥ 256 бит), TTL (по умолчанию 10 мин), лимит скачиваний (по умолчанию 1),
  `HttpServer` на LAN/loopback, `GET /d/<token>` (файл или список), `GET /s/<token>` (landing), отмена/истечение
  сессии, без TLS (только доверенная сеть). `QrCodec.encodePng` формирует QR `qrPayload`; `showLanDropDialog`
  (`lib/features/lan_drop/lan_drop_dialog.dart`) показывает файлы/ссылки/QR/срок/лимит, копирует ссылку, отменяет
  сессию при закрытии; в «Задачах» кнопка отправки доступна для `done`-задач с непустыми `outputs`.
- `SafePreviewService` (`lib/core/preview/safe_preview_service.dart`) и `SafePreviewScreen`
  (`lib/features/preview/safe_preview_screen.dart`): PDF рендерится постранично через `PdfEngine` (PNG → `Image.memory`),
  DOCX разбирается как ZIP/XML текст, EML/MSG — офлайн-парсерами `EmlParser`/`MsgParser` (текст + вложения);
  макросы/скрипты/внешние ссылки/сеть не выполняются, показываются предупреждения и вложения без открытия;
  ошибки/пустой текст/неподдерживаемый формат — понятные состояния; `initialFile` для перехода из других экранов.

### 14.4. Android Intents и ContentProvider

- **Custom Intents:** действия `com.thodstein.omniforge.action.RUN_PIPELINE`, `.CONVERT`, `.OCR` (intent-filter в
  `MainActivity`); extras `pipeline_id`/`pipeline_name`, `input_paths`/`input_path`/`EXTRA_STREAM`/`data`,
  `output_dir`, `target_format`, `output_format`, `languages`; `content://` копируется в `cache/external_inbox/`
  (лимит 200 МиБ, безопасное имя, откат при ошибке), `file://`/пути проверяются, очистка action/extras/кэша.
  `ExternalIntentParser.kt` нормализует вход (до 100 путей/16 языков, ошибки → `BAD_ARGS`), `MainActivity` передаёт
  JSON-событие в Dart через канал `com.thodstein.omniforge/external`; `AndroidExternalIntents.events` слушает его,
  `IntegrationBootstrap` вызывает `dispatchExternalIntent` → постановка `pipeline.run`/`convert.file`/`ocr.*` в
  очередь (`pipeline` по id или точному имени; язык OCR: ru+en/mixed → `mixed`, только en → `english`, иначе
  `cyrillic`; output по умолчанию `appPaths.dataDir/pipeline_outputs` или `defaultOutputDir`).
- **ContentProvider:** `OmniForgeContentProvider` (`com.thodstein.omniforge.provider`, read-only, permission
  `com.thodstein.omniforge.permission.READ_RESULTS`, `exported=true`, `grantUriPermissions=false`) — пути `health`,
  `jobs` (`selection` только `status = ?`, `sortOrder` только `limit=N` 0…500), `jobs/<id>`, `presets`,
  `search?q=...`; `insert/update/delete` → `UnsupportedOperationException`. `MiniJson.kt` — строгий JSON-кодек без
  `org.json`; `ProviderContract.kt` — authorities/пути/колонки/MIME/URI; `ProviderCursorMapper.kt` — нормализация
  строк и JSON-конверта `{"rows":[...]}`. Dart-обработчик через `AndroidContentProviderBridge`
  (канал `com.thodstein.omniforge/provider`) — `handleContentProviderQuery`/`buildProviderRows` в `app_bootstrap.dart`
  (health → `status/version`, jobs/presets/search из Drift); при отсутствии/ошибке Dart — fallback
  `health: not_ready`, остальные — пустой курсор. Runtime smoke через binder — `BLOCKED`.

### 14.5. Bootstrap и запуск

- `lib/features/integration/app_bootstrap.dart`: `parseStartupArgs` (`--pipeline <id|name>`, `--out-dir <dir>`,
  позиционные файлы; Windows runner передаёт аргументы в `main(List<String> args)`), `dispatchStartupPipeline`,
  `dispatchExternalIntent`, `buildProviderRows`/`handleContentProviderQuery`, виджет `IntegrationBootstrap`,
  обёрнутый вокруг `AppShell` в `lib/app.dart` (под `MaterialApp` с `GlobalKey<NavigatorState>`). Шаги изолированы:
  аргументы `--pipeline`, горячие папки (только при наличии включённых правил), восстановление трея/контекстного
  меню (`integration.tray/contextMenu`), авто-старт API при `api.enabled=true`, Android FGS sync и `openScanner`,
  внешние Intents, ContentProvider-мост; ошибки логируются `AppLogger`, не роняя UI; подписки/сервисы
  освобождаются в `dispose`.

### 14.6. Стресс-тесты и аудит

- `test/stress/stress_test.dart` (запуск `OMNIFORGE_STRESS=1 flutter test --no-pub test/stress/stress_test.dart`,
  по умолчанию skipped): 10 000 файлов через `JobQueueService` (создание/постановка/обработка, RSS, 0 ошибок,
  пустой temp) и PDF на 1200 страниц (создание Roboto-шрифтом, `info`/`pageGeometries`/рендер 300 и 600 DPI/
  извлечение текста последней страницы, RSS < 1,5 ГБ). Локальные результаты: 10 000 файлов — 2,2 с создание,
  9,6 с постановка, 31,7 с обработка (~315 файлов/с), RSS 215→265 МБ; PDF 1200 стр. — 852 КБ, `info` 78 мс,
  геометрии 42 мс, рендер 300/600 DPI 165/578 мс, RSS ~290 МБ.
- `test/security/offline_zero_telemetry_audit_test.dart`: статический аудит Zero Telemetry — запрещённые SDK в
  `pubspec.yaml`/`pubspec.lock`, ограничение импортов `package:http` (`providers.dart`, `update_service.dart`),
  `HttpClient(` (только CLI), серверов `HttpServer.bind` (только `LocalApiServer`/`LanDropService`), allowlist
  внешних хостов в `lib/` (зеркала обновлений, loopback, XML-неймспейсы), отсутствие доменов телеметрии в
  `lib`/`android/app/src/main`/`windows/runner`, удаление телеметрии ONNX Runtime и лишних permission в
  `AndroidManifest.xml`. Чистый след проверяется `temp_file_manager_test.dart` (затирание нулями + удаление) и
  `sweepStale`.
- `test/integration/api_extra_jobs_test.dart` (merge/compress) и `test/integration/cli_real_api_e2e_test.dart`
  (реальный CLI ↔ реальный `LocalApiServer` + `JobQueueService`: health/токен, OCR/compress/convert, сбой
  задания → exit 2 и JSON-конверт ошибки).

### 14.7. Релизные сборки

- Windows: `flutter build windows --release` → `build/windows/x64/runner/Release/` (23 файла, ~46 МБ), staging
  `build/windows/package/OmniForge` + `omniforge-cli.exe`; ZIP `OmniForge-windows-x64.zip`; установщик Inno Setup
  (`installer/omniforge.iss`, `AppId` фиксирован, установка per-user `{autopf}\OmniForge` без UAC,
  `PrivilegesRequired=lowest`, ярлыки меню/рабочего стола, `unins000.exe`, русский язык, сжатие lzma2/max,
  `OmniForge-setup-<version>.exe` ~17,6 МБ). CI: шаг `Ensure Inno Setup` (ищет `ISCC.exe` или ставит
  `choco install innosetup`) → `Build Windows installer`; в установщик попадает staging (включая `engines/` и
  `models/`, если `bundle_engines=true` и движки скачаны). Локально проверены сборка, тихая установка, запуск
  приложения/CLI и тихое удаление.
- Android: `flutter build apk --release --split-per-abi` (arm64-v8a, armeabi-v7a, x86_64) + universal APK; CI
  копирует все три split APK (`OmniForge-android-*.apk`) и universal в `dist`; `apksigner verify` проверяет
  подписи. Дополнительно собирается Android App Bundle: `flutter build appbundle --release` →
  `OmniForge-android-universal.aab` (локально 212 568 711 Б; в CI — шаг `flutter build appbundle` с 3 попытками).
- Манифест обновлений (`scripts/generate_update_manifest.mjs`): известные ассеты автообновления — universal,
  arm64, armv7, Windows ZIP; установщик, x86_64 APK и AAB добавляются в `SHA256SUMS.txt`, но не в манифест.

### 14.8. Финальная доводка /max (2026-12-27)

- **LibreOffice runtime.** `scripts/install_libreoffice.ps1` скачивает закреплённый MSI LibreOffice 26.8.4 (SHA-256
  проверяется) и распаковывает административным `msiexec /a` в `engines/LibreOfficePortable` (без прав
  администратора). `LibreOfficeEngine.probe()` исправлен: на Windows используется консольный `soffice.com` (если есть)
  с `--headless --norestore --nolockcheck --nofirststartwizard -env:UserInstallation=<temp> --version` и очисткой
  временного профиля — `soffice.exe --version` без headless мог открыть GUI и зависнуть. Реальный тест
  `office_libreoffice_real_test.dart` конвертирует DOCX→PDF, CSV→XLSX→PDF, PPTX (Pandoc)→PDF.
- **Логи и «Чистый след».** `AppLogger.configureFileLogging` пишет `logs/app.log` с ротацией 5 файлов × 10 МиБ
  (`app.log` + `app.1..4.log`), вызывается в `main.dart`; `AppDatabase` ограничивает `job_logs` (50 000 строк),
  `audit_logs` (5000 строк), LRU-кэш `file_hashes` (5000 записей) и подчищает их при старте/периодически.
  `OmniForgeApp` зарегистрировал `AppLifecycleListener(onExitRequested)` с `sweepStale()` (плюс очистка temp в
  `finally` каждого задания и на холодном старте).
- **API/CLI hardening.** Строгая канонизация пути до auth (двойной слэш, `.`/`..`, `%2F`/`%5C`, `\` → 400;
  устранён обход `POST /api//v1/jobs/pipeline/...`); обязательный allowlist `api.allowedRoots` для всех файловых
  запросов и `output_dir` (пустой allowlist → 403 `path_not_allowed`), настройка в `ApiSection` с выбором каталогов;
  `PathGuard` проверяет канонические пути; `/health` не отдаёт `message`/пути, а `ApiServerController` кэширует
  `probeAll()` (TTL 30 с, single-flight); аудит троттлит 401 по clientIp, различает `REST`/`CLI` (заголовок
  `X-OmniForge-Client: cli`); гонка stop/start закрыта очередью `_stopping`. Контракт API расширен:
  `options.deskew`/`enhance_contrast`/`detect_tables` для OCR, `pdfa_level`/`target_size_kb`/`rasterize_fallback_dpi`
  для convert (PDF/A и compress), `category`/`date_from`/`date_to` для `/search` (category → явная 400),
  `model`/`model_path`/`format(s)` включая `md` для transcribe, `rules.custom_regex` (до 32 regex ≤512 символов,
  `PdfRedactionPlanner.fromCustomPatterns` объединяет пересечения), лимиты размеров шаблонов/подписей. CLI нормализует
  все пути в абсолютные до проверки, поддерживает `--out`, `--stamp-out`, `--model`, `--model-path`, `--threads`,
  `--pdfa-level` (`--to pdfa|pdf/a` → `pdf.toPdfA`), сохраняет коды 0–4.
- **Секреты пайплайнов и профиль.** `PipelineParamSpec.secret` помечает `password`/`userPassword`/`ownerPassword`;
  `PipelineCatalog.redactSecretParamsInGraphJson` маскирует их в `/api/v1/presets`, экспорте профиля и ContentProvider;
  редактор использует `obscureText`. `ProfileCodec.importProfileMap` выполняется в транзакции (откат при ошибке
  любой секции), при импорте пропускаются настройки `api.*`/`integration.*`/`security.*`/`update.*` (с
  предупреждениями); профиль не экспортирует секретные параметры пайплайнов.
- **Android hardening (Kotlin/Dart).** `READ_RESULTS` → `protectionLevel="signature"`;
  `allowBackup=false`/`fullBackupContent=false` + `res/xml/data_extraction_rules.xml`; `POST_NOTIFICATIONS`;
  Intent-парсер принимает `languages` строкой с `,`/`;`/пробел/`+`, legacy-actions `com.omniforge.action.*` и
  `SCAN_DOCUMENT`, legacy-extras (`extra_preset_id`, `extra_stream_list`, `extra_lang`, `extra_output_mode`,
  `extra_return_text`), deep links `omniforge://pipeline/<id|name>?input=…&output=…`, `ACTION_VIEW` файлов
  (PDF/DOC/DOCX/XLS/XLSX/PPT/PPTX/text/image → share-приёмник), только белый список extras с `try/catch Throwable`;
  копирование `content://` в фоне (single-thread executor + main handler), лимиты external 200 МиБ/файл и
  256 МиБ/итого/≤100 файлов, share 128 МиБ/файл и 256 МиБ/итого, очистка `cache/external_inbox/*` старше 24 ч;
  `SCAN_DOCUMENT`/`ACTION_OPEN_SCANNER` → `openScanner`; `stop` FGS через `stopService`, `onTaskRemoved`, typed
  `startForeground(dataSync)`; `takePending` не теряет локальный буфер при ошибке канала; `_applyForeground`
  сериализован цепочкой и корректен при dispose; аудит `INTENT`/`PROVIDER` без путей/query; presets маскируют
  секреты; 170 Kotlin JVM-тестов (19 suites).
- **Безопасность документов.** `lib/core/archive/zip_preflight.dart` проверяет центральный каталог ZIP до
  распаковки (лимит записей/суммарного размера, запрет symlink/ZIP64/шифрования) и читает записи потоковым
  `ZLibDecoder(raw: true)` с жёстким лимитом выхода; используется в `SafePreviewService` (DOCX) и
  `MailMerge._loadDocxTemplate`. `verify-signature` ограничивает detached-подпись/`.p7s` 16 МиБ, шаблон mail-merge
  64 МиБ, таблица 128 МиБ.
- **PDF/конвертация/аудио.** `ConverterIds.pdfText = 'pdf-text'`: маршруты PDF→TXT/MD/HTML через `PdfEngine`
  (`registerStage5JobHandlers(..., pdfEngine: ...)`, подключается из `providers.dart`); задание `pdf.extract`
  (`text`/`tables`/`images`/`attachments`, `password`; `mutool extract` и `qpdf --list-attachments/--show-attachment`
  на Windows с бинарным `ProcessRequest.stdoutFile`, на других платформах text/tables через PdfEngine);
  `PdfTextExport`/`PdfTableExtractor`; N-up 16 (4×4); CSV/TSV Diff/Merge через предконвертацию в XLSX;
  автоиндексация текстовых результатов `convert.file` и `pdf.extract` в FTS5; Whisper автоматически конвертирует
  вход в 16 кГц mono PCM WAV через FFmpeg (`buildWhisperAudioPreparer`/`prepareSpeechWav`), поддерживает `md`,
  `model`/`modelPath`; Quick Capture декодирует QR (`QrCodec`) до OCR.
- **Windows shell.** `WriteContextMenu` создаёт пункты в `OmniForge\shell\<id>` (как требует каскадное меню
  Проводника), очищает `shell` и default-value, не задаёт пустой default; прежний вариант писал пункты не в тот
  подключ. UI/проверка Проводника вручную остаётся `BLOCKED`.
- **Runtime smoke на Android-эмуляторе (AVD `lansync36`, android-36, x86_64, `adb root`).** Проверено на release
  APK: запуск; Custom Intent OCR с `--es languages ru,en` → `ocr.recognize` done (ONNX Runtime Android, confidence
  0.87, 303 символа, 5 реквизитов, FTS doc #1), выходы TXT/MD/`.omniforge.json`; legacy `com.omniforge.action.OCR`
  с `extra_lang=ru`/`extra_output_mode=PLAIN_TEXT`; `CONVERT` CSV→XLSX (`table.xlsx` 2129 Б, converter `data`);
  FGS поднималась на время задания (`isForeground=true`, `types=0x1`) и останавливалась; deep link
  `omniforge://pipeline/missing-preset` обработан без падения с понятной ошибкой в логе; `SCAN_DOCUMENT` доставлен;
  ContentProvider с `signature`-разрешением успешно отвечает helper-приложению, подписанному тем же ключом:
  `health {status: ok, version: 0.1.0}`, `jobs` содержит все задания с `outputs_json`, `presets`/`search` — строки.
  Warning `ForegroundServiceTypeLoggerModule` на `startService`/`stopService` остаётся шумом фреймворка Android 16
  (в `dumpsys` тип `dataSync` установлен). ActivityResult-возврат `extra_return_text` не реализован архитектурно:
  результат доступен через очередь/ContentProvider.
- **CI/релиз:** push `ee84d91` → run
  [52072705254](https://github.com/thodstein/omniforge/actions/runs/52072705254) — success (guards 31 с, Flutter
  3m48s: 1192 passed / 93 skipped, Windows 4m15s, Android 11m41s с AAB, publish 2m10s) → `auto-latest` **build 15**:
  universal APK 239 683 969 Б, arm64 103 924 710 Б, armeabi-v7a 92 012 124 Б, x86_64 115 049 435 Б, AAB
  212 536 775 Б, Windows ZIP 22 561 005 Б, установщик 17 694 172 Б, `SHA256SUMS.txt` 673 Б.
- **Обновлённые ограничения (честно).** Интерактивная работа контекстного меню/трея Windows мышью не проверялась
  (только сборка/юнит-тесты/запуск); Android-эмулятор проверен, но не физическое устройство; LAN API/Drop без TLS;
  `images`/`attachments` в `pdf.extract` только Windows (на Android — text/tables); кастомные ONNX-модели OCR языков
  сверх cyrillic/en/mixed не подключаются через UI; очередь без пошаговой паузы и Isolate-пула; AAB собирается, но
  автообновление по-прежнему использует universal APK. (Универсальное слияние в PDF, scopes-токены и webhooks
  закрыты в проходе 2026-12-28 — см. §14.9.)

### 14.9. Второй проход /max (2026-12-28): локализация, универсальный PDF, scoped-токены и webhooks

- **Язык интерфейса.** `AppSettings.languageCode` (`ui.locale`, `ru`/`en`, нормализация неизвестных значений к
  `ru`) в `settings_controller.dart`; `MaterialApp` получает `Locale(settings.languageCode)`. В
  `SettingsScreen` («Оформление») — `SegmentedButton` с ключом `settings-language`; UI-строки синхронны в
  `strings_ru.dart`/`strings_en.dart` (контроль `test/core/l10n_test.dart`), `app.startupError` локализован.
- **Изображение → PDF.** `lib/core/image/image_pdf.dart` (`ImagePdfWriter.imageBytesToPdf`): декодирование `image`,
  JPEG/PNG встраиваются как есть, остальные форматы перекодируются в PNG, одностраничный A4 с сохранением
  пропорций; ошибки пустого/битого файла → `ImagePdfException`. Зарегистрирован маршрут
  `ConverterIds.imagePdf = 'image-pdf'` (jpg/png/webp/bmp/tiff/gif → pdf, чистый Dart, доступен на Android и
  Windows), диспетчеризация в `convert_jobs.dart`, UI-список и подпись в `document_tools_screen.dart`.
- **Универсальное объединение в PDF.** `pdf.merge` (`pdf_jobs.dart`) принимает PDF и любые форматы, для которых
  реестр конвертаций имеет маршрут → `pdf`: не-PDF конвертируются inline через `queue.runInline('convert.file', ...)`
  во временный каталог `_merge_converted` внутри workspace задания, затем склеиваются движком; в метриках
  `inputs`/`converted`/`pages`, исходники не изменяются. `PdfToolsScreen` в режиме merge разрешает выбор PDF,
  офисных документов, книг, DjVu и изображений; тексты обновлены (`pdf.action.merge` = «Объединить в PDF»).
- **Scope-based токены API.** `lib/integration/api/api_tokens.dart`: `ApiScopes` (`read:presets`, `jobs:ocr`,
  `jobs:redact`, `jobs:all`), `ApiScopedToken` (id, label, token ≥ 32 байт, нормализованные scopes, createdAt),
  JSON-сериализация с отбрасыванием битых записей/дублей, лимит 32 токена. `ApiConfig.scopedTokens` валидирует
  уникальность id/секретов и длину; `resolveScopes` сравнивает все токены за постоянное время (основной токен —
  `jobs:all`). `LocalApiServer` до диспетчеризации проверяет требуемую область (`_requiredScopeFor`): presets →
  `read:presets`, OCR → `jobs:ocr`, redact → `jobs:redact`, остальные файловые/админ-эндпоинты → `jobs:all`; статус
  задания и WS-события доступны любому валидному токену; нехватка прав → `403 insufficient_scope` с записью в
  `audit_logs`. `ApiServerController` хранит scoped-токены в KeyStore (`omniforge.api.scopedTokens`) и
  перезапускает сервер при создании/отзыве. `ApiSection` — список токенов, диалог создания с чекбоксами scope,
  отзыв с подтверждением и QR-диалог (`QrCodec.encodePng`, JSON `{url, token}`) для основного и дополнительных
  токенов (ключами `api-scoped-*` покрыт widget-тест).
- **Локальные webhooks.** `lib/integration/api/webhooks.dart`: `WebhookSubscription` + `validateWebhookUrl`
  (только `http`/`https` на `127.0.0.1`/`::1`/`localhost` с явным портом, без userinfo/фрагмента; редиректы
  запрещены), настройка `api.webhooks` (JSON до 16 подписок, секрет ≥ 8 символов) в SQLCipher-БД; подпись
  `X-OmniForge-Signature: sha256=<HMAC-SHA256(secret, body)>`, событие `X-OmniForge-Event: job.<status>`,
  таймаут 5 с, последовательная доставка, ошибки только логируются. `JobQueueService.terminalJobs` — broadcast-поток
  завершённых заданий (`done`/`failed`/`cancelled`), `WebhookDispatcher` подписан на него и отправляет
  JSON-метаданные (`$schema`, `schema_version 1.0`, `job_id`, `processed_at`, `pipeline_used`, `status`, `kind`,
  `source` только имя/размер, `output`/`outputs`, `metrics`, `bytes_in/out`, без входных секретов). Диспетчер
  стартует в `IntegrationBootstrap` только при наличии сохранённых подписок и при первом сохранении в UI
  `WebhooksSection` (`lib/features/settings/webhooks_section.dart`), чтобы не инициализировать очередь зря.
- **Оценка времени (`estimated_duration_sec`).** Ответы постановки заданий API (`_enqueue` и штамп ЭП)
  возвращают консервативную оценку по типу задания и размеру первого входного файла (`0.5…600` с, шаг 0.1).
- **Профиль.** `ProfileCodec.exportProfile` теперь исключает и заблокированные для импорта префиксы
  `api.*`/`integration.*`/`security.*`/`update.*` (включая секреты webhooks) даже при `extraSettingsWhitelist`.
- **Тесты.** `test/features/settings/settings_controller_test.dart`, `test/features/convert/image_pdf_convert_test.dart`,
  `test/features/pdf_tools/pdf_jobs_test.dart` (не-PDF merge), `test/integration/api_scoped_tokens_test.dart`
  (модель, 401/403/200, аудит), `test/integration/api_controller_test.dart` (создание/отзыв/перезапуск),
  `test/integration/webhooks_test.dart` (валидация, HMAC, реальная доставка, недоступный хост), widget-тесты
  `api_settings_test.dart` (scoped UI + QR + webhooks UI), `profile_codec_test.dart` (запрет экспорта api.*),
  `test/security/offline_zero_telemetry_audit_test.dart` (webhooks в allowlist сетевых клиентов с обоснованием).
- **CI и релиз.** push `60fdd3f` → run
  [52174760174](https://github.com/thodstein/omniforge/actions/runs/52174760174) — success за 12m34s (guards 37 с,
  Flutter 3m46s: `No issues found`, 1210 passed / 94 skipped, Windows 5m07s, Android 10m15s с AAB, publish 1m42s) →
  `auto-latest` **build 16**: universal APK 240 061 085 Б, arm64 104 056 070 Б, armeabi-v7a 92 127 100 Б, x86_64
  115 180 795 Б, AAB 212 793 200 Б, Windows ZIP 22 602 049 Б, установщик 17 728 436 Б, `SHA256SUMS.txt` 673 Б.
- **Оставшиеся ограничения.** LAN API/Drop без TLS; кастомные ONNX-модели OCR сверх cyrillic/en/mixed через UI;
  очередь без пошаговой паузы и Isolate-пула; `pdf.extract` images/attachments только Windows; AAB не используется
  автообновлением; физическое Android-устройство и интерактивный Windows-трей/меню недоступны для проверки;
  `bundle_engines=true` в CI не запускался (скрипт и ветка workflow проверены статически; локальные движки
  собираются стандартным путём).

### 14.10. Третий проход /max (2026-12-29): HTTPS для локального API и single-instance Windows

- **Локальный HTTPS API.** `lib/integration/api/api_tls.dart`: `ApiTlsCertificate` (PEM-сертификат/ключ, SHA-256
  отпечаток DER, SAN, срок) и `generateApiTlsCertificate` (RSA-2048 в `Isolate.run`). Сертификат — собственный
  X.509 v3 билдер на `pointycastle/asn1.dart` + `CryptoUtils.rsaSign` (basic_utils): версия 3, случайный 128-битный
  serial, `sha256WithRSAEncryption`, `CN`/`O`, `UTCTime`, SPKI, расширения `KeyUsage` (digitalSignature +
  keyEncipherment), `ExtendedKeyUsage` (serverAuth), `BasicConstraints` (CA=false), `SubjectAlternativeName` с
  корректными типами: DNS — контекстный тег `0x82`, IP — `0x87` (4/16 байт). Штатный
  `X509Utils.generateSelfSignedCertificate` не используется: его расширения/EC-сертификат BoringSSL отвергает с
  `CANNOT_PARSE_LEAF_CERT`, а IP-SAN он кодирует как DNS. `collectLocalTlsSubjectNames` собирает `localhost`,
  `127.0.0.1`, `::1` и адреса локальных интерфейсов; отпечаток считается по DER.
- **Интеграция TLS.** `ApiSettingKeys.tlsEnabled = 'api.tlsEnabled'` (Drift), `KeyStore`
  `omniforge.api.tlsCertificate` (JSON с PEM/ключом; приватный ключ не логируется и не экспортируется профилем);
  `ApiConfig.securityContext`, `isTls`, `scheme`. `LocalApiServer.start()` использует `HttpServer.bindSecure`, URL
  `loopbackUrl`/`lanUrls` получают схему `https`. `ApiServerController`: `setTlsEnabled`,
  `regenerateTlsCertificate`, `_composeState`/`_ensureTlsCertificate` (автогенерация при отсутствии/истечении,
  SAN по текущим интерфейсам), перезапуск сервера, поля состояния `tlsEnabled`, `tlsFingerprint`,
  `tlsCertificatePem`, `tlsSubjectAltNames`, `tlsNotAfter`. `ApiSection`: переключатель `api-tls-switch`, блок
  отпечатка/SAN/срока, копирование PEM (`api-copy-cert-button`), перегенерация с подтверждением
  (`api-regenerate-cert-button`); QR-диалоги автоматически используют `https`-адрес. `ApiTlsCertificate.toServerContext`
  и `toClientTrustContext` создают `SecurityContext`; CLI получил `--ca-cert <файл>`/`OMNIFORGE_API_CA_CERT` и
  `--insecure` (`omniforge_cli.dart`), проверку HTTPS-URI и явные ошибки сертификата.
- **Single-instance Windows.** `windows/runner/main.cpp`: именованный mutex `Local\OmniForge.SingleInstance`
  (`CreateMutexW`); при `ERROR_ALREADY_EXISTS` второй процесс ищет окно класса `FLUTTER_RUNNER_WIN32_WINDOW`,
  отправляет `WM_COPYDATA` (`dwData = 0x4F463031`, UTF-16 `GetCommandLineW()`, лимит 32 K символов) через
  `SendMessageTimeoutW`, показывает/восстанавливает окно, закрывает mutex и завершается с кодом 0. Первый экземпляр
  обрабатывает `WM_COPYDATA` в `FlutterWindow::MessageHandler` →
  `ShellIntegration::HandleSecondInstanceCommandLine` (`CommandLineToArgvW`, до 64 аргументов, UTF-8) →
  MethodChannel `com.thodstein.omniforge/windows_shell` метод `onStartupArgs`. `WindowsShell.startupArgsEvents`
  транслирует поток `List<String>` (фильтрация пустых/нестроковых, лимит 64); `IntegrationBootstrap` подписывается
  в `_restoreWindowsIntegration` и вызывает `_dispatchStartupArguments(..., source: 'повторный запуск')`
  (отмена подписки в `dispose`). Проверено реальным запуском release exe: второй экземпляр завершился с кодом 0,
  первый продолжил работу, а в `app.log` появилось сообщение Dart-обработчика о полученных аргументах.
- **Тесты.** `test/integration/api_tls_test.dart` (генерация/сериализация/валидация/истёкший сертификат, реальный
  HTTPS handshake + 401/200, CLI `--ca-cert`/env/`--insecure`/недоверенный/отсутствующий сертификат),
  `test/integration/api_controller_test.dart` (включение HTTPS, запросы, перегенерация отпечатка, отключение),
  `test/widget/api_settings_test.dart` (UI-переключатель и отображение сертификата),
  `test/platform/windows_shell_test.dart` (`startupArgsEvents`: фильтрация/лимит/не-Windows),
  `test/features/integration/app_bootstrap_test.dart` (`onStartupArgs` ставит `pipeline.run`).
- **CI и релиз.** push `ba8c233` → run
  [52339755574](https://github.com/thodstein/omniforge/actions/runs/52339755574) — success за 12m26s (guards 29 с,
  Flutter 4m09s: `No issues found`, 1219 passed / 94 skipped, Windows 5m24s, Android 8m52s с AAB и JVM-тестами,
  publish 2m47s) → `auto-latest` **build 17**: universal APK 240 274 077 Б, arm64 104 121 606 Б, armeabi-v7a
  92 209 020 Б, x86_64 115 246 331 Б, AAB 212 996 474 Б, Windows ZIP 22 651 378 Б, установщик 17 757 410 Б,
  `SHA256SUMS.txt` 673 Б. Манифест в `updates`/raw — build 17; CDN-кэш может временно отдавать build 16.
- **Ограничения.** LAN Drop остаётся HTTP (одноразовая передача в доверенной сети); клиенты без доверия к PEM
  должны использовать `--ca-cert` или `--insecure`; кастомные ONNX-модели OCR, пошаговая пауза/Isolate-пул,
  `pdf.extract` images/attachments на Android, AAB-обновления, физическое Android-устройство и интерактивный
  Windows-трей/меню остаются как ранее; `bundle_engines=true` в CI не запускался.

### 14.11. Четвёртый проход /max (2026-12-29): LAN Drop TLS, пауза конвейера, пользовательские OCR-модели

- **Общий TLS для LAN Drop.** `api_tls.dart` перенесён в `lib/core/security/api_tls.dart` (`ApiTlsKeys`:
  `api.tlsEnabled`, `omniforge.api.tlsCertificate`). `LanDropService` принимает `tlsContextLoader`; если API
  HTTPS включён и сертификат действителен, `shareFiles` поднимает `HttpServer.bindSecure` и выдаёт
  `https://<ip>:<port>/d/<token>`/`/s/<token>` в URL и QR; при отключении/перегенерации сертификата
  `invalidateTls()` (вызывается контроллером API) перезапускает LAN Drop на следующем шаге. Провайдер
  `lanDropServiceProvider` читает настройку HTTPS и KeyStore-сертификат без дублирования секретов.
- **Пошаговая пауза очереди.** `JobQueueService.pause/resume` управляется кнопкой «Пауза очереди» /
  «Продолжить очередь» в `JobsScreen` (`jobs-pause-queue-button`; кнопка не инициализирует очередь до нажатия).
  `PipelineExecutor._waitIfQueuePaused()` в начале каждого узла: если очередь на паузе, конвейер ждёт
  (`Completer` + listener очереди и `CancellationToken.whenCancelled`), пишет журнал о паузе/возобновлении,
  не прерывая текущий процесс; отмена во время паузы немедленно бросает `CancelledException`. Тесты:
  `test/core/pipeline_executor_test.dart` (пауза между шагами, отмена на паузе), `test/widget/jobs_stats_test.dart`
  (UI-кнопка).
- **Пользовательские ONNX-модели OCR.** `OcrLanguage.custom` + `OcrOptions.customModelPath/customKeysPath`
  (`validate()` требует оба пути). UI OCR-студии: пункт «Пользовательская ONNX-модель», выбор `.onnx` (PP-OCR rec,
  ≤512 МБ) и `.txt`-словаря (≤10 МБ) через `FilePicker`; файлы копируются в `appData/custom_ocr/` с атомарной
  заменой (исходники не изменяются), имена путей передаются в job input (`customModel`/`customKeys`), проверяется
  наличие/размер при постановке. Windows: `WindowsOcrEngine` создаёт staging-каталог (det/cls из models + rec/keys
  пользователя, filenames `det.onnx`/`cls.onnx`/`rec.onnx`/`keys.txt`), переиспользует его по mtime/size-ключу,
  запускает отдельную `RapidOcrSession` вне стандартного кеша и удаляет каталоги в `dispose`; нормализация
  `auto`. Android: `AndroidOcrEngine` передаёт `language=custom` и пути `customModel`/`customKeys`;
  `OcrLanguage.CUSTOM`, `OcrOptions.custom*`, `OcrController` валидирует аргументы, `OcrPipeline` использует
  пользовательские rec/словарь с базовыми det/cls из store, `OcrModelStore.loadDictionaryFile` читает TXT без
  копирования в assets-store, `OcrEngine.recSession` кеширует custom-сессии по абсолютному пути и закрывает их в
  `close()`. Тесты: `windows_ocr_engine_test.dart` (реальный custom-профиль через staging),
  `android_ocr_engine_test.dart` (аргументы канала и валидация путей), `rapidocr_protocol_test.dart`.
- **CI и релиз.** push `dba471b` → run
  [52364974957](https://github.com/thodstein/omniforge/actions/runs/52364974957) — success за 12m14s (guards 39 с,
  Flutter 3m40s: `No issues found`, 1225 passed / 95 skipped, Windows 5m13s, Android 9m48s с AAB и JVM-тестами,
  publish 2m1s) → `auto-latest` **build 18**: universal APK 240 356 029 Б, arm64 104 121 638 Б, armeabi-v7a
  92 225 436 Б, x86_64 115 311 899 Б, AAB 213 067 099 Б, Windows ZIP 22 672 955 Б, установщик 17 769 013 Б,
  `SHA256SUMS.txt` 673 Б.
- **Ограничения после четвёртого прохода.** Пользовательская модель должна быть совместима с PP-OCR rec
  (вход/выход CTC и словарь); очередь без Isolate-пула; `pdf.extract` images/attachments на Android; AAB не
  используется автообновлением; `bundle_engines=true` в CI не запускался; `extra_return_text` без ActivityResult;
  физическое Android-устройство и интерактивный Windows-трей/меню недоступны; унаследованные ограничения движков
  (ZSTD/RAR, H.266, MOBI/AZW3/KF8, MSG и т.д.).

### 14.12. Пятый проход /max (2026-12-29): Markdown, движки, Android-resources/ActivityResult, Isolate-пул

Пункты этого раздела снимают ограничения из §14.10–14.11 (кроме явно перечисленных в конце).

- **Markdown в обе стороны (чистый Dart).** Добавлены зависимости `markdown ^7.4.0` (BSD-3-Clause) и
  `html ^0.15.6` (MIT); пакет `lib/core/markdown/`:
  `HtmlToMarkdown` (DOM→GFM: заголовки, абзацы, инлайн-форматирование, ссылки/изображения, вложенные списки,
  чекбоксы, цитаты, fenced code с языком, GFM-таблицы с выравниванием/colspan/caption, `dl`, `details/summary`;
  вырезает `script/style/iframe/on*`/`javascript:`), `MarkdownConverter` (в MD: HTML, DOCX, PPTX, XLSX, CSV/TSV,
  JSON/YAML/XML, TXT, EML/MSG, PDF, EPUB/FB2/MOBI/AZW3; из MD: HTML, TXT, PDF, DOCX, PPTX, EPUB 3, FB2, XLSX,
  CSV/TSV), `MarkdownTables` (извлечение/рендер GFM-таблиц, структурированный JSON/YAML/XML → Markdown),
  `DocxToMarkdown`/`PptxToMarkdown` (OOXML ZIP+XML без внешних движков), `MarkdownDocxWriter`, `MarkdownPptxWriter`
  (слайды по `h1`/`h2`, маркеры, таблицы, гиперссылки, `title`-placeholder), `MarkdownEpubWriter`,
  `MarkdownFb2Writer`, `MarkdownPdfWriter` (Roboto: заголовки, списки, цитаты, код, таблицы, ссылки, нумерация
  страниц). `BookHtml._renderTable` теперь выдаёт GFM-разделитель заголовка.
  - `ConversionRegistry`: новые конвертеры `markdown` (чистый Dart) и `libreoffice-md` (LibreOffice →
    промежуточный HTML/XLSX/PPTX → Dart-конвертер для `.doc/.wps/.odp/.ods/...`); маршруты
    `html/docx/pptx/xlsx/csv/tsv/json/yaml/xml/txt/eml/msg → md`, `md → html/txt/pdf/docx/pptx/epub/fb2/xlsx/csv/tsv`;
    Pandoc-маршруты расширены `pptx/xlsx/tsv/txt → md` и `md → pptx`; для `.md` Pandoc пишет `gfm` (pipe-таблицы).
  - `convert.file`: ветка `markdown` (офлоад/ошибки `MarkdownException` → `EngineException`), ветка
    `libreoffice-md` (промежуточные файлы в `workspace/workDir`, реальные тесты `.doc/.ods/.odp`), почта → `md`,
    почтовый `html` теперь собирается `EmailHtmlBuilder.build` (санитизация + вложенные письма); книга
    `md/txt/html` идёт через `OffloadTasks.booksConvert`.
  - UI: почта — вариант «Markdown», подписи конвертеров `markdown`/`libreoffice-md` в ru/en.
- **MOBI/AZW3/KF8.** `lib/core/books/mobi_reader.dart` (`MobiReader.readBytes`): PDB `BOOKMOBI`/`TEXtREAd`,
  MOBI6 (PalmDOC LZ77, несжатый, HUFF/CDIC, trailing entries, EXTH-метаданные/обложка, cp1252/UTF-8/cp1251,
  изображения), KF8/AZW3 (BOUNDARY/FDST/INDX-TAGX skeleton+fragments, pure KF8 и комбинированные файлы с
  fallback на MOBI6), DRM → понятная `BookFormatException`. Маршруты книг расширены
  `mobi/azw3/azw/prc → md/txt/html/pdf`; ветка `book` и `OffloadTasks.booksConvert` используют `MobiReader`.
- **Почта: встроенные MSG/EML и RTF.** `msg_parser.dart`: рекурсивный разбор встроенных MSG
  (`AttachMethod=5`, `__substg1.0_3701000D`, глубина ≤5, бюджет 100, защита от циклов) в `EmailMessage.embeddedMessages`
  с дублированием как `.eml`-вложение (`isEmbeddedMessage`); обобщён поиск подхранилищ CFB. `eml_parser.dart`:
  рекурсивный разбор `message/rfc822`/`message/global` (глубина 5, 8 МиБ, 50 писем). `mail_rtf.dart`:
  MS-OXRTFCP LZFu/MELA + RTF→текст/HTML (абзацы, `\b`/`\i`/`\ul`, `\par`/`\line`/`\tab`, `\uN`/`\'hh`,
  пропуск `\fonttbl/\colortbl/\stylesheet/\info/\pict/\object`), подключён к MSG-телу `0x1009` как fallback.
  `EmailHtmlBuilder.build` и `buildEmailPdf` рендерят вложенные письма (лимиты 5/20) и используют
  `displayAttachments`; `emailMessageToEml` сериализует встроенные письма. Markdown-конвертер письма также
  рекурсивно выводит `embeddedMessages` (≤5, 20). RTF-тело в `EmailMessage.bodyFromRtf`.
- **H.266/VVC и 7-Zip 26.06.** `MediaTargetSpec`/`normalizeVideoCodec`: `h266`, `vvc`, `libx266`, `libvvenc` →
  `libvvenc`; `h266.mp4`/`h266.mkv` в `ConversionRegistry._compositeTargets`/`videoTargets` и `ffmpeg_arguments`;
  для VVC: `-pix_fmt yuv420p10le`, пресеты `faster…slower`/0..4, качество `-qp` 0..63 (без `-crf`); реальные
  тесты кодируют `testsrc` в mp4/mkv и проверяют `ffprobe codec_name=vvc` + декодирование. `fetch_engines.ps1` и
  `engines.lock.json`: 7-Zip 26.06 (`7z2606-x64.exe`, bootstrap `7zr.exe`, `7z.exe`+`7z.dll`, SHA-256).
  `SevenZipEngine`: `7z.exe`+`7z.dll`, версия 26.06, форматы `rar`/`zstd` только чтение (list/extract/test;
  `.zst/.zstd/.tar.zst/.tar.zstd/.tzst`, синтез имён записей, RAR5/симлинки/шифрование/битые архивы, создание
  отклоняется понятной ошибкой); обновлены `engine_registry.dart`, l10n, archive jobs/UI-подсказки.
- **Android `pdf.extract` images/attachments.** `PdfToolsController.kt`: методы `extractImages`, `listAttachments`,
  `extractAttachment` — PDFBox-Android обходит `PDImageXObject` (JPEG passthrough/`image.image` → PNG/JPEG,
  вложенные `PDFormXObject`, дедуп; JPX/ImageMask пропускаются), дерево имён `/EmbeddedFiles` → ключи/имена/размер,
  поток вложения в target с лимитом, отменой и запретом перезаписи исходника. `PdfExtractionService` теперь имеет
  Android-ветку через MethodChannel `com.thodstein.omniforge/pdf_tools` (`isAndroidOverride` для тестов), на
  Android `imagesAvailable/attachmentsAvailable == true`; UI `pdf.extract` на Android получает outputDir по
  умолчанию, подсказка `pdf.extract.hint` синхронизирована ru/en.
- **Android ActivityResult (`extra_return_text`).** `ExternalActionActivity` (exported, `launchMode=standard`,
  прозрачная, без recents) — intent-filter `RUN_PIPELINE/CONVERT/OCR` (+ legacy) перенесён с MainActivity:
  без `callingActivity` просто форвардит intent в MainActivity; при запуске за результатом создаёт `request_id`,
  регистрирует в `ExternalRequestBridge`, передаёт в MainActivity. `ExternalIntentParser`/`ExternalIntent`:
  поля `request_id` и `return_text`, в `ParsedExternalIntent.toJson()`/`ExternalIntent.fromJson`; `MainActivity`
  обрабатывает `completeExternalAction` канала `com.thodstein.omniforge/external`. Dart
  `handleExternalIntentRequest` (app_bootstrap): ставит задания, ждёт `terminalJobs` (таймаут 30 мин), читает
  текст (`.txt`/`.md`), sidecar `.omniforge.json`, выбирает основной output (для OCR — по `output_format`:
  searchable PDF/XLSX/TXT/MD), вызывает `completeExternalAction`. `ExternalResultBuilder` формирует result Intent:
  `extra_extracted_text`, `extra_meta_json`, `EXTRA_STREAM` (`FileProvider` `com.thodstein.omniforge.fileprovider`,
  путь `cache-path result_inbox/`), `FLAG_GRANT_READ_URI_PERMISSION`+`ClipData`, при ошибке `RESULT_CANCELED`+
  `extra_error`; копирование результата в `cache/result_inbox/<requestId>/` (≤512 МиБ), таймаут 10 мин, очистка
  stale-записей. JVM-тесты: `ExternalIntentParserTest`, `ExternalIntentResultTest`, `ManifestContractTest`,
  `PdfToolsControllerTest`/`PdfBoxAndroidIntegrationTest`; Dart: `android_external_intents_test.dart`,
  `app_bootstrap_test.dart`, `pdf_extraction_service_test.dart`, `pdf_extract_jobs_test.dart`.
- **Isolate-пул очереди.** `lib/core/isolate/`: `CpuExecutor` (`run`/`dispose`), `IsolatePool` (ленивые воркеры
  `min(ядра-1, 4)`, idle-timeout 30 с, переиспользование, `TransferableTypedData` ≥64 КиБ, отмена queued/выполняющейся
  задачи с kill+пересозданием воркера, лимит параллельности, `dispose`), `InlineCpuExecutor` (тесты/fake-async),
  `isolate_wire.dart` (упаковка байтов, сериализация/восстановление типизированных исключений),
  `isolate_tasks.dart` (`OffloadTasks`: `structured.convert`, `xlsx.diff`, `xlsx.merge`, `image.pdf`, `image.diff`,
  `email.parse`, `books.convert`, `text.diff`, `pdf.tables`, `printLayout.nup`, `printLayout.booklet`).
  `JobQueueService(cpuExecutor:)` по умолчанию `InlineCpuExecutor` (совместимость тестов), `jobQueueProvider`
  передаёт реальный `IsolatePool` и освобождает его в `onDispose`/`queue.dispose`; `JobRunContext.offloadTask`.
  Подключено: `convert.file` (structured data, книги md/txt/html, email parse, image-pdf),
  `convert_spreadsheet_jobs` (structured/xlsx diff/merge), `pdf_jobs` (text.diff, image.diff, pdf.tables,
  N-up/буклет). Тесты: `isolate_pool_test.dart` (14), `job_queue_test.dart` (+2), `spreadsheet_jobs_pool_test.dart`.
- **Проверки.** Локально: `flutter analyze` — 0 issues; Flutter-тесты — core+security 654, features+integration 312,
  engines 275, widget+platform 177, стресс 2/2; Kotlin `compileReleaseKotlin` + 184 JVM-теста — PASS; Windows
  release — `omniforge.exe` 224 256 Б; guard 6/6, plugin-syntax, prettier — PASS.
- **CI и релиз.** push `115d140` → run
  [52521968393](https://github.com/thodstein/omniforge/actions/runs/52521968393) — success за 14m59s (guards 36 с,
  Flutter 3m58s: `No issues found`, 1321 passed / 99 skipped, Windows 4m04s, Android 11m51s с AAB и JVM-тестами,
  publish 2m28s) → `auto-latest` **build 25**: universal APK 244 484 893 Б, arm64 105 432 450 Б, armeabi-v7a
  93 732 856 Б, x86_64 116 622 711 Б, AAB 216 830 406 Б, Windows ZIP 23 306 314 Б, установщик 18 216 446 Б,
  `SHA256SUMS.txt` 673 Б. Путь: run `52515370367` упал на Linux-only ожидании `7z.exe` (`e45f339`); bundle-run
  `52517375645` вскрыл устаревший SHA-256 изменяемого `latest`-ассета FFmpeg — в `115d140` URL FFmpeg/QPDF/
  ImageMagick/Pandoc/whisper закреплены на immutable-релизах и lock синхронизирован. Повторный
  `bundle_engines=true` run [52522031836](https://github.com/thodstein/omniforge/actions/runs/52522031836) —
  success (Windows x64 11m09s; ZIP с движками 469 699 808 Б, установщик 331 699 913 Б). Так как `gh -f
publish=false` передал строку `'false'`, условие `inputs.publish` посчитало её истиной и run опубликовал
  экспериментальный build 26; условие workflow исправлено (`== true || == 'true'` для publish/bundle_engines),
  `auto-latest` восстановлен на build 25 перезапуском publish-job'а run `52521968393`.
- **Ограничения после пятого прохода.** Android runtime на устройстве/эмуляторе для новых PDFBox-extract и
  ActivityResult не запускался (JVM/Dart-тесты и `compileReleaseKotlin` — PASS), JPX на Android пропускается;
  AAB не используется автообновлением (осознанно); RAR/ZSTD только чтение, `zst` size=0, `.tar.*` в два шага;
  реальные MSG и MOBI/AZW3 не проверялись (синтетические CFB/MOBI6/KF8-фикстуры), DRM/RTF-медиа/KF8 CSS-SVG и
  fixed-layout не поддержаны; Markdown теряет бинарные медиа/сложную вёрстку DOCX/PPTX (текст/таблицы/ссылки
  переносятся), PDF→MD — текстовый экспорт; пользовательская OCR-модель — PP-OCR rec и без Android-инференса на
  устройстве; физическое Android-устройство и интерактивный Windows-трей/меню недоступны; PDF/A — структурный
  экспорт без veraPDF.

### 14.13. Шестой проход /max (2026-12-30): PDF-метаданные/экспорт/flatten, изображения, OCR-раскладка, медиа-опции и UI-кластер

- **PDF-студия.** `PdfEngine` расширен `PdfMetadata`/`PdfMetadataUpdate`, `readMetadata`, `updateMetadata`,
  `flatten`. Windows: `mutool show trailer/Info` + `qpdf` (пароль) для чтения; запись Info+XMP через `mutool run`
  (`newString`, ASCII-entity XMP), удаление вложений `qpdf`, `doc.bake(annots, widgets)` + удаление не-виджет
  аннотаций. Android (`PdfToolsController.kt`): `readMetadata`/`updateMetadata`/`flattenPdf` на PDFBox
  `PDDocumentInformation`/XMP, `PDAcroForm.flatten` + `refreshAppearances`, ручное объединение аннотаций через
  appearance-потоки (BBox/Matrix/Rect); XFA → `UNSUPPORTED`. Задания: `pdf.metadata` (поля Info/XMP, `readOnly`,
  `stripAll`, `removeAttachments`; `*_metadata.pdf` или метрики), `pdf.toImages` (`pages` `1-3,5`/`all`, DPI
  72–600, PNG/JPG, качество, grayscale; `<base>-page-NNN.<ext>`, лимиты 1000 стр./80 Мп, PNG passthrough),
  `pdf.flatten` (`annotations`, `forms`, `removeAnnotations`; `*_flattened.pdf`). UI: режимы «Метаданные документа»,
  «PDF → изображения», «Объединить аннотации и формы»; параметры и секретный `password` — в `PipelineCatalog`.
- **Изображения.** `lib/core/image/image_encoding.dart` (форматы `keep/jpg/png/webp`, качество, `package:image`),
  `image_grid_splitter.dart` (`ImageGridSplitter`: равномерные и процентные доли, клампы без потери пикселей,
  `_split_rR_cC`), `image_adjustments.dart` (`ImageAdjustments`: 14 пресетов + brightness/contrast/saturation/
  gamma/exposure/hue, порядок «пресет → ручные»). `OffloadTasks.imageSplit`/`imageAdjust` в `IsolatePool`
  (`TransferableTypedData`, отмена kill/пересоздание); обработчики `image.split`/`image.adjust` коммитят
  результаты через SHA-256. UI `ImageToolsScreen`: режимы «Разрезать» и «Коррекция и фильтры».
- **OCR.** `OcrTextLayoutMode` (8 режимов Umi-OCR, `auto` → `singlePara`) в `text_layout.dart`: X-Y cut `GapTree`,
  повёрнутые `polygon`, `reflowWithMode`/`layoutGroups`; `MarkdownWriter` учитывает раскладку (колонки, строки,
  fenced-код, без переносов). `ocr_regions.dart`: `OcrIgnoreRegion` (валидация/нормализация 0..1),
  `parseOcrIgnoreRegions` (list/map/JSON-строка), `parseOcrIgnorePercent` 0..40, `buildOcrIgnoreRegions`; фильтр
  блоков в `ocr_jobs.dart` до раскладки, таблиц, реквизитов, FTS и searchable PDF (`ignored_blocks` в метриках).
  Поля `layout`/`ignoreRegions`/`ignoreTopPercent`/`ignoreBottomPercent` — во всех 4 OCR-задачах, каталоге и UI.
- **Конвертер.** `ConversionRegistry`: `ConversionCategory.image`, `ConverterIds.image`, алиас `aif→aiff`,
  маршруты изображений (`jpg/png/webp/bmp/tiff/gif/avif/heic/heif/jxl/ico/tga/ppm/pgm/pbm` → `jpg/png/webp/avif/
tiff/bmp/gif/ico/jxl`), новые медиа-контейнеры (`mts/m2ts/3g2/ogv/wmv/flv/ts/m4v/mpg/mpeg/3gp`, аудио `oga/
aiff/wma/amr`) и AMR-ветка FFmpeg (mono 8 кГц, `libopencore_amrnb`, 5–13 кбит/с). `convert.file`: опции
  изображений (`quality`, `maxWidth`/`maxHeight`, `stripMetadata`, `grayscale`, `autoOrient`) через `ImageEngine`;
  медиа-опции (`videoCodec`, `audioCodec`, `crf`, `preset`, `width`, `height`, `audioBitrateKbps`, `copyVideo`,
  `copyAudio`, `fastStart`, `startSeconds`, `durationSeconds`) с валидацией до FFmpeg. UI:
  `DocumentToolsScreen` (движок изображений и опции), `MediaToolsScreen` (секции Видео/Аудио, кодеки, пресеты,
  CRF, потоки, Fast Start, фрагмент).
- **UI-кластер.** `tool_catalog.dart` (единый реестр инструментов: id/иконка/ru-en-ключи/категория/ключевые
  слова); `ToolsHomeScreen`: поиск, категории-чипы, избранное и недавние в Drift (`ui.favoriteTools`/`ui.recentTools`),
  переход без ожидания записи; `CommandPalette` (`Ctrl+K`, поиск по вкладкам и инструментам, Enter/Esc) и
  `Ctrl+1…4` в `AppShell`; `DashboardScreen`: «Открыть в…» для файлов и блок «Как начать»; `JobsScreen`:
  локализованные виды (`job_kind_labels.dart`), поиск/фильтры, ETA, отмена/повтор, копирование путей/ошибок/логов,
  подтверждение очистки; `PipelineEditorScreen`: PopScope-guard несохранённых изменений + автогенерация id узла;
  `PipelinesScreen`: дублирование пайплайна. Ключи ru/en синхронны (`l10n_test`).
- **Проверки.** `dart format lib test` — 0 изменений; `flutter analyze --no-pub` — 0 issues; `flutter test -j 1`:
  core+security 724, features+integration 339, engines 280, widget+platform 187; стресс 2/2; Kotlin
  `:app:compileReleaseKotlin :app:testDebugUnitTest --max-workers=1 --no-daemon` — `BUILD SUCCESSFUL in 5m37s`,
  187 JVM-тестов (0 failures); Windows release — `omniforge.exe` 224 256 Б (132 с); `of-guard all` 6/6;
  Zero Telemetry аудит разрешает XML-неймспейс `ns.adobe.com` (XMP).
- **CI и релиз.** push `5da36ab` → run
  [52549107813](https://github.com/thodstein/omniforge/actions/runs/52549107813) — success за 15m30s (Guards 37 с,
  Flutter 249 с: `No issues found`, 1428 tests passed / 104 skipped на Linux, Windows 330 с, Android 704 с,
  publish 198 с) → `auto-latest` **build 27** (0.1.0, `released_at` 2026-12-29T15:23:00Z): Windows ZIP
  23 684 189 Б, установщик 18 486 980 Б, universal APK 247 189 005 Б (14 частей), arm64 106 219 634 Б,
  armeabi-v7a 94 798 568 Б, x86_64 117 475 431 Б, AAB 219 223 363 Б; `omniforge_update.json` format 2 build 27
  в `updates`/raw и части в `dist` проверены.
- **Ограничения шестого прохода.** Android PDFBox/XMP/flatten —
  компиляция + JVM-тесты (AcroForm-часть JVM без AFM-ассетов) без устройства; метаданные зашифрованного PDF
  сохраняются без шифрования; XMP-маркеры PDF/A `pdfaid` не сохраняются; Windows-flatten удаляет аннотации без
  appearance; XFA не поддерживается; `pdf.toImages` только PNG/JPG; `image.split/adjust` не переносят EXIF,
  keep-форматы ограничены кодеками `package:image`, анимированные GIF/WebP — пофреймово; `image.split` держит
  фрагменты в памяти (до 20×20); OCR-игнор удаляет блок только целиком, поворот — при polygon; `single_none`/
  `multi_none` склеивают строки разделителем; `ogv`/`mpg` с явным CRF/пресетом ограничены кодеками.

### 14.14. Седьмой проход /max (2026-12-31): компоненты из нашего репозитория, дизайн-система, донор-контент, утилиты и доводка

- **Компоненты (зависимости) из нашего репозитория.** `lib/core/deps/dependency_catalog.dart` — 9 нейтральных
  пакетов (`archive`, `pdf`, `graphics`, `media`, `documents`, `markup`, `djvu`, `ocr`, `speech`) с `engineIds`,
  `assetName`, `requiredFiles`, `applicationPaths`; видимые названия — только через ключи l10n (без сторонних
  брендов). `DependencyManifest` (format 1) проверяет `id`/`version`/`file_name`/`size`/`sha256`/`urls` и
  нормализует относительные пути. `DependencyInstaller` (`lib/core/deps/dependency_installer.dart`) качает
  `dependencies.json` и `of-dep-<id>.zip` только с хостов `DependencyInstaller.allowedHosts`
  (`github.com`, `raw.githubusercontent.com`, `raw.githack.com`, `cdn.jsdelivr.net`, GitHub asset-хосты; по HTTP —
  только loopback), проверяет `Content-Length`, потоковый счётчик размера и SHA-256 chunked-хешем, затем
  распаковывает ZIP во временный каталог и переносит файлы только в `engines/` и `models/`: отказ при
  traversal/абсолютных путях, symlink/не-файлах, неподдерживаемом корне, пустом архиве; пишет маркер
  `.omni-deps/<id>.json`; стадии `manifest → download → verify → extract → done`; `installAll` возвращает
  `installed`/`failures`. `AppConfig.dependencyManifestUrls` — источники `deps`/`deps-latest`; провайдер
  `dependencyInstallerProvider` в `providers.dart` использует `sidecarPathsProvider`. UI —
  `lib/features/settings/engines_section.dart` («Компоненты»): плитки с нейтральными названиями, описанием,
  версиями, статусом, прогрессом/этапами, ошибкой; кнопки «Установить» (`dep-install-<id>`) и «Установить все»
  (`deps-install-all-button`), SnackBar; `engineHealthProvider` инвалидируется после установки. Упаковка и
  публикация — `scripts/pack_dependencies.ps1` (`build/deps/of-dep-<id>.zip` + `dependencies.json`) и
  `.github/workflows/publish-deps.yml` (`workflow_dispatch`: fetch_engines + install_libreoffice + pack →
  Release `deps-latest` + манифест в ветку `deps`). Аудит Zero Telemetry разрешает `dependency_installer.dart` в
  списке HTTP-импортёров (явная кнопка, только наши хосты); регекс URL-хостов проходит, т.к. все шаблоны URL
  сосредоточены в `app_config.dart`.
- **Дизайн-система и UI.** `AppTheme`/`OmniTokens`/`OmniSpace` в `lib/core/theme/app_theme.dart` (светлая/тёмная
  темы, `ThemeExtension`; Montserrat для заголовков, Roboto для текста, шрифты в `assets/fonts/` с
  `DONORS.md`); общие компоненты `lib/core/widgets/omni_components.dart`. Каркас `AppShell` — расширенный rail
  232 px (бренд, палитра `Ctrl+K`, «Локальный режим», версия/сборка), компактный rail и `NavigationBar`; главная
  `DashboardScreen` — hero/CTA, drop-зона, очередь, «Быстрые пресеты» (`FileConverterPresetCatalog` из
  `assets/donor/fileconverter/*.xml` → `convert.file`), «Подборки» (`kToolCollections`), «Совет» (`kDonorTips`),
  «Форматы» (`FormatCatalogSheet` поверх `kFormatFamilies`), «Быстрые инструменты»; `ToolsHomeScreen` —
  подборки/поиск/фильтры; `JobsScreen`/`JobStatsHeader` — `StatusPill`, `formatJobSizeChange`, «Доля экономии»,
  открытие папки результата (`revealJobOutput`); `SettingsScreen` — адаптивная навигация по разделам с якорной
  прокруткой. Контент доноров (`lib/core/content/`): `donor_content.dart`, `fileconverter_presets.dart`,
  `format_catalog.dart`; XML/шрифты — в `assets/` с фиксацией источников.
- **Офлайн-утилиты.** `lib/features/utilities/` — checksum (MD5/SHA-1/SHA-256/SHA-512 текста/файла чанками,
  сравнение hex), QR (генерация PNG, коррекция/масштаб, распознавание, буфер обмена, сохранение), текстовые
  инструменты (статистика/UTF-8 байты, регистр, очистка строк, Base64/URL, swap); зарегистрированы в
  `ToolCatalog` (категория `utilities`) и доступны с главной/хаба.
- **PDF/OCR/медиа/изображения/архивы.** `parsePdfPageRanges` — `End/end/конец` и открытые диапазоны; `pdf.split`
  `bookmarkDepth` 1..6; редактор страниц на `ReorderableListView` + `ReorderableDragStartListener`. `ocr.recognize`
  `docx` → `<base>_ocr.docx` (`MarkdownDocxWriter`, SHA-256, sidecar `docx_file_path`) + `ocr-export-docx`;
  реквизиты (падежи/суффиксы/валюты/НДС). `convert.file`/`MediaEngine` — `frameRate` 1..240 и `sampleRate`
  8000..192000 (`MediaConvertTuningSupport.convertWithTuning`); `ImageEngine` — `kImageResizeModes`, `longSide`/
  `shortSide` (`computeSideResizeTarget`) в ImageMagick/Android/заданиях/UI. `archive.create` `batchPerInput`
  (отдельный архив на элемент, уникальные имена, тома/пароль/заголовки, GZ/BZ2/XZ); `PipelineCatalog` покрывает
  все зарегистрированные job-kind с параметрами/валидаторами/`multiOutput`/`passInputsList`; `pdf.split.bookmarkDepth`
  и `ocr.recognize.docx` добавлены.
- **Локальный API.** `api_multipart.dart` (потоковый `MimeMultipartTransformer`, sanitize имён, лимиты 512 МиБ
  файл / 1 ГиБ запрос, `api_uploads/upl_<uuid>`, очистка после терминального статуса/TTL/ошибки/старта) и
  `api_job_form.dart` (нормализация snake_case, приведение типов, распределение слотов, allowlist `_genericJobKinds`,
  проверка каталогов). Универсальный `POST /api/v1/jobs` (JSON/multipart, scope `jobs:all`), multipart для всех
  job-эндпоинтов; WebSocket-алиасы `JOB_STARTED`/`PROGRESS_UPDATED`/`JOB_COMPLETED`/`JOB_FAILED`/`JOB_CANCELLED`.
- **Проверки седьмого прохода.** `dart format lib test` — 0 изменений (396 файлов); `flutter analyze --no-pub` —
  No issues found; `flutter test --no-pub --no-test-assets -j 1`: core+security 745, engines 283, features 229,
  integration 138, platform 96, widget 108; стресс 2/2 (`OMNIFORGE_STRESS=1`); `flutter build windows --release` —
  `data/app.so` обновлён; `of-guard all` — 6/6. `android/` не менялся — Gradle/Kotlin проверяет CI.
- **Ограничения седьмого прохода.** Публикация `deps-latest`/ветки `deps` — отдельный workflow; без манифеста
  установка компонентов возвращает понятную ошибку источника; пакет `documents` — ~1,6 ГБ распакованного
  LibreOfficePortable. Списочные/объектные параметры `PipelineCatalog` — multiline-строки (конструктор без
  JSON-типов), `passInputsList` передаёт файлы по одному. Android runtime и интерактивный Windows-трей/Explorer —
  `BLOCKED`; ручной визуальный аудит UI не выполнялся (widget-тесты + release-сборка).

### 14.15. Восьмой проход /max (2027-01-01): P0-исправления, донорские пресеты, редизайн рабочего пространства

- **Безопасность и корректность.**
  - `lib/core/pdf/pdf_redaction_planner.dart`: PII и custom-regex редактируют всю строку (bbox строки + padding),
    а не расчётную ширину символа — исключена утечка при пропорциональном шрифте.
  - `lib/core/pdf/pdf_signature_extractor.dart`: полный потоковый скан PDF-объектов без окна ±8 КБ, hex любой длины,
    литеральные строки с экранированием, несколько подписей, разворот `ObjStm` (FlateDecode), резолв `/V`.
  - `lib/core/pdf/pdfa_validator.dart`: структурный разбор каталога/XMP/OutputIntent (без ложных срабатываний по
    строкам контент-потоков), отчёт `structuralOnly/certified:false/warnings`, проверка невстроенных шрифтов;
    `pdf.toPdfA` передаёт `nonEmbeddedFonts`. PDF/A остаётся структурным (не сертификацией ISO/veraPDF).
  - `lib/engines/pdf/windows_pdf_engine.dart`: radio AcroForm через `/AP/N` on-state + `/AS` + `/V`,
    `fillFormWithReport` (`filledFields/unfilledFields/radioFields`, `fields_unfilled` в metrics), чтение XMP и
    слияние при записи с сохранением неизвестных свойств и `pdfaid:*`, `nonEmbeddedFonts`.
  - Android (`PdfToolsController.kt`): `linearize` — честная ошибка `UNSUPPORTED` (PDFBox не линеаризует),
    `compressOnce` больше не удаляет Info/XMP/вложения, radio заполняются по export value с ошибкой при
    невозможности, `updateMetadata` сливает XMP DOM с сохранением `pdfaid`; `NativeImageProcessor.kt` — без
    молчаливого даунсэмплинга >4096 px (`maxLongSide=0`, `targetWidth/targetHeight` для resize, OOM → понятная
    ошибка, `ImageDecodeMath` под JVM-тестами).
  - Пайплайны/API: `pipeline_executor.dart` — fan-in для `passInputsList` (все входящие файлы узла), явный
    `inputs` приоритетнее, `pdf.merge/diff`/`spreadsheet.diff` берут входящие при пустых статических путях,
    `allowNoOutputs` для `pdf.metadata readOnly`; `pipeline_catalog.dart` — валидаторы минимума входов,
    `ocr.*` опции `forceOcr`/`skipPagesWithText`/`jsonl`/`txtPerFile`, `pdf.print` 200 DPI (72–600), `media.trim`
    duration-семантика; `local_api_server.dart` — allowlist для `customModel`/`customKeys` и рекурсивная проверка
    path-ключей inline-графа `pipeline.run`, `outputDir`/`variables`, троттлинг `invalid_path`, лимит `offset`
    ≤ 10000, явная ошибка `target_size_kb` + PDF/A, сообщение о 5 пресетах; `temp_file_manager.dart` — защита
    активных заданий и `api_uploads`/`updates`; `profile_codec.dart` — валидация импортируемых графов
    `PipelineValidator` и JSON-объектности `params_json`.
  - Зависимости/обновления: `dependency_installer.dart`/`dependency_manifest.dart` — staging в `tempDir`, лимиты
    распакованных байт/файлов, запрет `.omni-deps`/скрытых/небезопасных путей, транзакционный перенос с откатом,
    ручные редиректы с проверкой хоста, лимиты манифеста, исправленные `readRecords`/`isPackageInstalled`;
    `update_manifest.dart`/`update_service.dart` — строгий `format=2`, обязательные `size>0` и SHA-256 (64 hex)
    для ассетов/частей, удаление temp, фактический `usedMirror`.
  - Изображения/медиа/интеграции: `image_encoding.dart` — `bakeOrientation` для split/adjust/convert (EXIF
    Orientation 6/8), `image_jobs.dart` — проверка `canEncode` и JPEG-only для `updateMetadata`,
    `conversion_registry.dart` — RAW/XCF/SVG/PSD входы и синхронизация с `format_catalog.dart`;
    `convert_media_jobs.dart` — `durationSeconds` как длительность; `ffmpeg_media_engine.dart` — probe
    `libvvenc`/`ffmpeg -encoders`, отказ H.266 без энкодера; `app_bootstrap.dart` — CONVERT Intent все пути +
    `pdfa`→`pdf.toPdfA`; `lan_drop_service.dart` + `providers.dart` — при включённом HTTPS нет молчаливого
    отката на HTTP (`LanDropTlsUnavailableException`).
  - OCR (`ocr_jobs.dart`, `text_layout.dart`, `searchable_pdf_builder.dart`): порог «текстовой» страницы по
    плотности (≥20 символов, ≥2 строки, ≥3 строк или покрытие bbox ≥0.5%), `forceOcr`/`skipPagesWithText`
    (+алиас `skipTextPages`), Searchable PDF: `copy` для цифровых, `overlay` невидимого слоя для смешанных
    (без растеризации оригинала), `raster` только фолбэк с `searchablePdfRasterized`/`rasterized_pages`/
    `preserved_pages`; JSONL и TXT-по-страницам; вертикальные колонки (RTL) в `reflow`/`single_para`;
    `ocr.tables` метрики `table_heuristic/table_engine: heuristic` (SLANet не подключён — честно).
- **Доноры.** В `assets/donor/fileconverter/Settings.default.xml` скопированы все 76 пресетов FileConverter + 3
  образца `PresetSamples/` (79 записей), `fileconverter_presets.dart` разбирает `OutputFileNameTemplate` (рендер
  примера по токенам `PathHelpers.cs`), `InputPostConversionAction`, `FFMPEGCustomCommand` с кавычками,
  `Settings` (Bitrate/Encoding/VideoScale/ImageQuality и др.), маппит в ключи `convert.file` (video/audio/gif/
  images/pdf). Матрица доноров и правила — `docs/09_DONORS.md`; исправлены `kDonorSources` (Stirling MIT core,
  OneBox `wangzhishou/OneBox`, SnapOtter dual, Thumbwright GPL-3.0-or-later); атрибуция показывается в
  «Настройки → О программе», из рабочего UI удалены «Источник: …».
- **UI.** Темы: Roboto зарегистрирован как UI-семейство (400/700) в `pubspec.yaml`, Montserrat — только крупные
  заголовки; контраст `confirmed`/`warning` ≥4.5:1, рамки контролов `outline`, `VisualDensity.adaptivePlatformDensity`;
  `omni_components.dart`: `OmniPageScaffold`, `WorkspaceScaffold`, `HoverSurface`, `OmniSemantics`; палитра —
  полная клавиатурная навигация (Arrow/Home/End/PageUp/Down), действия разделов настроек и паузы очереди,
  недавние, root navigator; `app_shell.dart` — глобальные `Ctrl+K`/`Ctrl+1…4` через ранний обработчик,
  SafeArea, бейдж активных задач в rail/`NavigationBar`.
  - Дашборд: компактный hero, drop-зона (крупная/компактная), виртуализированная очередь (`ListView` до 5000+
    строк) с выбором и контекстными операциями (`queue_actions.dart`: изображения/PDF/OCR/медиа/архивы/документы/
    конвейер/просмотр), встроенный предпросмотр (`file_preview_dialog.dart`), 79 пресетов с поиском/категориями/
    счётчиком совпадений/прогрессом, «Недавние результаты» и «Недавние файлы» (Drift v3 `recent_files`, миграция
    2→3), компактный вторичный блок.
  - Задачи: статистика скрыта при 0 и сворачивается (2–4 KPI + раскрытие 12 плиток), одна основная кнопка +
    overflow-меню, пакетный выбор/отмена/повтор/копирование путей, `job_result_sheet.dart` (превью текста/изображения/
    PDF/архива, открыть/в папке/копировать/LAN Drop), `job_output_actions.dart`.
  - Хаб: `ToolCategory.archives`, раскладка категорий по задачам, `tool_search.dart` (нормализация `ё→е`, веса),
    `tool_readiness.dart` (бейджи готовности по компонентам/движкам), компактные карточки, 4 колонки ≥1200 px;
    `format_catalog_sheet.dart` — адаптивный диалог с изменяемой шириной на десктопе, без donor-атрибуции.
  - Настройки: master-detail (`settings-nav-<id>`, ленивая сборка выбранного раздела, поиск, мобильный picker),
    «О программе» (`about_section.dart`, `kDonorSources`), `EnginesSection` — прогресс только активного пакета,
    «В очереди», отмена (`CancellationToken`), `describeDependencyInstallError`; утилиты — единый `OmniPageScaffold`
    без дублирующего AppBar, общие `SurfacePanel`/`EmptyHint`.
  - Возможности: обрезка (проценты X/Y/ширина/высота, валидация, предпросмотр, пересчёт в пиксели через
    `ImageEngine.identify`) и поворот (90/180/270 + свой угол) изображений в UI; OCR-переключатели
    `forceOcr`/`skipPagesWithText`/`jsonl`/`txtPerFile` и сводка режима Searchable PDF.
- **Проверки восьмого прохода.** `dart format lib test` — 0 изменений; `flutter analyze --no-pub` — 0 issues;
  `flutter test --no-pub --no-test-assets -j 1`: core+security **818**, engines **293**, features **251**,
  integration **142**, platform **96**, widget **165**; стресс 2/2 (`OMNIFORGE_STRESS=1`); Kotlin
  `:app:compileReleaseKotlin :app:testDebugUnitTest` — `BUILD SUCCESSFUL`, 25 PDF-тестов + 3 `ImageDecodeMath`
  (всего 21 testsuite, 0 failures); `of-guard all` — 6/6. `flutter build windows --release` и CI — см. PROGRESS.
- **Ограничения восьмого прохода.** Не перенесены все фичи доноров (см. «Что ещё не перенесено» в
  `docs/09_DONORS.md`): в частности, криптоподпись PAdES/timestamp, PDF→Word/Excel/EPUB, OCR штрихкодов и книг,
  COM-миниатюры Проводника, 30 шаблонов SnapOtter, text-studio/file-viewer OneBox. Android runtime/эмулятор не
  запускался (JVM-тесты + Dart-моки); ручной визуальный аудит Windows/Android не выполнялся (widget-тесты, golden
  не добавлялись). `pdf/A` — структурная проверка без сертификации; Android-редакция PDF остаётся растровой
  (200 DPI JPEG, помечается `redaction_rasterized`); H.266 зависит от сборки FFmpeg (`libvvenc`); SLANet не
  подключён (таблицы — эвристика); `PipelineCatalog` по-прежнему описывает списочные параметры multiline-строками.

### 14.16. Девятый проход /max (2027-01-02): остаток ТЗ, полная интеграция доноров, обновление контента

- **Python-исключение и обновление доноров.** По разрешению пользователя Python допущен в `tools/`, `assets/python/`
  и мосте `lib/core/python/` (`PythonSidecar`: поиск интерпретатора, локализация скриптов из ассетов/репозитория,
  JSON-протокол через временные файлы, таймаут/отмена, UTF-8). `tools/donor_sync/donor_sync.py` + манифест
  `assets/donor/sync_manifest.json` (формат 1, SHA-256/size/source_commit, без меток времени) — `check`/`status`/
  `update [--dry-run] [--check]`/`verify`/`manifest`, атомарная запись, идемпотентность; guard `no-python` пропускает
  только разрешённые пути/явные ссылки.
- **PDF.** `lib/core/pdf/pades_signer.dart` (PEM/DER/PKCS#12, PBES2/PKCS#12 PBE, detached CMS SHA-256 RSA,
  incremental update с `/Prev`, `/AcroForm`/`SigFlags`, повторная подпись, самопроверка `CmsInspector`),
  `pdf_timestamp.dart` (RFC 3161, nonce/imprint, `http.Client` только при явном URL), `pdf_auto_ops.dart`
  (accessibility-эвристики, `isPdfPageBlank`, автоповорот по вертикальным строкам). Задания `pdf.sign`,
  `pdf.accessibility`, `pdf.removeBlank`, `pdf.autoRotate`; `pdf.print` пытается векторный N-up/буклет через
  `PdfPrintVector` (PyMuPDF-сайдкар), при недоступности — растровый фолбэк с `print_engine`. PDF→DOCX/XLSX/EPUB —
  маршруты `pdf-text` в `ConversionRegistry` + `convert_jobs.dart`.
- **Изображения.** Новые `lib/core/image/*`: `image_watermark`, `image_collage`, `image_compare`, `image_curves`,
  `cube_lut`, `filter_library`, `image_privacy`, `image_id_photo`; задания `image.watermark/collage/compare/curves/
lut/filter/privacyRedact/idPhoto` (атомарный коммит, валидация, метрики, EXIF-ориентация). Текстовый водяной знак
  с кириллицей — через ImageMagick `renderTextLabel` + Roboto. `image_annotations.dart` + «Скриншот-студия»
  (`lib/features/screenshot/`): модель аннотаций с undo/redo/JSON, растровый рендер (blur/pixelate/фигуры/ASCII),
  Flutter-экспорт через Canvas (кириллица), Capture/Paste через `WindowsQuickCapture`.
- **OCR.** `lib/core/qr/barcode_codec.dart` (flutter_zxing, 28 форматов, канонизация, точки), `ocr.barcodes`;
  `lib/core/ocr/book_image_extractor.dart` (CBZ/EPUB/FB2/MOBI/XPS через zip-preflight и `BookDocument.assets`),
  `ocr.books`; `OcrHistoryStore` (ключ `ocr.history`, 50 записей, best-effort запись из recognize/searchablePdf/
  books); `AutoShutdownService` (Windows `shutdown`, инъекция исполнителя); `SlanetTables` (ONNX-сайдкар,
  `models/slanet_plus.onnx`) — ядро готово, подключение к `ocr.tables` оставлено следующим шагом.
- **Конвертация/пресеты.** `convert_jobs.dart`: `OutputFileNameTemplate` (рендер `FileConverterPresetCatalog.
renderOutputPath`, безопасное имя, уникальность), `postAction` (Archive/Delete после успеха, ошибки — warn),
  `convert.zip` (zip in/out через `archive`, лимиты, счётчики), рефакторинг ядра конвертации; `UserPresetStore`
  (settings `convert.userPresets`, 200 пресетов, JSON/XML импорт, слияние с встроенными); UI — панель «Применить ко
  всем» и ZIP-режим в `document_tools_screen.dart`.
- **SnapOtter/OneBox.** 30 шаблонов в `pipeline_templates_extended.dart` (валидируются `PipelineValidator`);
  `lib/core/schedule/*` (cron 5 полей, store `schedules.pipelines`, планировщик с инъекцией таймера/часов, экран
  расписаний); `library_repository.dart`/`library_screen.dart` (recent_files + ocr_documents + jobs.output_json,
  поиск/фильтры/предпросмотр/папка); `BeforeAfterView` в листе результата; `ToolPresetStore` (`tool.presets`).
  OneBox: `SafePreviewService` + `rtf_reader`/`odf_reader` (XLSX/PPTX/ODF/RTF/EPUB), `text_studio.dart` +
  секции regex/parse/diff в `text_tools_screen.dart`, `unit_converter.dart` + экран, `markdown_editor_screen.dart`
  с собственным Markdown-предпросмотром.
- **Native.** `windows/shell_ext/` (C++17 COM DLL без ATL: `IExplorerCommand`/`IEnumExplorerCommand`,
  `IThumbnailProvider`+`IInitializeWithStream` на WIC, EXIF-ориентация, ≤256 px), CMake-интеграция и копирование в
  bundle, установщик (`[Registry]` HKCU: CLSID, `ExplorerCommandHandler`, thumbnail-хендлеры, `InstallPath`);
  `shell_integration.cpp` — статические глаголы; `app_bootstrap.dart` — `--action ocr|compress|topdf` и
  `AndroidQuickActions`; `lib/core/thumbs/thumbnail_service.dart` + `bin/twctl.dart`/`lib/integration/cli/twctl.dart`;
  Android: `QuickActions.kt`, `QuickToolsTileService.kt`, `res/xml/shortcuts.xml`, manifest/strings/иконки.
- **MCP/тема.** `lib/integration/api/mcp_protocol.dart` + `POST /api/v1/mcp` в `LocalApiServer` (JSON-RPC 2.0,
  `initialize`/`ping`/`tools/list`/`tools/call`, 10 инструментов, переиспользование обработчиков REST, аудит/скоупы);
  `theme_studio.dart` (6 акцентов), `OmniTokens.amoled`, настройки `ui.accent`/`ui.amoled`, контролы в «Оформлении».
- **Скрытая интеграция.** Из `about_section.dart` удалены донорские карточки/строки, из подсказок поиска настроек —
  слова «доноры/лицензии»; атрибуция — только `docs/09_DONORS.md`.
- **Интеграция каталогов.** Все новые job-kind добавлены в `PipelineCatalog` (19 операций) и `_genericJobKinds`
  API (с проверкой путей `certPath`/`keyPath`/`lutPath`/`watermarkImage`/`compareWith`), `convert.zip`; новые
  экраны — в `ToolCatalog` (`schedules`, `library`, `screenshot`, `unit-converter`, `markdown-editor`); l10n ru/en
  синхронно (incl. `jobs.kind.*` для новых видов).
