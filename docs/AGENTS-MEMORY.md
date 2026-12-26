# AGENTS memory — OmniForge

> Компактная память проекта (факты, ловушки, договорённости). Пишется инструментом `project_learn`; подмешивается в
> каждый запрос плагином `learning.ts`. Полные объяснения — в `docs/`, `ARCHITECTURE.md`, `PROGRESS.md`.

## harness

- 2026-12-26 · **harness** — Обвязка `.opencode/` скопирована и адаптирована из OmniCinema (OpenCode V2 плагины: `Plugin.define({ id, setup(ctx) })`, `ctx.tool.transform`, `ctx.session.hook`, `ctx.websearch.transform`); лаунчер guard — `scripts/of-guard.mjs`, крейт — `tools/of-guard` (Rust, имя бинарника `of-guard`). (исходники: D:\OmniCinema\.opencode\plugins\omni-tools.ts, D:\OmniCinema\scripts\oc-guard.mjs)
- 2026-12-26 · **harness** — На этой машине `flutter`/`dart` — обёртки в `C:\Users\thods\.local\bin`, сам SDK в `D:\tools\flutter\bin`; `flutter doctor` предупреждает о несовпадении, но сборки работают. JDK 21 — `D:\tools\jdk-21`, Visual Studio Build Tools 2022 — `D:\BuildTools`, Android SDK — `%LOCALAPPDATA%\Android\Sdk` (platform 37, build-tools 36.0.0). (команда: flutter doctor -v)

## engines

- 2026-12-26 · **engines** — Часть URL из `FETCH_SCRIPTS.md` устарела: `monomers/RapidOCR` на HuggingFace отдаёт 401, `RapidOCR-json_v0.2.0_win_x64.zip` — 404 (релиз только `.7z`), `mupdf-1.24.4-windows.zip` и `ImageMagick-7.1.1-39-portable-Q16-x64.zip` — 404, `raw.githubusercontent.com/RapidAI/RapidOCR/.../cyrillic_dict.txt` — 404. Актуальные источники фиксируются в `scripts/engines.lock.json`. (URL-проверка 2026-12-26)
- 2026-12-26 · **engines** — HuggingFace доступен напрямую для `ggerganov/whisper.cpp` (HEAD `ggml-small-q5_1.bin` → 200, 190 085 487 байт); для моделей RapidOCR проверять репозитории `SWHL/RapidOCR` и `ph99/rapidocr-ppocrv4-mobile`, а также зеркало `hf-mirror.com`. (curl HEAD 2026-12-26)
- 2026-12-26 · **engines** — Актуальные версии: MuPDF 1.28.5 (`https://casper.mupdf.com/downloads/archive/mupdf-1.28.5-windows.zip`), QPDF 12.4.4 (`qpdf-12.4.4-msvc64.zip`), Pandoc 3.15, whisper.cpp `b5907` (`whisper-bin-x64.zip`), ImageMagick 7.1.2-39 portable Q16 x64 — только `.7z` (распаковывать `7za.exe` после установки 7-Zip CLI). (GitHub API 2026-12-26)

## updates

- 2026-12-26 · **updates** — Схема обновлений по кнопке взята из OmniCinema (`docs/08_UPDATES_AND_VPN.md`, `scripts/generate_update_manifest.mjs`, `lib/features/updates/`): манифест `omniforge_update.json` в Release + ветка `updates`, зеркала `gh-proxy.com`, `ghproxy.net`, `ghfast.top` через шаблон `{url}`, SHA-256 + size. (D:\OmniCinema\scripts\generate_update_manifest.mjs)

## ci

