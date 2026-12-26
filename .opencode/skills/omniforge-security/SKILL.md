---
name: "OmniForge security and privacy"
description: "Безопасность OmniForge: Offline-First, zero-trace, SQLCipher и ключи, PIN/биометрия, PathGuard/allowlist, безопасные подпроцессы, аудит обновлений и Android-компонентов"
---

# Безопасность и приватность OmniForge

Инварианты — `SPEC.md` §1, §5, §6, `INTEGRATION_API.md` §5, `ARCHITECTURE.md` §8.

## Чек-лист аудита

1. **Offline-First / Zero Telemetry:** в `lib/` нет `http`/`HttpClient`/`Socket` вне `lib/features/updates/` и локальных
   LAN-сервисов; нет аналитики/рекламных SDK/crash-репортеров; `AndroidManifest.xml` — минимум разрешений
   (`INTERNET` только для обновлений/LAN — обосновать).
2. **Секреты:** `flutter_secure_storage` для ключа БД, PIN-хеша (PBKDF2-HMAC-SHA256 ≥ 210 000 итераций или Argon2, соль
   16+ байт), токенов LAN API, ключей карточек; в коде/логах/исключениях секретов нет; `.env`, `android/key.properties`,
   `*.jks` — в `.gitignore` и не в git; `print()` в production запрещён (`AppLogger`).
3. **Zero-trace:** `TempFileManager.wipe()` перезаписывает файлы нулями (best-effort) и удаляет каталог задания в
   `finally`; `sweepStale()` вызывается на старте; при аварийном выходе — `AppLifecycleListener`/hook; исходные файлы
   только читаются; перенос результата — после SHA-256 и валидации.
4. **PathGuard:** каноникализация (`resolveSymbolicLinks`/`absolute` + нормализация), allowlist каталогов из настроек,
   запрет `..` и выхода за пределы; в API — HTTP 403, в CLI — Exit Code 1. Проверять все пути из REST/CLI/Intent.
5. **Подпроцессы:** аргументы — списком (`Process.start(executable, args, runInShell: false)`), без конкатенации
   пользовательских путей в shell-строку; `ProcessRunner` читает stdout/stderr одновременно, убивает дерево процессов
   (`taskkill /F /T /PID`), таймаут; временные файлы только в `.omniforge/temp/`.
6. **SQLCipher:** ключ — 32 случайных байта (CSPRNG) в `flutter_secure_storage`; `PRAGMA key = "x'...'"`; ключ не
   логируется и не попадает в экспорт конфигурации (`.omniforge-config.json` — без секретов).
7. **Обновления:** HTTPS; манифест и ассеты проверяются по `size` + `sha256`; зеркала не могут подменить контент;
   фоновых проверок нет; Android APK подписывается постоянным ключом из секретов репозитория; приложение не ставит
   APK из неизвестных источников без действия пользователя.
8. **Android:** `FileProvider` со scoped `file_paths.xml` (только кэш обновлений), `REQUEST_INSTALL_PACKAGES` только для
   обновления, exported-компоненты обоснованы, Intent-входы (`ACTION_SEND`, `omniforge://`) валидируются (размер,
   MIME, путь), нет `android:usesCleartextTraffic="true"`.
9. **LAN API:** по умолчанию `127.0.0.1:48920`; LAN-режим — только с Bearer-токеном и scope-проверкой; токены
   сравниваются за постоянное время; аудит-лог внешних вызовов в БД.

## Команды

```powershell
node scripts/of-guard.mjs secrets
node scripts/of-guard.mjs no-python
node scripts/of-guard.mjs all
rg -n "http://|https://|HttpClient|Socket|print\(" lib
rg -n "Process\.(start|run)" lib
```

Исключения для сети: `lib/features/updates/**` (явная кнопка), `lib/integration/**` (LAN Drop, локальный API) — и
только по решению пользователя.
