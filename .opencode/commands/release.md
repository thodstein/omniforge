---
description: Подготовить релиз OmniForge — версия, проверки, CI-сборка по кнопке, релиз и манифест обновлений с зеркалами
---

Подготовь релиз OmniForge по навыку `omniforge-release-updates`. Что релизить (если указано): $ARGUMENTS

1. Определи версию (semver: патч — исправления, минор — новые фичи, мажор — несовместимые изменения) и проверь
   согласованность: `pubspec.yaml` (`version: X.Y.Z+N`), `AppConfig`/README/PROGRESS.
2. Полный quality gate: `node scripts/of-guard.mjs all`, `dart format`, `flutter analyze --no-pub`, `flutter test --no-pub`,
   синтаксис плагинов, prettier (см. `/check`).
3. Убедись, что секреты подписи Android заданы: `gh secret list -R thodstein/omniforge` (должны быть
   `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`).
4. Запусти сборку кнопкой: `gh workflow run build.yml -R thodstein/omniforge` (input `publish=true` по умолчанию) или
   пуш тега `vX.Y.Z` для стабильного релиза; дождись завершения: `gh run list -R thodstein/omniforge -L 5`,
   `gh run watch <id> --exit-status`.
5. Проверь релиз: `gh release view auto-latest -R thodstein/omniforge --json assets,body` (или `vX.Y.Z`); все артефакты
   на месте (`OmniForge-windows-x64.zip`, `OmniForge-android-universal.apk`, split APK, `omniforge_update.json`,
   `SHA256SUMS.txt`). Проверь манифест с зеркал:
   `curl.exe -s https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` и
   `curl.exe -s https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json`.
6. Обнови `README.md`/`PROGRESS.md`/память проекта. Отчёт: версия, ссылка на CI-run и релиз, список артефактов, честные
   ограничения (что не удалось проверить локально).
