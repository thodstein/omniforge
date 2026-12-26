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
