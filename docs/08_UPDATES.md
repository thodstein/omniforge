# OmniForge — обновления по явной кнопке и зеркала

> Требование владельца: автообновление **по явной кнопке во всех версиях приложения**, с зеркалами, чтобы работало без
> VPN. Реализация: `lib/features/updates/`, `scripts/generate_update_manifest.mjs`, `.github/workflows/build.yml`.

## 1. Принципы

- **Только по кнопке.** «Настройки → Обновления → Проверить обновления». Фоновых проверок, авто-загрузок и скрытых
  установок нет: сеть используется исключительно после нажатия пользователя (инвариант Offline-First). Widget-тест
  подтверждает: до нажатия кнопки — 0 сетевых запросов.
- **Работает без VPN.** Манифест публикуется в несколько независимых источников, которые опрашиваются **параллельно**
  (raw.githack → raw.githubusercontent → jsDelivr → GitHub Releases `auto-latest` → `latest`). Файлы скачиваются по
  цепочке:
  1. основной URL GitHub Releases;
  2. зеркала из манифеста: CDN-ветка `dist` (raw.githack → raw.githubusercontent → jsDelivr для файлов ≤ 19 МиБ) и
     публичные gh-прокси (`gh-proxy.com`, `ghproxy.net`, `gh-proxy.org`, `ghfile.geekertao.top` по шаблону `{url}`);
  3. шаблоны зеркал из `AppConfig.mirrorTemplates` (переопределяются `UPDATE_MIRROR_TEMPLATES` /
     `--dart-define=OMNIFORGE_UPDATE_MIRROR_TEMPLATES`).
     `raw.githack.com` (Cloudflare) отдаёт свежее содержимое веток сразу, тогда как jsDelivr может задерживать обновление
     branch-alias после force-push — поэтому jsDelivr идёт последним, а несовпадение SHA-256 автоматически переключает
     клиент на следующего кандидата.
- **Большие файлы — по частям через CDN.** jsDelivr отдаёт файлы из GitHub-веток до 20 МиБ. Поэтому APK > 19 МиБ
  публикуются в ветке `dist` **частями по 18 МиБ** (`OmniForge-android-universal.apk.part01`, `.part02`, …), каждая
  часть доступна через jsDelivr, raw.githack и raw.githubusercontent. Приложение скачивает части (с фолбэком между
  CDN), проверяет SHA-256 каждой части, собирает файл локально и проверяет итоговый SHA-256. Windows ZIP (≈15 МиБ)
  укладывается в лимит целиком и отдаётся jsDelivr/raw.githack/raw без нарезки.
- **Целостность.** В манифесте для каждого файла указаны `size` и `sha256`, для каждой части — свои `size`/`sha256`;
  при ошибке приложение переходит к следующему зеркалу/части.
- **Все версии приложения:**
  - **Windows x64** — portable ZIP: сохраняется в «Загрузки», открывается Проводником; пользователь распаковывает архив
    поверх файлов приложения (данные и настройки хранятся отдельно и сохраняются).
  - **Android** — universal APK: сохраняется во временный каталог, передаётся в `MethodChannel
com.thodstein.omniforge/updater` → `FileProvider` + системный установщик пакетов (`REQUEST_INSTALL_PACKAGES`).
    APK подписываются стабильным ключом из секретов репозитория, поэтому устанавливаются поверх предыдущей версии.
  - Split-APK (`arm64-v8a`, `armeabi-v7a`) публикуются в Releases для ручной установки и также описаны в манифесте.

## 2. Формат `omniforge_update.json` (format 2)

Генерируется `scripts/generate_update_manifest.mjs` в `publish`-job и кладётся в Release, ветку `updates`,
CDN-ветку `dist` и `SHA256SUMS.txt`:

