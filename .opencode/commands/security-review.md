---
description: Аудит безопасности и приватности OmniForge (Offline-First, zero-trace, шифрование, PIN/биометрия, path traversal, секреты, обновления)
---

Проведи аудит безопасности OmniForge (только чтение, без правок файлов). Фокус (если указан): $ARGUMENTS

1. Загрузи навыки `omniforge-security`, `omniforge-architecture`, `omniforge-quality`; прочитай `AGENTS.md`,
   `docs/AGENTS-MEMORY.md`, `ARCHITECTURE.md` §8, `SPEC.md` §1, §5, §6, `INTEGRATION_API.md` §5.
2. Проверь по коду и конфигам (что существует в репозитории; для отсутствующих модулей так и укажи):
   - **Offline-First:** нет внешних API/аналитики/телеметрии; сеть только в `lib/features/updates/` (по кнопке) и
     локальных LAN-сервисах; `AndroidManifest.xml` — минимум разрешений, `INTERNET` обоснован;
   - **секреты:** захардкоженные токены/ключи/пароли, `.env`/`key.properties`/`*.jks` в git, секреты в логах/исключениях,
     `print()` в production;
   - **шифрование:** ключ SQLCipher и PIN-хеш (PBKDF2 ≥ 210k итераций / Argon2 + AES-GCM) только в
     `flutter_secure_storage`; карточки реквизитов шифруются; ключи не логируются;
   - **zero-trace:** `.omniforge/temp/` создаётся и зачищается в `finally`, холодная зачистка при старте, перезапись
     нулями best-effort; исходники не изменяются; атомарный перенос только после SHA-256;
   - **path traversal:** `PathGuard` каноникализирует пути, проверяет allowlist, запрещает `..`/выход за пределы
     (403 / Exit Code 1 в API/CLI);
   - **подпроцессы:** аргументы списком (без shell-конкатенации), отмена убивает дерево процессов, таймауты, чтение
     stdout/stderr без deadlock;
   - **обновления:** только по кнопке, HTTPS, проверка size + SHA-256, зеркала не могут подменить контент, APK подписан
     стабильным ключом, нет фоновых проверок;
   - **Android:** FileProvider scoped paths, exported-компоненты, валидация Intent-входов.
3. При необходимости запусти `node scripts/of-guard.mjs secrets`, `node scripts/of-guard.mjs no-python`,
   `node scripts/of-guard.mjs all` и поиск паттернов (`rg`).
4. Отчёт: находки по критичности (Critical/High/Medium/Low/Info) с `file:line`, сценарием/доказательством и конкретной
   рекомендацией; отдельно — что проверено и чисто. Не меняй файлы, не делай `git commit`/`git push`.
