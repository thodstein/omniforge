# AGENTS.md — OmniForge

Операционные правила для AI-агентов в репозитории **OmniForge** — персонального локального кроссплатформенного
комбайна для работы с документами, OCR, изображениями, медиа и архивами (Windows 10/11 x64 + Android API 26+).

- **Источник требований:** `SPEC.md` (полное ТЗ), `INTEGRATION_API.md` (REST/WS/CLI/Android IPC, `.omniforge.json`),
  `AGENT_PLAYBOOK.md` (мастер-промпт, манифест движков, чек-листы этапов), `FETCH_SCRIPTS.md` (скрипты движков).
  Копии — в `docs/01_SPEC.md` … `docs/04_FETCH_SCRIPTS.md`.
- **Архитектура:** `ARCHITECTURE.md`. **Статус этапов:** `PROGRESS.md`. **Память:** `docs/AGENTS-MEMORY.md`.
- **Репозиторий:** `https://github.com/thodstein/omniforge` (public, `origin`, ветка `main`).
- **Общение с пользователем:** по-русски, структурно и практически. Все строки UI приложения — на русском.

## 1. Жёсткие инженерные ограничения (не нарушать)

1. **Python — только в разрешённых сервисных инструментах.** По прямому разрешению пользователя (2027-01-02)
   Python разрешён для сервисных скриптов в `tools/` (например, `tools/donor_sync/` — обновление донорского
   контента), необязательных локальных сайдкаров в `assets/python/` и моста `lib/core/python/` (запуск этих
   сайдкаров как подпроцессов; внешняя сеть не используется). Рантайм приложения — только Dart/Flutter,
   Kotlin/JNI, C/C++, Rust (guard CLI), PowerShell 5.1+/Bash (скрипты загрузки); произвольный Python в прочих
   `lib/`, `android/`, `windows/`, `scripts/` и CI по-прежнему запрещён. Guard: `of-guard no-python` (исключение
   зашито в проверке).
2. **100% Offline-First.** В рантайме приложения запрещены внешние API, телеметрия, аналитика, облачная синхронизация и
   регистрация. Единственная сетевая операция — **явная** проверка обновлений по кнопке (и локальные LAN-функции по
   решению пользователя).
3. **Никаких заглушек и суррогатов:** запрещены `TODO`, `FIXME`, `XXX`, `UnimplementedError`, `throw UnimplementedError`,
   пустые `catch {}`, фиктивные задержки (`Future.delayed` ради имитации работы) и моковые данные в критических путях.
   Guard: `of-guard stubs`.
4. **Строгая этапность (Этапы 1–7)** по `SPEC.md` §7 и `AGENT_PLAYBOOK.md` §5. Переход к следующему этапу — после
   закрытия чек-листа текущего и записи доказательств в `PROGRESS.md`.
5. **Неразрушающая обработка:** исходные файлы — только чтение. Все результаты — через `.omniforge/temp/<job>/`, затем
   SHA-256 + валидация + атомарный перенос в целевой путь. Прямая перезапись — только после явного модального
   подтверждения пользователя.
6. **Ресурсы:** каждый `Process.start` оборачивается в `try/finally`, stdout/stderr читаются неблокирующе (нет deadlock
   pipe), при отмене `CancellationToken` уничтожается всё дерево процессов (`taskkill /F /T /PID` на Windows), все
   `StreamSubscription`, `IOSink`, `RandomAccessFile`, `HttpClient` и FFI-ресурсы закрываются.
7. **Личное использование и доноры:** проект персональный, ограничения GPL/AGPL не применяются; можно изучать и
   заимствовать решения из локальных `donors/` (каталог в `.gitignore`, в коммиты не попадает).

## 2. Архитектурные инварианты

- Flutter 3.50.3 / Dart 3.14.3, Material 3 (светлая/тёмная темы, динамическая палитра), Riverpod 3
  (`Notifier`/`AsyncNotifier`), Drift 2.36 + `sqlite3` 3.x (SQLCipher через hooks).