```json
{
  "format": 2,
  "version": "0.1.0",
  "build": 1,
  "release_tag": "auto-latest",
  "released_at": "2026-12-26T12:00:00Z",
  "notes": "OmniForge 0.1.0 (сборка 1)…",
  "cdn": { "branch": "dist", "part_size": 18874368 },
  "assets": {
    "android": {
      "file_name": "OmniForge-android-universal.apk",
      "size": 70146580,
      "sha256": "…",
      "url": "https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-android-universal.apk",
      "mirrors": ["https://gh-proxy.com/https://github.com/…", "…"],
      "parts": [
        {
          "file_name": "OmniForge-android-universal.apk.part01",
          "size": 18874368,
          "sha256": "…",
          "urls": [
            "https://raw.githack.com/thodstein/omniforge/dist/OmniForge-android-universal.apk.part01",
            "https://raw.githubusercontent.com/thodstein/omniforge/dist/OmniForge-android-universal.apk.part01",
            "https://cdn.jsdelivr.net/gh/thodstein/omniforge@dist/OmniForge-android-universal.apk.part01"
          ]
        }
      ]
    },
    "android_arm64": { "…": "OmniForge-android-arm64-v8a.apk" },
    "android_armv7": { "…": "OmniForge-android-armeabi-v7a.apk" },
    "windows": {
      "file_name": "OmniForge-windows-x64.zip",
      "size": 15319896,
      "sha256": "…",
      "url": "https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-windows-x64.zip",
      "mirrors": [
        "https://raw.githack.com/thodstein/omniforge/dist/OmniForge-windows-x64.zip",
        "https://raw.githubusercontent.com/thodstein/omniforge/dist/OmniForge-windows-x64.zip",
        "https://cdn.jsdelivr.net/gh/thodstein/omniforge@dist/OmniForge-windows-x64.zip",
        "https://gh-proxy.com/https://github.com/…"
      ]
    }
  }
}
```

Ключи `assets`: `android` (universal APK — используется апдейтером на Android), `android_arm64` / `android_armv7`
(split APK), `windows` (portable ZIP — используется апдейтером на Windows). Отсутствующие в `dist/` файлы опускаются.
Поле `parts` присутствует только у файлов > 19 МиБ; поле `mirrors` у таких файлов содержит gh-прокси (CDN-зеркала — у
частей в `parts[].urls`).

## 3. Источники манифеста (`AppConfig.manifestUrls`)

Опрашиваются параллельно, таймаут 8 с на источник, выбирается самый свежий валидный манифест (semver, при равенстве —
числовой `build`):

1. `https://raw.githack.com/thodstein/omniforge/updates/omniforge_update.json` (Cloudflare, свежий контент ветки сразу);
2. `https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json`;
3. `https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` (jsDelivr; после публикации CI вызывает
   purge с повторами, но branch-alias кэш может обновляться с задержкой — устаревший манифест проигрывает более свежему
   из других источников);
4. `https://github.com/thodstein/omniforge/releases/download/auto-latest/omniforge_update.json`;
5. `https://github.com/thodstein/omniforge/releases/latest/download/omniforge_update.json` (работает после появления
   стабильного релиза `vX.Y.Z`).

Переопределение: `--dart-define=OMNIFORGE_UPDATE_MANIFEST_URLS=url1,url2` (через запятую или перевод строки).

## 4. Логика клиента

- `UpdateManifest` / `UpdateAsset` / `UpdateAssetPart` (`lib/features/updates/update_manifest.dart`) — разбор JSON
  (format 1 и 2), `candidateUrls(templates)`, `isChunked`.
- `UpdateService` (`update_service.dart`):
  - `checkForUpdates()` — параллельный опрос всех источников манифеста, выбор новейшего, сравнение с текущей версией
    (`AppVersion` из `package_info_plus`).
  - `downloadAndInstall(manifest, onProgress)`:
    - обычный ассет — перебор кандидатов URL (основной → зеркала манифеста → шаблоны), потоковая загрузка на диск с
      прогрессом, проверка `size` и `sha256`, передача установщику;
    - chunked-ассет — последовательная загрузка частей с фолбэком `urls` части → `AppConfig.cdnUrlsFor(fileName)`
      (raw.githack → raw.githubusercontent → jsDelivr), проверка размера и SHA-256 каждой части, склейка в один файл,
      проверка итогового размера и SHA-256, передача установщику; временные части и сборка удаляются в `finally`.
