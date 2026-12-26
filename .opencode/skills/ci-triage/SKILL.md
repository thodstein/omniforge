---
name: "GitHub Actions CI triage"
description: "Разбор упавших проверок GitHub Actions OmniForge через gh CLI: поиск run/job, скачивание лога, диагностика Flutter/Android/Windows/guard/публикации релиза, повтор до зелёного"
---

# CI-триаж через `gh`

## Диагностика

1. Список запусков и релизов:
   - `gh run list -R thodstein/omniforge -L 8` (или с фильтром `-w "Build & Release"`);
   - `gh release list -R thodstein/omniforge -L 10`, `gh release view auto-latest -R thodstein/omniforge --json assets,body,url`.
2. Статус запуска: `gh run view <runId> -R thodstein/omniforge --json status,conclusion,jobs`; при необходимости — job id.
3. Лог упавшего job'а:
   - `gh run view <runId> -R thodstein/omniforge --log-failed` (после завершения run);
   - `gh api repos/thodstein/omniforge/actions/jobs/<jobId>/logs > fail.log` (можно во время run).
     Лог в UTF-8; консоль PowerShell может искажать кириллицу — читай файл через `read` или ищи ASCII-маркеры (`error`,
     `FAIL`, `Expected`, `Actual`, `--- FAIL`, `exit code`, `Exception`).
4. Сеть до `api.github.com` периодически даёт TLS timeout/EOF — просто повтори запрос через несколько секунд.
5. `gh` авторизован как `thodstein` (scopes repo, workflow).

## Типовые причины и что смотреть

| Симптом                            | Где искать причину                                                                                                    |
| ---------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| `of-guard` FAIL                    | локально `node scripts/of-guard.mjs all`; чини структуру/заглушки/секреты/навыки/доки                                 |
| `dart format` FAIL                 | `dart format lib test`; коммить форматирование                                                                        |
| `flutter analyze` issues           | локально `flutter analyze --no-pub`; исправлять все error/warning/info                                                |
| `flutter test` падает              | локально `flutter test --no-pub <файл>`; проверь детерминизм (время, сеть, temp-каталоги)                             |
| build_runner/Drift конфликт        | `dart run build_runner build --delete-conflicting-outputs`, закоммить `*.g.dart`                                      |
| SQLCipher/sqlite3 hooks на Windows | нужен компилятор C (VS Build Tools 2022); в CI тесты идут на ubuntu-latest                                            |
| Android build failed               | лог Gradle/Kotlin; JDK 21; `compileSdk 37`/`minSdk 26`; подпись `android/key.properties`; манифест/FileProvider       |
| Windows desktop build failed       | CMake/MSVC, путь без спецсимволов, `windows/runner`; `flutter build windows --release` локально                       |
| publish FAIL                       | права `contents: write`, имена ассетов в `dist/`, `generate_update_manifest.mjs`, тег/ветка `updates`, purge jsDelivr |
| В релизе нет ассета                | шаг сборки/копирования в `dist/`, имя файла, `gh release view <tag> --json assets`                                    |

## После исправления

1. Воспроизведи команду локально, исправь корневую причину (не симптом), добавь тест на регрессию, если это баг кода.
2. Прогони полный локальный набор (`/check` или `project.verify`) до зелёного.
3. Запушь и дождись завершения: `gh run watch <id> -R thodstein/omniforge --exit-status` (или `--interval 20`). Все job'ы
   должны быть `success`.
4. Если CI остаётся красным после исправлений — приложи выдержку из лога и точную причину.

## Гигиена

- Не коммить временные логи (`fail.log` и т.п.) — удаляй после разбора.
- Не пушь тег/релиз, пока CI на коммите не зелёный.
- Коммит/пуш/тег/релиз — только по явной просьбе пользователя или если это прямо следует из задачи (сборка по кнопке,
  релиз).
