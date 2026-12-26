---
name: "OmniForge project"
description: "Карта проекта OmniForge: где что лежит, какие документы читать, ключевые инварианты, этапы и команды; применять в начале любой задачи по репозиторию"
---

# OmniForge — карта проекта

Персональный локальный комбайн для документов, OCR, изображений, медиа и архивов. Windows 10/11 x64 + Android API 26+.
**Без Python. 100% Offline-First. Без заглушек.**

## Документы (источник истины)

| Документ                                            | Содержание                                                                                                             |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `SPEC.md` (`docs/01_SPEC.md`)                       | Полное ТЗ: принципы, стек, матрица форматов, модули 1–8, UX, НФТ, этапы 1–7                                            |
| `INTEGRATION_API.md` (`docs/02_INTEGRATION_API.md`) | REST/WS `/api/v1/*`, CLI, Android Intents/Deep Links/ContentProvider, `.omniforge.json`, безопасность API              |
| `AGENT_PLAYBOOK.md` (`docs/03_AGENT_PLAYBOOK.md`)   | Мастер-промпт, манифест движков, проекты-доноры, структура репозитория, чек-листы приёмки этапов                       |
| `FETCH_SCRIPTS.md` (`docs/04_FETCH_SCRIPTS.md`)     | Скрипты загрузки движков/моделей/доноров и пример lock-файла                                                           |
| `ARCHITECTURE.md`                                   | Принятые решения: пакеты, схема Drift, интерфейсы `ProcessingEngineAdapter`/`TaskPipeline`, обновления                 |
| `PROGRESS.md`                                       | Статус этапов и доказательства проверок                                                                                |
| `docs/AGENTS-MEMORY.md`                             | Компактная память: ловушки, версии движков, договорённости                                                             |
| `docs/08_UPDATES.md`                                | Обновления по кнопке, зеркала, манифест, CI                                                                            |
| `donors/` (git-ignored)                             | 9 проектов-доноров: ImageToolbox, Stirling-PDF, Umi-OCR, OneBox, Thumbwright, FileConverter, SnapOtter, VERT, ConvertX |

## Структура

- `lib/core/` — конфиг, ошибки, `storage/` (Drift + SQLCipher, репозитории), `process/` (`ProcessRunner`,
  `CancellationToken`, `TempFileManager`), `security/` (`AuthService`, `PathGuard`), `theme/`, `l10n/`.
- `lib/engines/` — `base_engine.dart` (`ProcessingEngineAdapter`, `EngineRequest/Result/Progress`), `engine_registry.dart`,
  далее `pdf/`, `ocr/`, `image/`, `media/`, `archive/`, `office/`.
- `lib/features/` — `shell/`, `dashboard/`, `jobs/`, `settings/`, `updates/`, далее модули по ТЗ.
- `lib/platform/` — MethodChannel/FFI-мосты (Android updater, биометрия, Windows Hello).
- `lib/integration/` — shelf REST/WS API, горячие папки, LAN Drop (этап 7).
- `engines/`, `models/` — движки и модели (git-ignored, `scripts/fetch_engines.ps1`); `donors/` — доноры.
- `scripts/` — `fetch_engines.ps1`, `fetch_android_models.sh`, `fetch_donors.ps1/.sh`, `generate_update_manifest.mjs`,
  `of-guard.mjs`, `keep-awake.ps1`.
- `tools/of-guard/` — Rust CLI проверок (`all`, `structure`, `no-python`, `stubs`, `secrets`, `skills`, `docs`).
- `.opencode/` — агенты, команды, плагины, навыки. `.github/workflows/build.yml` — сборка/релиз/обновления.

## Инварианты (кратко)

1. Ноль Python; 100% Offline-First (сеть — только явная кнопка обновлений и локальные LAN-функции).
2. Исходники только читаются; результат — через `.omniforge/temp/<job>/`, SHA-256 → атомарный перенос.
3. `TODO`/`FIXME`/`UnimplementedError`/пустые `catch`/фиктивные задержки запрещены.
4. Все подпроцессы — через `ProcessRunner` (stdout/stderr неблокирующе, отмена убивает дерево процессов).
5. UI — Material 3, русский, адаптивный, с состояниями загрузки/пусто/ошибка.
6. Обновления — только по кнопке, манифест с зеркал, проверка size + SHA-256.

## Быстрый старт

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;C:\Users\thods\.cargo\bin;" + $env:Path
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze --no-pub
flutter test --no-pub
node scripts/of-guard.mjs all
```