- `UpdateController` — состояния `idle → checking → available | upToDate | error; available → downloading → done | error`,
  русские сообщения, прогресс в процентах.
- `IoUpdateInstaller`:
  - **Android:** копирует проверенный APK в `getTemporaryDirectory()/updates/omniforge-update.apk` → `MethodChannel
('com.thodstein.omniforge/updater')` `installApk` → `MainActivity.kt` (проверка пути внутри `cache/updates`,
    `FileProvider`, разрешение «Установка неизвестных приложений», автопродолжение в `onResume`), при отсутствии канала —
    открытие ссылки на скачивание.
  - **Windows/desktop:** сохранение ZIP в «Загрузки» → `launchUrl(Uri.file(path))` открывает Проводник; сообщение
    пользователю о распаковке поверх приложения.
- Платформенный ключ: `android` на Android, `windows` на Windows (переопределяется для тестов).

## 5. CI/CD (`.github/workflows/build.yml`)

- **Кнопка «Run workflow»** (`workflow_dispatch`, input `publish=true` по умолчанию, опциональный `bundle_engines`) —
  полная сборка + публикация rolling-prerelease `auto-latest` и обновление веток `updates`/`dist`.
- **Push тега `vX.Y.Z`** — стабильный GitHub Release (`--latest`).
- **Push в `main`** — сборка и обновление `auto-latest`; **PR** — только проверки без публикации.
- **Job'ы:**
  - `meta` — версия из `pubspec.yaml` и монотонный build = build из pubspec + `GITHUB_RUN_NUMBER` − 1;
  - `guards` — `node scripts/of-guard.mjs all` (Rust guard CLI), синтаксис плагинов (Node 24), prettier;
  - `flutter-test` (ubuntu) — `flutter pub get`, `dart format --output=none --set-exit-if-changed`, `flutter analyze
--no-pub`, `flutter test --no-pub`;
  - `android` (ubuntu) — подпись из секретов (`ANDROID_KEYSTORE_BASE64` → `android/app/upload-keystore.jks` +
    `android/key.properties`), universal APK + split APK (`arm64-v8a`, `armeabi-v7a`) с ретраями, `apksigner verify`;
  - `windows` (windows-latest) — `flutter build windows --release` → `OmniForge-windows-x64.zip`. Патчи оконных плагинов
    лежат в `packages/` (`flutter_secure_storage_windows` без ATL, `local_auth_windows` с макросом подавления C2338 для
    VS 2026). При ручном запуске с `bundle_engines=true` шаг `fetch_engines.ps1 -WhisperModel none -SkipSmokeTest`
    кладёт в архив движки `engines/` и ONNX-модели (≈500 МБ загрузки, по умолчанию выключено);
  - `publish` — `node scripts/generate_update_manifest.mjs --dist dist --cdn-dir dist-cdn --cdn-branch dist ...` →
    `omniforge_update.json` + `SHA256SUMS.txt`; GitHub Release (`auto-latest` prerelease или `vX.Y.Z` latest); ветка
    `updates` (только манифест) + purge jsDelivr (3 попытки); ветка `dist` (CDN-файлы: целые файлы ≤ 19 МиБ и части
    APK) + purge jsDelivr по каждому файлу.

## 6. Секреты и переменные репозитория

