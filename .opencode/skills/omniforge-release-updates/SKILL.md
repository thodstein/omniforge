---
name: "OmniForge release and in-app updates"
description: "Релиз и обновления OmniForge: версионирование, CI кнопкой Run workflow и тегом vX.Y.Z, артефакты Windows/Android, подпись APK, манифест omniforge_update.json, зеркала и ветка updates, проверка релиза"
---

# Релиз и обновления OmniForge

Требования: `SPEC.md` §7 (Этап 7), `docs/08_UPDATES.md`, `AGENTS.md` §6, `AGENT_PLAYBOOK.md` §5 (Этап 7).

## Артефакты

| Артефакт                         | Файл в `dist/`                      | Как собирается                                                                         |
| -------------------------------- | ----------------------------------- | -------------------------------------------------------------------------------------- |
| Windows x64 portable             | `OmniForge-windows-x64.zip`         | `flutter build windows --release` + упаковка `Release/` (с `engines/`, если загружены) |
| Android universal APK (апдейтер) | `OmniForge-android-universal.apk`   | `flutter build apk --release`                                                          |
| Android arm64                    | `OmniForge-android-arm64-v8a.apk`   | `flutter build apk --release --split-per-abi`                                          |
| Android armv7                    | `OmniForge-android-armeabi-v7a.apk` | то же                                                                                  |
| Манифест обновлений              | `omniforge_update.json`             | `node scripts/generate_update_manifest.mjs --dist dist ...`                            |
| Контрольные суммы                | `SHA256SUMS.txt`                    | генерируется тем же скриптом                                                           |

## Версионирование

- Semver `MAJOR.MINOR.PATCH`, в `pubspec.yaml`: `version: X.Y.Z+N` (N — номер сборки).
- В CI `build = N + GITHUB_RUN_NUMBER − 1` (монотонно растёт с каждым запуском), `version` — из `pubspec.yaml`.
- Перед релизом: обнови `pubspec.yaml`, `README.md`/`PROGRESS.md`, проверь полный quality gate.

## CI (`.github/workflows/build.yml`)

- Триггеры: `push` в `main` и теги `v*`, `pull_request`, **`workflow_dispatch`** (кнопка **Run workflow**, input
  `publish=true` по умолчанию).
- Job'ы: `meta` (версия/build), `guards` (`of-guard all`, синтаксис плагинов, prettier), `flutter-test` (format/analyze/
  test), `android` (подпись из секретов, universal + split APK, `apksigner verify`), `windows` (release + zip + движки),
  `publish` (Release + `omniforge_update.json` format 2 + `SHA256SUMS.txt` + ветка `updates` с манифестом + ветка
  `dist` с CDN-файлами и частями APK по 18 МиБ + purge jsDelivr). Манифест: файлы ≤ 19 МиБ — целиком в `dist` с
  CDN-зеркалами (jsDelivr → raw.githack → raw.githubusercontent), большие файлы — `parts[]` с SHA-256 каждой части.
- Ветка `auto-latest` — rolling prerelease для `main` и ручного запуска; тег `vX.Y.Z` — стабильный Release (`--latest`).
- Секреты Android: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
  `ANDROID_KEY_PASSWORD`; локальный бэкап ключа — `C:\Users\thods\.config\omniforge\` (вне git). Без постоянного ключа
  обновление APK поверх установленного приложения невозможно.
- Переменная `UPDATE_MIRROR_TEMPLATES` (необязательно) — свои зеркала через запятую, шаблон `{url}`.

## Процедура релиза

1. Проверь версию и полный quality gate (`/check`, `node scripts/of-guard.mjs all`, `flutter analyze/test`).
2. Закоммить и пуш в `main`; дождись зелёного `Build & Release` (`gh run list -R thodstein/omniforge -L 5`,
   `gh run watch <id> --exit-status`).
3. Для стабильного релиза — тег `vX.Y.Z` на зелёном коммите (`git tag vX.Y.Z && git push origin vX.Y.Z`) или ручной
   запуск workflow (кнопка) — публикуется `auto-latest`.
4. Проверь: `gh release view auto-latest -R thodstein/omniforge --json assets,body` (или `vX.Y.Z`); наличие всех
   ассетов, `omniforge_update.json` с `size` + `sha256` + `mirrors`; манифест с зеркал:
   `curl.exe -s https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` и
   `curl.exe -s https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json`.
5. Проверь подпись APK в логе `android`-job'а (`apksigner verify`), а для Windows — что zip содержит `.exe` и
   `data/`/`engines/`.
6. Запиши итог в `PROGRESS.md` и память (`project_learn`).

## Проверка обновления в приложении

«Настройки → Обновления → Проверить обновления»: проверка идёт параллельно по всем источникам манифеста
(raw.githack → raw.githubusercontent → jsDelivr → Releases `auto-latest` → `latest`); загрузка —
по цепочке «GitHub Releases → зеркала из манифеста → шаблоны `gh-proxy.com`, `ghproxy.net`, `gh-proxy.org`,
`ghfile.geekertao.top`» с проверкой
размера и SHA-256. На Windows файл сохраняется в «Загрузки» и открывается Проводником; на Android — APK передаётся в
системный установщик через MethodChannel `com.thodstein.omniforge/updater` (FileProvider). Фоновых проверок нет.

## Откат и хотфикс

- Хотфикс: минимальное исправление + тест на регрессию, патч-версия `X.Y.Z+1`, обычный цикл CI.
- Не переписывать историю; старые релизы не удалять без явной просьбы. При проблеме с ключом подписи Android —
  сообщить пользователю (обновление потребует переустановки).
