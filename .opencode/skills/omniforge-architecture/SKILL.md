---
name: "OmniForge architecture"
description: "Архитектура OmniForge: слои, ProcessingEngineAdapter/TaskPipeline, Drift-схема и миграции, ProcessRunner/TempFileManager, правила расширения; применять при проектировании и изменении ядра"
---

# Архитектура OmniForge

Полное описание — `ARCHITECTURE.md`. Здесь — рабочие правила для изменений.

## Слои

- `lib/core/` — инфраструктура без зависимостей от фич: конфиг, ошибки, `AppLogger`, `storage/` (Drift + репозитории),
  `process/` (`ProcessRunner`, `CancellationToken`, `TempFileManager`), `security/` (`AuthService`, `PathGuard`),
  `theme/`, `l10n/`.
- `lib/engines/` — адаптеры движков. Контракт `ProcessingEngineAdapter` (`base_engine.dart`):
  `id`, `displayName`, `kind`, `probe() → EngineHealth`, `execute(EngineRequest, cancel, onProgress) → EngineResult`,
  `dispose()`. Реестр `EngineRegistry` хранит адаптеры и отдаёт статусы для UI.
- `lib/features/<feature>/` — фича: `data/` (репозитории), `domain/` (модели/use case), `presentation/` (экраны,
  Riverpod-контроллеры).
- `lib/platform/` — платформенные мосты (MethodChannel/FFI). `lib/integration/` — внешние интерфейсы (shelf API, CLI,
  watchers).

## Правила расширения

1. Новый движок — новый класс, реализующий `ProcessingEngineAdapter`, + регистрация в `EngineRegistry` + тесты
   `probe/execute/отмена` (для sidecar-адаптеров — на реальном процессе, если бинарник установлен, иначе на фейковом
   `ProcessLauncher`).
2. Никаких прямых `Process.start` вне `core/process/process_runner.dart` (guard `stubs`/ревью).
3. Любая операция с файлами: валидация входа → `TempFileManager.createJob(jobId)` → работа в temp → SHA-256 →
   валидация результата → `commit(outputPath)` (атомарный rename) → `wipe()` в `finally`.
4. `CancellationToken` пробрасывается во все долгие операции; отмена → `CancelledException`, дерево процессов убито,
   temp зачищен, целевой файл не тронут.
5. Drift: `schemaVersion` + `MigrationStrategy.onUpgrade` (пошаговые миграции с любой старой версии); после изменения
   таблиц — `dart run build_runner build --delete-conflicting-outputs`; запросы только параметризованные.
6. Riverpod 3: `Notifier`/`AsyncNotifier`-контроллеры в `presentation/`, зависимости через `Provider`/`ProviderScope`
   overrides для тестов; UI не вызывает движки напрямую.
7. Секреты (ключ БД, PIN-хеш, токены) — только `flutter_secure_storage`; в логах и сообщениях об ошибках их нет.
8. Порт локального API по умолчанию — `127.0.0.1:48920` (настраивается); LAN-режим — только с Bearer-токеном и
   allowlist каталогов (`PathGuard`).

## Обновления

`lib/features/updates/` — `AppVersion` (semver+build), `UpdateManifest`/`UpdateAsset`, `UpdateService`
(`checkForUpdates` — параллельный опрос источников; `downloadAndInstall` — перебор основного URL и зеркал, size +
SHA-256), `UpdateController` (ChangeNotifier/состояния), `UpdateInstaller` (IO/Android/Windows, web-заглушка не нужна).
Источники и зеркала — `AppConfig` (`lib/core/app_config.dart`), переопределяются `--dart-define`. Детали —
`docs/08_UPDATES.md`.

## Известные решения и противоречия ТЗ

- Порт API: `INTEGRATION_API.md` — 48920, `AGENT_PLAYBOOK.md` — 18234 → используем 48920 по умолчанию.
- SQLCipher: `sqlite3` 3.x + `hooks.user_defines.sqlite3.source: sqlcipher` (как в NahemShare); при проблемах сборки на
  Windows — проверить наличие компилятора (VS Build Tools 2022) и CI (Linux-раннер).
- Windows Hello: нативный мост добавляется по мере реализации; до этого — PIN + честный статус «биометрия недоступна».
