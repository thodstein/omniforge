# OmniForge — обновления по явной кнопке и зеркала

> Требование владельца: автообновление **по явной кнопке во всех версиях приложения**, с зеркалами, чтобы работало без
> VPN. Реализация: `lib/features/updates/`, `scripts/generate_update_manifest.mjs`, `.github/workflows/build.yml`.

## 1. Принципы

- **Только по кнопке.** «Настройки → Обновления → Проверить обновления». Фоновых проверок, авто-загрузок и скрытых
  установок нет: сеть используется исключительно после нажатия пользователя (инвариант Offline-First).
- **Работает без VPN.** Манифест публикуется в несколько независимых источников, которые опрашиваются **параллельно**;
  файлы скачиваются по цепочке «GitHub Releases → зеркала из манифеста → шаблоны зеркал (`gh-proxy.com`,
  `ghproxy.net`, `gh-proxy.org`, `ghfile.geekertao.top`)». Если хотя бы один источник/зеркало доступен — обновление
  находится и скачивается.
- **Целостность.** В манифесте для каждого файла указаны `size` и `sha256`; приложение проверяет оба параметра и при
  ошибке переходит к следующему зеркалу.
- **Все версии приложения:**
  - **Windows x64** — portable ZIP: сохраняется в «Загрузки» (или temp), открывается Проводником; пользователь
    распаковывает архив поверх файлов приложения (данные и настройки хранятся отдельно и сохраняются).
  - **Android** — universal APK: сохраняется во временный каталог, передаётся в `MethodChannel
com.thodstein.omniforge/updater` → `FileProvider` + системный установщик пакетов (`REQUEST_INSTALL_PACKAGES`).
    APK подписываются стабильным ключом из секретов репозитория, поэтому устанавливаются поверх предыдущей версии.
  - Split-APK (`arm64-v8a`, `armeabi-v7a`) публикуются для ручной установки и обновляются по тому же манифесту.

## 2. Формат `omniforge_update.json`

Генерируется `scripts/generate_update_manifest.mjs` в `publish`-job и кладётся в Release, ветку `updates` и
`SHA256SUMS.txt`:

```json
{
  "format": 1,
  "version": "0.1.0",
  "build": 1,
  "release_tag": "auto-latest",
  "released_at": "2026-12-26T12:00:00Z",
  "notes": "OmniForge 0.1.0 (сборка 1)…",
  "assets": {
    "android": {
      "file_name": "OmniForge-android-universal.apk",
      "size": 123456789,
      "sha256": "…",
      "url": "https://github.com/thodstein/omniforge/releases/download/auto-latest/OmniForge-android-universal.apk",
      "mirrors": ["https://gh-proxy.com/https://github.com/…", "…"]
    },
    "android_arm64": { "…": "OmniForge-android-arm64-v8a.apk" },
    "android_armv7": { "…": "OmniForge-android-armeabi-v7a.apk" },
    "windows": { "…": "OmniForge-windows-x64.zip" }
  }
}
```

Ключи `assets`: `android` (universal APK — используется апдейтером на Android), `android_arm64` / `android_armv7`
(split APK), `windows` (portable ZIP — используется апдейтером на Windows). Отсутствующие в `dist/` файлы опускаются.

## 3. Источники манифеста (`AppConfig.defaultManifestUrls`)

Опрашиваются параллельно, таймаут 8 с на источник, выбирается самый свежий валидный манифест (semver, при равенстве —
числовой `build`):

1. `https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` (CDN, кэш сбрасывается purge-запросом
   после публикации; CDN обычно доступен без VPN);
2. `https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json`;
3. `https://github.com/thodstein/omniforge/releases/download/auto-latest/omniforge_update.json`;
4. `https://github.com/thodstein/omniforge/releases/latest/download/omniforge_update.json`.

Переопределение: `--dart-define=OMNIFORGE_UPDATE_MANIFEST_URLS=url1,url2` (через запятую или перевод строки).

## 4. Логика клиента

- `UpdateManifest` / `UpdateAsset` (`lib/features/updates/update_manifest.dart`) — разбор JSON, `candidateUrls(templates)`.
- `UpdateService` (`update_service.dart`):
  - `checkForUpdates()` — параллельный опрос всех источников манифеста, выбор новейшего, сравнение с текущей версией
    (`AppVersion` из `package_info_plus`/`--dart-define`).
  - `downloadAndInstall(manifest, onProgress)` — перебор кандидатов URL (основной → зеркала манифеста → шаблоны
    зеркал), потоковая загрузка с прогрессом, проверка `size` и `sha256`, затем платформенная установка.
- `UpdateController` — состояния `idle → checking → available | upToDate | error; available → downloading → done | error`,
  русские сообщения об ошибках.