- 2026-12-26 · **ci** — `gh` авторизован как `thodstein` (scopes repo, workflow). Для обновляемых Android APK нужен постоянный keystore: локальный бэкап `C:\Users\thods\.config\omniforge\`, секреты `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. (gh auth status)
- 2026-12-26 · **harness** — На Windows без Developer Mode `flutter pub get` падает на создании symlink'ов плагинов (`ERROR_PRIVILEGE_NOT_HELD 1314`). Решение: `scripts/flutter_pub_get.ps1` — временно скрывает `windows/`, запускает `flutter pub get`, возвращает каталог и создаёт junction-ссылки (`mklink /J`) для Windows-плагинов из `.flutter-plugins-dependencies`; Flutter переиспользует их при сборке. (scripts/flutter_pub_get.ps1)
- 2026-12-26 · **ui** — Flutter 3.50.3 помечает `package:flutter/material.dart` deprecated: импортировать `package:material_ui/material_ui.dart` (material_ui ^1.1.0 → 1.14.0), локализация — `GlobalMaterialLocalizations.delegates` из material_ui (без пакета flutter_localizations). `file_picker 13.x` требует `desktop_drop 0.8.4` (не 0.9.x) и использует статические `FilePicker.pickFiles()` / `FilePicker.pickDirectory()` (возвращает `Uri?`). (flutter analyze 2026-12-26)
- 2026-12-26 · **db** — SQLCipher через `hooks.user_defines.sqlite3.source: sqlcipher` работает локально на Windows (VS Build Tools 2022): `PRAGMA cipher_version` непустой; проверка шифрования обязательна при открытии (`AppDatabase.openEncrypted`). Для внешних ключей (`ON DELETE SET NULL/CASCADE`) нужен `PRAGMA foreign_keys = ON` в `MigrationStrategy.beforeOpen`. (test/core/database_test.dart)
- 2026-12-26 · **tests** — В widget-тестах: (1) реальные `Directory.createTemp`/Drift-запросы выполнять внутри `tester.runAsync` или синхронно; (2) в конце теста снимать дерево (`pumpWidget(SizedBox)`) и прогонять `pump` — иначе Drift `StreamQueryStore.markAsClosed` оставляет zero-timer и падает invariant; (3) всегда переопределять `httpClientProvider` (MockClient), т.к. реальный `http.Client` создаёт `HttpClient` и таймеры; (4) после SnackBar прокручивать время ≥4 с. (test/widget/app_test.dart)
- 2026-12-26 · **engines** — `fetch_engines.ps1 -UpdateLock` установил 7za, mutool 1.28.5, qpdf 12.4.4, ffmpeg/ffprobe, ImageMagick 7.1.2-39, Pandoc 3.15, RapidOCR-json v0.2.0 (+onnxruntime.dll, модели в `engines/models/`), whisper-cli b5907 и `models/whisper/ggml-small-q5_1.bin`. Не установлен только `ddjvu.exe` (SourceForge 404; этап 5). Модели в `models/` приведены в порядок и проверяются lock-файлом: `ch_PP-OCRv4_det_infer.onnx`, `ch_ppocr_mobile_v2.0_cls_infer.onnx`, `cyrillic_PP-OCRv3_rec_infer.onnx` (ml-resources/onnx), `en_PP-OCRv4_rec_infer.onnx` (ml-resources/onnx), `slanet_plus.onnx` (opticsWolf/slanet-plus-onnx), словари `cyrillic_dict.txt`, `en_dict.txt`, `ppocr_keys_v1.txt`. (scripts/engines.lock.json)
- 2026-12-26 · **engines** — `scripts/fetch_android_models.sh --reuse-local --update-lock` (Git Bash) копирует 8 файлов моделей (~28 МБ) в `android/app/src/main/assets/models/`, пишет `manifest.json` и `models.sha256`; каталог ассетов в `.gitignore`. `unzip` требуется только при `--with-opencv`, `curl` — только без `--reuse-local`. (запуск 2026-12-26)
- 2026-12-26 · **harness** — Drift 2.36 / build_runner 2.17: флаг `--delete-conflicting-outputs` удалён (предупреждение, игнорируется); достаточно `dart run build_runner build`. Riverpod 3.5: у `AsyncValue` нет `valueOrNull` — использовать `asData?.value`. (flutter analyze/test 2026-12-26)

## ci

- 2026-12-26 · **harness** — Windows-сборка: вендорные патчи плагинов в `packages/`: `flutter_secure_storage_windows` (без ATL — `CA2W/CW2A` → `MultiByteToWideChar/WideCharToMultiByte`) и `local_auth_windows` (макрос `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` для VS 2026 / `/await`), подключены через `dependency_overrides`. `desktop_drop 0.8.4` пока применяет KGP (предупреждение Built-in Kotlin, сборка работает). (packages/*/OMNIFORGE_PATCH.md)
- 2026-12-26 · **ci** — Workflow `.github/workflows/build.yml`: `workflow_dispatch` (inputs `publish` по умолчанию true, `bundle_engines` по умолчанию false), push в `main` и теги `v*`; job'ы `meta` → `guards`/`flutter-test`/`android`/`windows` → `publish` (Release `auto-latest` или тег, `omniforge_update.json`, ветка `updates`, purge jsDelivr). (build.yml)
- 2026-12-26 · **ui** — Android: для `local_auth` (BiometricPrompt) `MainActivity` наследует `FlutterFragmentActivity`, а `LaunchTheme`/`NormalTheme` в `res/values*/styles.xml` — потомки `Theme.AppCompat.*` (зависимость `androidx.appcompat:appcompat:1.7.1`). (local_auth_android README)