- Слои: `lib/core/` (инфраструктура), `lib/engines/` (адаптеры движков), `lib/features/` (фичи:
  data/domain/presentation), `lib/integration/` (shelf REST/WS, watchers), `lib/platform/` (MethodChannel/FFI).
- Движки подключаются только через `ProcessingEngineAdapter` (`lib/engines/base_engine.dart`); UI и пайплайны не знают
  о платформе. Пайплайны — через `TaskPipeline`.
- Windows: sidecar-бинарники в `./engines/` (git-ignored) через `ProcessRunner`. Android: Kotlin/JNI нативные
  библиотеки (этапы 2–5).
- Все изменения схемы Drift — с поднятием `schemaVersion`, миграцией `onUpgrade` и
  `dart run build_runner build --delete-conflicting-outputs` (сгенерированные `*.g.dart` коммитятся).
- UI: адаптивный каркас (`NavigationRail` ≥ 760 px ↔ `NavigationBar`), состояния загрузки/пусто/ошибка с «Повторить»,
  тач-таргеты ≥ 48 dp, `Semantics`/tooltip, никаких кнопок без обработчиков.
- Обновления — **только по явной кнопке** в настройках; манифест и файлы доступны через зеркала (см. §6).
- Локализация: русские строки по умолчанию, архитектурная поддержка i18n (см. `lib/core/l10n/`).

## 3. Окружение разработки (Windows)

- Flutter 3.50.3 / Dart 3.14.3 — `D:\tools\flutter\bin`, `D:\tools\flutter\bin\cache\dart-sdk\bin`; обёртки
  `C:\Users\thods\.local\bin\{flutter,dart,java}.cmd`. Проектный плагин `omniforge-tools.ts` добавляет тулчейн в PATH
  shell-команд; при ручном запуске:
  `$env:Path = "D:\tools\flutter\bin;D:\tools\flutter\bin\cache\dart-sdk\bin;C:\Users\thods\.cargo\bin;" + $env:Path`.
- JDK 21 — `D:\tools\jdk-21` (`JAVA_HOME`), Android SDK — `%LOCALAPPDATA%\Android\Sdk` (platform 37, build-tools 36.0.0,
  NDK, cmake, platform-tools, эмулятор), Visual Studio Build Tools 2022 — `D:\BuildTools` (Windows desktop сборки
  доступны).
- Rust/cargo — `C:\Users\thods\.cargo\bin`; Node 24 + npm + глобальный prettier; `gh` CLI (аккаунт `thodstein`,
  scopes `repo`, `workflow`); PowerShell 5.1 (скрипты `.ps1` с кириллицей сохранять в UTF-8 **с BOM**).