- `IoUpdateInstaller`:
  - **Android:** `getTemporaryDirectory()/omniforge-update.apk` → `MethodChannel('com.thodstein.omniforge/updater')`
    `installApk` → `MainActivity.kt` (FileProvider + `ACTION_VIEW`/`ACTION_INSTALL_PACKAGE`), при отсутствии канала —
    открытие ссылки на скачивание.
  - **Windows/desktop:** сохранение ZIP в «Загрузки» → `launchUrl(Uri.file(path))` открывает Проводник; сообщение
    пользователю о распаковке поверх приложения.
- Платформенный ключ: `android` на Android, `windows` на Windows (переопределяется для тестов).

## 5. CI/CD (`.github/workflows/build.yml`)

- **Кнопка «Run workflow»** (`workflow_dispatch`, `publish=true` по умолчанию): полная сборка + публикация
  rolling-prerelease `auto-latest` и обновление ветки `updates`.
- **Push тега `vX.Y.Z`** — стабильный GitHub Release (`--latest`).
- **Push в `main`** — сборка и обновление `auto-latest`; **PR** — только проверки `guards`, `flutter-test`, `windows-build`,
  `android-build` без публикации.
- **Job'ы:**
  - `meta` — версия из `pubspec.yaml` и монотонный build = build из pubspec + `GITHUB_RUN_NUMBER` − 1;
  - `guards` — `node scripts/of-guard.mjs all` (Rust guard CLI), синтаксис плагинов (Node 24), prettier;
  - `flutter-test` — `dart format --output=none --set-exit-if-changed`, `flutter analyze --no-pub`, `flutter test --no-pub`;
  - `android` — подпись из секретов (`ANDROID_KEYSTORE_BASE64` → `android/app/upload-keystore.jks` +
    `android/key.properties`), universal APK + split APK (`arm64-v8a`, `armeabi-v7a`), проверка подписи `apksigner`;
  - `windows` — `flutter build windows --release` → `OmniForge-windows-x64.zip`. При ручном запуске с включённым
    input `bundle_engines` (по умолчанию выключен, скачивает ~500 МБ) шаг `fetch_engines.ps1 -WhisperModel none
-SkipSmokeTest` кладёт в архив движки `engines/` и ONNX-модели, чтобы ZIP работал офлайн «из коробки»;
  - `publish` — `scripts/generate_update_manifest.mjs` → `omniforge_update.json` + `SHA256SUMS.txt`; GitHub Release
    (`auto-latest` prerelease или `vX.Y.Z` latest), ветка `updates`, purge jsDelivr.

## 6. Секреты и переменные репозитория

- `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` — постоянный ключ
  подписи. Локальный бэкап: `C:\Users\thods\.config\omniforge\` (вне git). Без него Android не установит обновление
  поверх установленного приложения.
- `UPDATE_MIRROR_TEMPLATES` (переменная, необязательная) — свой список зеркал через запятую/перевод строки, шаблон
  `{url}`. По умолчанию — три публичных gh-прокси.

## 7. Проверка после публикации

```powershell
gh release view auto-latest -R thodstein/omniforge --json assets,body
curl.exe -s https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json
curl.exe -s https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json
```

Локально логика проверяется юнит-тестами `test/features/updates/update_service_test.dart` (несколько источников, самый
свежий манифест, зеркала, несовпадение SHA-256, зеркало-фолбэк, отсутствие ассета) и widget-тестом настроек с кнопкой
«Проверить обновления».

## 8. Проверка зеркал (2026-12-26)

Проверено HEAD-запросами к `OmniForge-windows-x64.zip` (размер 15 319 896 байт) из релиза `auto-latest`:

| Зеркало                              | Статус                                                |
| ------------------------------------ | ----------------------------------------------------- |
| GitHub Releases (основной)           | 200, 15 319 896 байт                                  |
| `https://gh-proxy.com/{url}`         | 200, размер совпадает                                 |
| `https://ghproxy.net/{url}`          | 200, размер совпадает                                 |
| `https://gh-proxy.org/{url}`         | 200, размер совпадает                                 |
| `https://ghfile.geekertao.top/{url}` | 200, размер совпадает                                 |
| `https://v6.gh-proxy.com/{url}`      | 200, размер совпадает (резерв)                        |
| `https://ghfast.top/{url}`           | DNS не резолвится — исключён из шаблонов по умолчанию |

Манифест проверен через `https://cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` и
`https://raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json` (оба 200, одинаковое содержимое,
`version`/`build`/`sha256`/`size`/`mirrors` заполнены). Список зеркал переопределяется переменной репозитория
`UPDATE_MIRROR_TEMPLATES` или `--dart-define=OMNIFORGE_UPDATE_MIRROR_TEMPLATES`.
