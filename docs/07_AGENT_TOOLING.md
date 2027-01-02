# Agent tooling — OmniForge

Инвентаризация агентской обвязки и её происхождение (адаптация лучших практик соседних проектов).

## Источники

| Источник                       | Что взято                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `D:\OmniCinema\.opencode`      | Структура OpenCode V2 обвязки: агенты (`architect`, `flutter-dev`, `implementer`, `researcher`, `reviewer`, `security-reviewer`, `verifier`), команды (`/max`, `/check`-аналоги, `/milestone`, `/release`, `/ui-review`, `/security-review`, `/fix-ci`, `/learn`), плагины `omni-tools.ts` (PATH, `project_status/route/verify`, SearXNG-fallback), `learning.ts`, `keep-awake.ts`, `plugin-syntax-check.cjs`, Rust guard CLI `tools/oc-guard` + лаунчер, навыки `flutter-quality`, `orchestration`, `max-execution`, `self-learning`, `web-research`, `ci-triage`. |
| `D:\NahemShare\.opencode`      | Flutter-специфика: LSP/форматтер Dart, `watch` ignore для `build/`, `.dart_tool/`, `android/.gradle/`, `windows/flutter/ephemeral/`; навык релиза с подписью APK и автообновлением; CI-паттерны (build → release, `auto-release`).                                                                                                                                                                                                                                                                                                                                  |
| `D:\BodyBuildHealth\.opencode` | Идея `keep-awake`, `project-tools`, `task-router`, `quality-gates`, набор команд `/do`, `/quality`, `/verify`.                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `D:\doctracker\.opencode`      | Компактная Flutter-обвязка: learning-плагин, `web-research`, `flutter-quality`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `D:\NahemVPN\.opencode`        | Паттерн мультиагентного разделения (architect/worker/reviewer/qa-verifier/security-reviewer) и команд `/stage`, `/release`, `/check`.                                                                                                                                                                                                                                                                                                                                                                                                                               |

## Что адаптировано под OmniForge

- **Конфиг** `.opencode/opencode.jsonc`: formatтеры Dart/Prettier, MCP `browse` + `context7`, permissions (deny на
  `.env`, `build/`, `.dart_tool/`, `tools/of-guard/target/`, `donors/`, `engines/`, `models/`; ask на `git commit/push`),
  watcher ignore.
- **Агенты:** `architect` (проектирование без правок), `flutter-dev` (зона `lib/`, `test/`, `android/`, `windows/`),
  `native-dev` (Kotlin/C++/JNI/FFI и MethodChannel), `implementer`, `researcher`, `reviewer`, `security-reviewer`,
  `verifier`.
- **Команды:** `/max`, `/check`, `/verify`, `/doctor`, `/route`, `/milestone`, `/release`, `/ui-review`,
  `/security-review`, `/fix-ci`, `/learn`.
- **Плагины:**
  - `omniforge-tools.ts` — PATH (Flutter/Dart, JDK, Rust, Android SDK, локальные обёртки), `ANDROID_HOME`, инструменты
    `project_status`, `project_route`, `project_verify`, резервный websearch-провайдер `omniforge-search` (публичные
    SearXNG-зеркала).
  - `learning.ts` — `project_learn`, `project_learn_skill`, `project_learn_config` + `context`-хук с последними
    записями `docs/AGENTS-MEMORY.md`.
  - `keep-awake.ts` + `scripts/keep-awake.ps1` — удерживает Windows от сна во время сессий и сборок.
- **Навыки:** `omniforge-project`, `omniforge-architecture`, `omniforge-quality`, `omniforge-release-updates`,
  `omniforge-engines`, `omniforge-security`, `omniforge-ui`, `flutter-quality`, `orchestration`, `max-execution`,
  `self-learning`, `web-research`, `ci-triage`.
- **Guard CLI:** `tools/of-guard` (Rust, `regex` + `serde_json`): подкоманды `all`, `structure`, `no-python`, `stubs`,
  `secrets`, `skills`, `docs`. Лаунчер `scripts/of-guard.mjs` пересобирает release-бинарник при изменении исходников.
  Правило `package.json` `verify:guards` вызывает `node scripts/of-guard.mjs all`. Проверка `no-python` по
  разрешению пользователя (2027-01-02) пропускает Python в `tools/` (обновление донорского контента) и
  `assets/python/` (необязательные локальные сайдкары) и строки, явно ссылающиеся на эти пути; остальной код — без
  Python.
- **MCP:** `browse` (локальный браузер, из глобального конфига) и `context7` (документация библиотек).
  Собственный офлайн MCP-сервер приложения — `POST /api/v1/mcp` (JSON-RPC 2.0, инструменты `omniforge_*`,
  см. `INTEGRATION_API.md`), описание — `lib/integration/api/mcp_protocol.dart`.

## Проверка обвязки

```powershell
node scripts/of-guard.mjs all
node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts
npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md
```