- `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` — постоянный ключ
  подписи. Локальный бэкап: `C:\Users\thods\.config\omniforge\` (вне git). Без него Android не установит обновление
  поверх установленного приложения.
- `UPDATE_MIRROR_TEMPLATES` (переменная, необязательная) — свой список gh-прокси через запятую/перевод строки, шаблон
  `{url}`. По умолчанию — 4 публичных прокси (см. §8).

## 7. Проверка после публикации

```powershell
gh release view auto-latest -R thodstein/omniforge --json assets,body
curl.exe -s https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json
curl.exe -s https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json
curl.exe -sI https://cdn.jsdelivr.net/gh/thodstein/omniforge@dist/OmniForge-windows-x64.zip
curl.exe -sI https://raw.githack.com/thodstein/omniforge/dist/OmniForge-android-universal.apk.part01
```

Локально логика проверяется юнит-тестами `test/features/updates/update_service_test.dart` (параллельные источники,
самый свежий манифест, зеркала, несовпадение SHA-256/размера, chunked-загрузка с фолбэком между CDN, ошибка части,
ошибка итоговой сборки, очистка временных файлов) и widget-тестами `test/widget/app_test.dart` (кнопка «Проверить
обновления» — единственный триггер сети; состояния «доступно», «ошибка»).

## 8. Проверка зеркал и CDN (2026-12-26)

Замеры с машины разработки (без VPN), релиз `auto-latest`:

| Источник                                                      | Проверка                                  | Результат                                                                         |
| ------------------------------------------------------------- | ----------------------------------------- | --------------------------------------------------------------------------------- |
| GitHub Releases (основной)                                    | HEAD zip 15 319 896 Б                     | 200, быстро                                                                       |
| `cdn.jsdelivr.net/gh/...@dist/…`                              | файл 17 МиБ / файл 24 МиБ                 | 17 МиБ — 200 (4,5 с); 24 МиБ — 403 (лимит 20 МиБ) → APK режутся на части ≤ 18 МиБ |
| `raw.githack.com/.../dist/…`                                  | range-запросы 17 МиБ и 24 МиБ             | 206, 1,7–2,2 с — работает для больших файлов                                      |
| `raw.githubusercontent.com/.../dist/…`                        | range-запросы 17 МиБ и 24 МиБ             | 206, 1,9–2,4 с                                                                    |
| `gh-proxy.com/{url}`                                          | HEAD zip / range 512 КБ / полная загрузка | 200 / 19 КБ за 25 с / 17 КБ за 180 с (деградация)                                 |
| `ghproxy.net/{url}`                                           | HEAD zip / range 512 КБ                   | 200 / 0 Б (таймаут)                                                               |
| `gh-proxy.org/{url}`                                          | HEAD zip / range 512 КБ / полная загрузка | 200 / 512 КБ за 2 с / 17 КБ за 180 с (обрыв)                                      |
| `ghfile.geekertao.top/{url}`                                  | HEAD zip / range 512 КБ                   | 200 / 19 КБ за 25 с                                                               |
| `ghfast.top/{url}`                                            | DNS                                       | не резолвится — исключён из шаблонов                                              |
| `cdn.jsdelivr.net/gh/...@updates/omniforge_update.json`       | GET                                       | 200, после purge отдаёт свежий build                                              |
| `raw.githubusercontent.com/.../updates/omniforge_update.json` | GET                                       | 200, свежий build                                                                 |

Вывод: публичные gh-прокси из этого региона ненадёжны для больших файлов, поэтому основной «зеркальный» контур без VPN —
CDN-ветка `dist` (raw.githack и raw.githubusercontent для любых размеров и частей APK; jsDelivr для файлов ≤ 19 МиБ).
Список gh-прокси остаётся дополнительным резервом и настраивается через `UPDATE_MIRROR_TEMPLATES`.

**Наблюдение по свежести (релиз `v0.1.0`, build 5):** после публикации тега `raw.githack.com`, `raw.githubusercontent.com`
и `github.com/.../raw/updates/...` сразу отдавали build 5 (`tag=v0.1.0`), тогда как
`cdn.jsdelivr.net/gh/...@updates/omniforge_update.json` продолжал отдавать build 4 (`tag=auto-latest`) даже после
повторного purge (branch-alias кэш jsDelivr обновляется с задержкой). Поэтому порядок источников изменён:
raw.githack → raw.githubusercontent → jsDelivr; аналогично для файлов/частей `dist` первыми идут raw.githack и
raw.githubusercontent, jsDelivr — последним (устаревший файл всё равно отсеивается проверкой SHA-256).
