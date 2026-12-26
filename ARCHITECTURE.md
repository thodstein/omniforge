# OmniForge — Архитектура (Этап 1)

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
| `desktop_drop`                              | `0.9.2`                   | Drag-and-Drop файлов/каталогов (Windows)                                                                     |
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
Пакеты этапов 2–7 (ffi, image, pdfx, onnxruntime и т.п.) добавляются только вместе с реальной реализацией
соответствующего этапа, чтобы не тащить неиспользуемые зависимости.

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
