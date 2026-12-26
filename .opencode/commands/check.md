---
description: Полный quality gate OmniForge — guard CLI, dart format, flutter analyze/test, синтаксис плагинов, prettier
---

Запусти полный набор проверок OmniForge и верни таблицу результатов.

1. Загрузи навык `omniforge-quality`.
2. В корне репозитория выполни (если `flutter`/`dart` не в PATH:
   `$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;C:\Users\thods\.cargo\bin;" + $env:Path`):
   - `node scripts/of-guard.mjs all`;
   - если есть `pubspec.yaml`: `dart format lib test --output=none --set-exit-if-changed`;
   - `flutter analyze --no-pub` (0 issues);
   - `flutter test --no-pub`;
   - `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`;
   - `npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md`.
3. При падении — найди корневую причину и исправь (не симптом), добавь тест на регрессию, повтори до зелёного.
4. Отчёт: проверка → команда → exit code → PASS/FAIL/BLOCKED/SKIP → краткая выдержка; отдельно — что не проверялось и
   почему. Ничего не коммить без явной просьбы.