- Ключ подписи Android для обновляемых APK: локальный бэкап — `C:\Users\thods\.config\omniforge\` (вне git); секреты
  репозитория: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
  Потеря ключа = невозможность обновить установленный APK поверх.
- Доноры — `donors/<Name>` (9 репозиториев, `scripts/fetch_donors.ps1`); движки — `engines/` и `models/`
  (`scripts/fetch_engines.ps1`). Всё это git-ignored.

## 4. Команды

| Задача                   | Команда                                                                                                                                 |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------- |
| Зависимости              | `powershell -ExecutionPolicy Bypass -File scripts/flutter_pub_get.ps1` (на Windows без Developer Mode; на Linux/CI — `flutter pub get`) |
| Форматирование Dart      | `dart format lib test`                                                                                                                  |
| Статический анализ       | `flutter analyze --no-pub` (**0 issues**)                                                                                               |
| Тесты                    | `flutter test --no-pub` (или конкретный файл `flutter test --no-pub test/..._test.dart`)                                                |
| Генерация Drift          | `dart run build_runner build --delete-conflicting-outputs`                                                                              |
| Guard-проверки           | `node scripts/of-guard.mjs all` (или `structure`, `no-python`, `stubs`, `secrets`, `skills`, `docs`)                                    |
| Проверки по изменениям   | инструмент `project.verify` (Code Mode: `tools.project.verify({})`) или `/verify`                                                       |
| Синтаксис плагинов       | `node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts`                                                                         |
| Prettier                 | `npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md`                            |
| Локальная сборка Windows | `flutter build windows --release`                                                                                                       |
| Локальная сборка Android | `flutter build apk --debug --no-pub` (или `--release`)                                                                                  |
| CI вручную (кнопка)      | `gh workflow run build.yml -R thodstein/omniforge`                                                                                      |
| Статус CI                | `gh run list -R thodstein/omniforge -L 5`, `gh run watch <id> --exit-status`                                                            |
| Релизы                   | `gh release list -R thodstein/omniforge -L 10`, `gh release view auto-latest --json assets,body`                                        |
| Движки / доноры          | `powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -UpdateLock`, `... fetch_donors.ps1`                                |

## 5. Протокол работы агента

1. **Перед задачей:** прочитай `AGENTS.md`, `PROGRESS.md`, `docs/AGENTS-MEMORY.md` и релевантные разделы ТЗ; загрузи
   профильные навыки (`omniforge-*`, `flutter-quality`, `orchestration`, `max-execution`, `self-learning` и др.).
2. **План:** составь `todowrite`-план с измеримыми критериями; для крупных задач используй `/max` (параллельные
   субагенты: `researcher`/`explore`, `architect`, `flutter-dev`, `implementer`, затем `reviewer`, `security-reviewer`,
   `verifier`). Никогда не давай двум агентам одни и те же файлы.
3. **Реализация:** полный цикл — код + интеграция + ошибки/пустые состояния/загрузка + русские строки + тесты. Новые
   зависимости — только осознанно и с фиксацией в `ARCHITECTURE.md`.
4. **Проверки:** после изменений — `dart format`, `flutter analyze --no-pub` (0 issues), `flutter test --no-pub`,
   `node scripts/of-guard.mjs all`; при изменении обвязки — синтаксис плагинов и prettier. Не отчитывайся об успехе,
   пока проверки реально не пройдены; внешние ограничения фиксируй честно как `BLOCKED` с причиной.
5. **CI:** после пуша дождись зелёного `Build & Release` (`gh run watch <id> --exit-status`); при падении разбери лог
   (`gh run view <id> --log-failed`), исправь причину, добавь тест на регрессию (навык `ci-triage`).
6. **Память:** после задачи запиши 0–3 дорогостоящих факта через `project_learn` (области: `core`, `engines`, `pdf`,
   `ocr`, `image`, `media`, `archive`, `office`, `updates`, `ui`, `db`, `security`, `tests`, `ci`, `harness`, `process`);
   процедуру из 3+ шагов — навыком через `project_learn_skill`.
7. **Git:** осмысленные коммиты (`feat(scope): ...`, `fix(...)`, `ci(...)`, `docs(...)`); не коммить секреты, `donors/`,
   `engines/`, `models/`, ключи `*.jks`, `android/key.properties`, `build/`, `.dart_tool/`, временные файлы. После работы
   `git status` должен быть чистым. Не делай `git reset --hard`, `git clean -fd`, `rm -rf` без явной просьбы.
8. **Завершение:** обнови `PROGRESS.md` (что сделано, команды → PASS/FAIL/BLOCKED), при необходимости `ARCHITECTURE.md`
   и память. Отчёт: результат, доказательства проверок, ограничения, следующий шаг.

## 6. Обновления по кнопке и зеркала

- Кнопка «Проверить обновления» в «Настройки → Обновления» (все версии: Windows, Android). Проверка — только по клику.
- Источники манифеста: `raw.githack.com/thodstein/omniforge/updates/omniforge_update.json` →
  `raw.githubusercontent.com/thodstein/omniforge/updates/omniforge_update.json` →
  `cdn.jsdelivr.net/gh/thodstein/omniforge@updates/omniforge_update.json` → Releases
  (`auto-latest/omniforge_update.json`, `latest/omniforge_update.json`); опрашиваются параллельно, берётся самый свежий.
- Файлы: основной URL GitHub Releases → зеркала из манифеста (CDN-ветка `dist`: jsDelivr для файлов ≤ 19 МиБ, части
  APK по 18 МиБ, raw.githack и raw.githubusercontent) → gh-прокси `gh-proxy.com`, `ghproxy.net`, `gh-proxy.org`,
  `ghfile.geekertao.top`
  (переопределяются `UPDATE_MIRROR_TEMPLATES` / `--dart-define=OMNIFORGE_UPDATE_MIRROR_TEMPLATES`).
- Целостность: `size` + `sha256` каждого ассета (и каждой части в `parts[]`); при ошибке — следующее зеркало. Формат и
  логика — `docs/08_UPDATES.md`.

## 7. Инструменты агента (`.opencode/`)

- **Конфиг:** `.opencode/opencode.jsonc` (форматтеры Dart/Prettier, MCP `browse` + `context7`, permissions, watcher).
- **Агенты:** `architect`, `flutter-dev`, `native-dev`, `implementer`, `researcher`, `reviewer`, `security-reviewer`,
  `verifier`.
- **Команды:** `/max`, `/check`, `/verify`, `/doctor`, `/route`, `/milestone`, `/release`, `/ui-review`,
  `/security-review`, `/fix-ci`, `/learn`.
- **Плагины:**
  - `omniforge-tools.ts` — PATH тулчейна, `project_status`, `project_route`, `project_verify`, резервный
    websearch-провайдер `omniforge-search` (SearXNG);
  - `learning.ts` — `project_learn`, `project_learn_skill`, `project_learn_config` + `context`-хук;
  - `keep-awake.ts` — не даёт Windows заснуть во время длинных сессий и сборок.
- **Навыки:** `omniforge-project`, `omniforge-architecture`, `omniforge-quality`, `omniforge-release-updates`,
  `omniforge-engines`, `omniforge-security`, `omniforge-ui`, `flutter-quality`, `orchestration`, `max-execution`,
  `self-learning`, `web-research`, `ci-triage`. Глобальные: `opencode`, `frontend-design`, `no-slop-ui`,
  `a11y-debugging`, `chrome-devtools`, `playwright-cli`, плагины `opencode-design-system`,
  `@frontendxlab/opencode-visual-inspector`.
- **Guard CLI:** `tools/of-guard` (Rust) + `scripts/of-guard.mjs` (лаунчер, сам собирает release-бинарник при
  изменении исходников).

## 8. Открытые вопросы ТЗ (фиксировать решения в памяти)

- Точные версии/источники движков: часть URL из `FETCH_SCRIPTS.md` устарела (MuPDF 1.24.4, ImageMagick 7.1.1-39,
  RapidOCR-json v0.2.0 `.zip`, HF-репозиторий `monomers/RapidOCR`) — актуальные источники и хеши фиксируются в
  `scripts/engines.lock.json` и памяти.
- Порт локального API: в `INTEGRATION_API.md` — `127.0.0.1:48920`, в `AGENT_PLAYBOOK.md` — `18234`; по умолчанию
  используем `48920` (основная спецификация), порт настраивается.
- LibreOffice Portable и Android-нативные библиотеки (ONNX Runtime, FFmpeg JNI, Pdfium) подключаются на этапах 2–5 по
  мере реальной реализации; до этого они не считаются установленными.
- Android-биометрия (`local_auth`) и Windows Hello: на Windows используется PIN + платформенный мост; биометрия
  Windows Hello реализуется через нативный канал, при недоступности — честный fallback на PIN.

## 9. Полезные ссылки

- `SPEC.md` — полное ТЗ (модули 1–8, этапы 1–7).
- `INTEGRATION_API.md` — REST/WS/CLI/Android Intents, контракт `.omniforge.json`, безопасность API.
- `AGENT_PLAYBOOK.md` — стартовый промпт, манифест движков/доноров, чек-листы приёмки, шаблоны аудита.
- `FETCH_SCRIPTS.md` — исходные скрипты загрузки движков/моделей/доноров.
- `ARCHITECTURE.md`, `PROGRESS.md`, `docs/AGENTS-MEMORY.md`, `docs/07_AGENT_TOOLING.md`, `docs/08_UPDATES.md`.
