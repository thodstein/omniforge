---
description: Проверка здоровья окружения и репозитория OmniForge (тулчейн, движки, доноры, guard, CI)
---

Проверь окружение и готовность репозитория OmniForge (только чтение, ничего не меняй):

1. Вызови `project_status` (Code Mode: `tools.project.status({})`).
2. Проверь `git status --short`, `git log --oneline -5`, `git remote -v`.
3. `node scripts/of-guard.mjs all`.
4. Если есть `pubspec.yaml`: `flutter pub get` (при необходимости) и `flutter analyze --no-pub`.
5. Проверь наличие движков (`engines/*.exe`), моделей (`models/`), доноров (`donors/`), `scripts/engines.lock.json`;
   для отсутствующих укажи команду установки (`scripts/fetch_engines.ps1`, `scripts/fetch_donors.ps1`).
6. Проверь CI/релизы: `gh run list -R thodstein/omniforge -L 5`, `gh release list -R thodstein/omniforge -L 5`.
7. Секреты Android: `gh secret list -R thodstein/omniforge` (только имена).
8. Отчёт: что готово, что отсутствует и как исправить, что недоступно (BLOCKED) с причиной.
