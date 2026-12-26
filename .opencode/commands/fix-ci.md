---
description: Разобрать и исправить упавший CI OmniForge (GitHub Actions): лог, причина, фикс, зелёный прогон
---

Разбери упавший CI OmniForge по навыку `ci-triage`. Контекст (run id / workflow / job): $ARGUMENTS

1. Найди последний упавший запуск: `gh run list -R thodstein/omniforge -L 8`; статус:
   `gh run view <runId> -R thodstein/omniforge --json status,conclusion,jobs`.
2. Найди job id упавшего job'а и скачай лог: `gh api repos/thodstein/omniforge/actions/jobs/<jobId>/logs > fail.log`
   (или `gh run view <runId> -R thodstein/omniforge --log-failed`). Лог — в UTF-8; читай через `read`/`Select-String` по
   ASCII-маркерам (`error`, `FAIL`, `Expected`, `Actual`, `exit code`). При TLS timeout/EOF к api.github.com просто
   повтори запрос.
3. Найди корневую причину (не симптом): Flutter analyze/test, сборка Android (Gradle/Kotlin/JDK/подпись/manifest) или
   Windows (CMake/MSVC), guard-проверки, публикация релиза/манифеста, секреты/переменные workflow.
4. Воспроизведи локально ту же команду (добавь тулчейн в PATH; для Android/Windows-сборок — если доступно, иначе укажи
   ограничение), исправь причину и добавь/обнови тест, покрывающий регрессию, если это баг кода.
5. Прогони локальные проверки (`node scripts/of-guard.mjs all`, `dart format`, `flutter analyze --no-pub`,
   `flutter test --no-pub` — что применимо). Убедись, что `git status` показывает только осмысленные изменения.
6. Если пользователь просил пуш/CI-прогон — запушь и дождись зелёного CI (`gh run watch <id> --exit-status`); без явной
   просьбы не коммить и не пушь. Отчёт: причина → фикс → доказательство (команда/лог/ссылка на run).
