---
name: "OmniForge quality gates"
description: "Проверки качества OmniForge: of-guard (structure/no-python/stubs/secrets/skills/docs), dart format, flutter analyze/test, prettier, синтаксис плагинов, нулевая терпимость к заглушкам, формат отчёта"
---

# Проверки качества OmniForge

## Быстрый выбор проверок

- Изменены Dart/Flutter файлы (`lib/`, `test/`, `tool/`, `pubspec.yaml`, `analysis_options.yaml`) →
  `dart format lib test`, `flutter analyze --no-pub` (0 issues), `flutter test --no-pub`.
- Изменены `.opencode/**`, `docs/**`, `AGENTS.md`, `ARCHITECTURE.md`, `PROGRESS.md`, `README.md`, `scripts/**`,
  `tools/of-guard/**` → `node scripts/of-guard.mjs all`, синтаксис плагинов, `npx --yes prettier@3 --check ...`.
- Всё вместе — `tools.project.verify({})` или `/check`.

## Guard CLI (`tools/of-guard`, Rust; лаунчер `scripts/of-guard.mjs`)

```powershell
node scripts/of-guard.mjs all        # все проверки
node scripts/of-guard.mjs structure  # обязательные файлы/каталоги/ключевые маркеры
node scripts/of-guard.mjs no-python  # запрет Python в коде/скриптах/CI
node scripts/of-guard.mjs stubs      # TODO/FIXME/XXX/UnimplementedError/пустые catch
node scripts/of-guard.mjs secrets    # секреты, .env/key.properties/*.jks, обязательные записи .gitignore
node scripts/of-guard.mjs skills     # frontmatter навыков/агентов/команд, плагины, JSONC-конфиг
node scripts/of-guard.mjs docs       # обязательные документы и разделы (ТЗ, обновления, память)
```

- Лаунчер сам собирает release-бинарник при первом запуске/изменении исходников (нужен `cargo`; ищется в PATH и
  `~/.cargo/bin`).
- Код возврата 0 — PASS (warning'и печатаются, но не валят), 1 — FAIL, 2 — ошибка использования.
- Логику проверок не дублировать в JS/скриптах — только Rust-крейт `tools/of-guard`.

## Flutter (корень репозитория)

```powershell
$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;C:\Users\thods\.cargo\bin;" + $env:Path
dart format lib test
flutter analyze --no-pub      # 0 issues (error/warning/info — исправлять все)
flutter test --no-pub
dart run build_runner build --delete-conflicting-outputs   # после изменения Drift-схемы
flutter build windows --release                             # локальная сборка Windows
flutter build apk --debug --no-pub                          # локальная сборка Android (дольше)
```

- Тесты детерминированные: без реальной сети, время/рандом инжектируются, временные каталоги
  `Directory.systemTemp.createTemp(...)` с удалением в `finally`.
- Для обновлений — фейковый `http.Client` (`MockClient` из `package:http/testing.dart`), без реальных запросов.
- Для sidecar-процессов — реальные безопасные команды (`cmd /c echo ...` / `powershell -Command ...`) и фейковый
  launcher; проверка отмены и зачистки temp.

## Политика нулевой терпимости

- Нет `TODO`, `FIXME`, `XXX`, `UnimplementedError`, `throw UnimplementedError`, пустых `catch {}`, фиктивных
  `Future.delayed` ради имитации работы.
- Нет Python-файлов и вызовов `python` в коде/скриптах/CI.
- Все интерфейсные строки — на русском; без `print()` в production.
- Нет секретов в репозитории/логах; `.env`, `android/key.properties`, `*.jks` не коммитятся.
- Каждое изменение поведения покрыто тестом; негативные сценарии (отмена, таймаут, битый вход, отсутствие движка)
  обязательны.

## Формат отчёта

Таблица: проверка → команда → exit code → PASS/FAIL/BLOCKED/SKIP → краткая выдержка. Затем — дефекты с `file:line` и
следующим шагом. Закрытие этапа фиксируется в `PROGRESS.md` (дата, что сделано, команды, результаты).
