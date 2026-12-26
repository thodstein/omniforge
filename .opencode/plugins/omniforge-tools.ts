/**
 * Project toolkit for OmniForge (OpenCode V2 plugin).
 *
 * - Adds the local toolchain (Flutter/Dart, JDK, Rust, Android SDK, user wrappers) to PATH and sets
 *   ANDROID_HOME for every shell command, so agents do not depend on the inherited environment.
 * - Registers a fallback websearch provider `omniforge-search` (public SearXNG pool) for when the global
 *   `local-bing` provider is rate-limited or blocked.
 * - Tools (namespace `project`):
 *     status — toolchain, SDK and repo-readiness table (flutter/dart/cargo/node/java/adb/gh/git)
 *     route  — deterministic first-pass map for a task: domains → skills, docs, paths, checks
 *     verify — run the checks the changed files require (guard CLI, flutter analyze/test,
 *              plugin syntax, prettier) and return a per-step PASS/FAIL report
 *
 * Adapted from D:\OmniCinema\.opencode\plugins\omni-tools.ts (which itself builds on
 * D:\NahemShare\.opencode\plugins\lan-sync-tools.ts and D:\BodyBuildHealth\.opencode\plugins\project-tools.ts).
 * Loaded automatically from `.opencode/plugins/`.
 */
import { Plugin } from "@opencode/plugin";
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const FLUTTER_BIN = "D:\\tools\\flutter\\bin";
const DART_BIN = "D:\\tools\\flutter\\bin\\cache\\dart-sdk\\bin";
const JDK_BIN = "D:\\tools\\jdk-21\\bin";
const CARGO_BIN = join(homedir(), ".cargo", "bin");
const LOCAL_BIN = join(homedir(), ".local", "bin");
const ANDROID_SDK = join(
  process.env.LOCALAPPDATA ?? join(homedir(), "AppData", "Local"),
  "Android",
  "Sdk",
);
const PRETTIER_CJS = join(
  process.env.APPDATA ?? join(homedir(), "AppData", "Roaming"),
  "npm",
  "node_modules",
  "prettier",
  "bin",
  "prettier.cjs",
);

const OUTPUT_TAIL = 3500;
const SUCCESS_TAIL = 800;

type SearchResult = {
  url: string;
  title: string;
  content: string;
  time: Record<string, unknown>;
};

const SEARX_INSTANCES = [
  "https://searx.be",
  "https://search.inetol.net",
  "https://searx.tiekoetter.com",
];

function extraPathDirs(): string[] {
  return [
    FLUTTER_BIN,
    DART_BIN,
    JDK_BIN,
    CARGO_BIN,
    LOCAL_BIN,
    join(ANDROID_SDK, "platform-tools"),
    join(ANDROID_SDK, "emulator"),
    join(ANDROID_SDK, "cmdline-tools", "latest", "bin"),
  ].filter((dir) => existsSync(dir));
}

function toolEnv(): NodeJS.ProcessEnv {
  const env = { ...process.env };
  const current = env.Path ?? env.PATH ?? "";
  const lower = current.toLowerCase();
  const missing = extraPathDirs().filter(
    (dir) => !lower.includes(dir.toLowerCase()),
  );
  if (missing.length > 0) {
    const next = `${missing.join(";")};${current}`;
    env.PATH = next;
    env.Path = next;
  }
  if (existsSync(ANDROID_SDK)) {
    if (!env.ANDROID_HOME) env.ANDROID_HOME = ANDROID_SDK;
    if (!env.ANDROID_SDK_ROOT) env.ANDROID_SDK_ROOT = ANDROID_SDK;
  }
  if (existsSync(JDK_BIN) && !env.JAVA_HOME)
    env.JAVA_HOME = "D:\\tools\\jdk-21";
  return env;
}

interface StepResult {
  label: string;
  command: string;
  ok: boolean;
  code: number | null;
  seconds: number;
  output: string;
  skipped?: boolean;
}

function tail(text: string, limit: number): string {
  if (!text) return "";
  return text.length > limit ? `…\n${text.slice(-limit)}` : text;
}

function run(command: string, cwd: string, timeout = 900_000): StepResult {
  const started = Date.now();
  const result = spawnSync(command, {
    cwd,
    shell: true,
    encoding: "utf8",
    timeout,
    maxBuffer: 64 * 1024 * 1024,
    env: toolEnv(),
  });
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`.trim();
  return {
    label: "",
    command,
    ok: result.status === 0,
    code: result.status,
    seconds: Math.round((Date.now() - started) / 1000),
    output,
  };
}

function formatResults(title: string, results: StepResult[]): string {
  const failed = results.filter((r) => !r.ok && !r.skipped);
  const head = `${title}: ${results.length - failed.length}/${results.length} OK${failed.length ? `, FAIL: ${failed.map((r) => r.label).join(", ")}` : ""}`;
  const lines = results.map((r) => {
    const mark = r.skipped ? "SKIP" : r.ok ? "OK  " : "FAIL";
    const body = r.ok
      ? tail(r.output, SUCCESS_TAIL)
      : tail(r.output, OUTPUT_TAIL);
    return [`[${mark}] ${r.label} — ${r.command} (${r.seconds}s)`, body]
      .filter(Boolean)
      .join("\n");
  });
  return [head, ...lines].join("\n\n");
}

function changedFiles(cwd: string): string[] {
  const result = spawnSync("git status --porcelain --untracked-files=all", {
    cwd,
    shell: true,
    encoding: "utf8",
  });
  if (result.status !== 0 || !result.stdout) return [];
  return result.stdout
    .split(/\r?\n/)
    .filter((line) => line.trim().length > 3)
    .map((line) => {
      const raw = line.slice(3).trim().replace(/^"|"$/g, "");
      const renamed = raw.split(" -> ");
      return (renamed[renamed.length - 1] ?? raw).replace(/\\/g, "/");
    })
    .filter((path) => path && !path.endsWith("/"));
}

function firstLine(text: string): string {
  return (
    text
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find((line) => line.length > 0) ?? ""
  );
}

function versionOf(command: string, cwd: string, timeout = 60_000): string {
  const result = spawnSync(command, {
    cwd,
    shell: true,
    encoding: "utf8",
    timeout,
    env: toolEnv(),
  });
  const output = `${result.stdout ?? ""}${result.stderr ?? ""}`.trim();
  if (result.error) return `ошибка: ${result.error.message}`;
  if (result.status !== 0) return `недоступно (exit ${result.status})`;
  return firstLine(output) || "ok";
}

/* ------------------------------------------------------------------ route */

type Route = {
  id: string;
  label: string;
  skills: string[];
  keywords: string[];
  docs: string[];
  paths: string[];
  checks: string[];
};

const ROUTES: Route[] = [
  {
    id: "core",
    label:
      "Ядро: Riverpod, Drift/SQLCipher, ProcessRunner, TempFileManager, PathGuard",
    skills: [
      "omniforge-architecture",
      "omniforge-quality",
      "omniforge-security",
    ],
    keywords: [
      "ядро",
      "core",
      "drift",
      "sqlcipher",
      "sqlite",
      "миграц",
      "таблиц",
      "настройк",
      "processrunner",
      "process",
      "процесс",
      "taskkill",
      "tempfilemanager",
      "temp",
      "временн",
      "очеред",
      "queue",
      "job",
      "задач",
      "riverpod",
      "провайдер",
      "pathguard",
    ],
    docs: [
      "ARCHITECTURE.md §4, §5, §8",
      "SPEC.md §2, §6",
      "AGENT_PLAYBOOK.md §5 (Этап 1)",
    ],
    paths: ["lib/core", "lib/engines/base_engine.dart", "test/core"],
    checks: [
      "flutter analyze --no-pub",
      "flutter test --no-pub",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "updates",
    label: "Обновления по кнопке, зеркала, релизный манифест",
    skills: ["omniforge-release-updates", "ci-triage", "omniforge-quality"],
    keywords: [
      "обновлен",
      "update",
      "updater",
      "зеркал",
      "mirror",
      "манифест",
      "manifest",
      "omniforge_update",
      "jsdelivr",
      "gh-proxy",
      "релиз",
      "release",
      "auto-latest",
      "sha256",
      "apk",
      "установк",
    ],
    docs: ["docs/08_UPDATES.md", "AGENTS.md §6", "SPEC.md §7 (Этап 7)"],
    paths: [
      "lib/features/updates",
      "scripts/generate_update_manifest.mjs",
      ".github/workflows/build.yml",
      "lib/core/app_config.dart",
    ],
    checks: [
      "flutter test --no-pub test/features/updates",
      "node scripts/generate_update_manifest.mjs --help",
      "gh run list -R thodstein/omniforge -L 5",
    ],
  },
  {
    id: "engines",
    label: "Движки-сайдкары, скрипты загрузки, lock-файл, здоровье движков",
    skills: [
      "omniforge-engines",
      "omniforge-architecture",
      "omniforge-quality",
    ],
    keywords: [
      "движ",
      "engine",
      "сайдкар",
      "sidecar",
      "mutool",
      "mupdf",
      "qpdf",
      "ffmpeg",
      "magick",
      "pandoc",
      "7za",
      "7-zip",
      "whisper",
      "fetch_engines",
      "engines.lock",
      "модел",
      "model",
      "onnx",
      "health",
      "registry",
      "адаптер",
    ],
    docs: ["AGENT_PLAYBOOK.md §3", "FETCH_SCRIPTS.md", "SPEC.md §2, §3"],
    paths: [
      "lib/engines",
      "scripts/fetch_engines.ps1",
      "scripts/engines.lock.json",
      "scripts/fetch_android_models.sh",
      "engines",
      "models",
    ],
    checks: [
      "flutter test --no-pub test/engines",
      "powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -SkipSmokeTest",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "pdf",
    label:
      "PDF-студия: merge/split, страницы, N-up, сжатие, AES-256, redaction, PDF/A, ЭП, QR",
    skills: ["omniforge-engines", "omniforge-security", "omniforge-quality"],
    keywords: [
      "pdf",
      "pdF-студ",
      "mutool",
      "qpdf",
      "merge",
      "склей",
      "split",
      "нарез",
      "n-up",
      "буклет",
      "booklet",
      "сжат",
      "compress",
      "pdf/a",
      "pdfa",
      "redact",
      "редакц",
      "шифр",
      "aes",
      "парол",
      "водян",
      "watermark",
      "бейтс",
      "bates",
      "подпис",
      "signature",
      "diff",
      "сравнен",
      "qr",
      "acroform",
    ],
    docs: ["SPEC.md §4 (Модуль 1, 7)", "AGENT_PLAYBOOK.md §5 (Этап 2)"],
    paths: ["lib/engines/pdf", "lib/features/pdf_tools", "test/engines/pdf"],
    checks: [
      "flutter test --no-pub test/engines/pdf",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "ocr",
    label:
      "Офлайн OCR (PP-OCRv4/v5 ONNX), предобработка, Searchable PDF, реквизиты, FTS5",
    skills: [
      "omniforge-engines",
      "omniforge-architecture",
      "omniforge-quality",
    ],
    keywords: [
      "ocr",
      "распозна",
      "pp-ocr",
      "rapidocr",
      "onnx",
      "searchable",
      "deskew",
      "dewarp",
      "бинариз",
      "таблиц",
      "slanet",
      "реквизит",
      "сущност",
      "fts5",
      "индекс",
      "dhash",
      "дубликат",
      "транскриб",
      "whisper",
    ],
    docs: ["SPEC.md §4 (Модуль 2, 8)", "AGENT_PLAYBOOK.md §5 (Этап 3)"],
    paths: [
      "lib/engines/ocr",
      "lib/features/ocr_workspace",
      "models",
      "test/engines/ocr",
    ],
    checks: [
      "flutter test --no-pub test/engines/ocr",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "image",
    label:
      "Изображения, сканер, EXIF, сжатие до веса, медиа (FFmpeg), архивы (7-Zip)",
    skills: ["omniforge-engines", "omniforge-ui", "omniforge-quality"],
    keywords: [
      "изображен",
      "image",
      "imagick",
      "magick",
      "exif",
      "gps",
      "resize",
      "ресайз",
      "сканер",
      "camera",
      "камер",
      "перспектив",
      "гомограф",
      "ffmpeg",
      "видео",
      "аудио",
      "stream copy",
      "ebr",
      "r128",
      "архив",
      "archive",
      "zip",
      "7z",
      "aes-256",
      "том",
      "compress to size",
    ],
    docs: ["SPEC.md §4 (Модуль 3, 5)", "AGENT_PLAYBOOK.md §5 (Этап 4)"],
    paths: [
      "lib/engines/image",
      "lib/engines/media",
      "lib/engines/archive",
      "lib/features/image_tools",
      "lib/features/media_converter",
      "lib/features/archive_manager",
    ],
    checks: ["flutter test --no-pub", "node scripts/of-guard.mjs all"],
  },
  {
    id: "office",
    label:
      "Офисные форматы, книги, EML/MSG, конвертация данных, Mail Merge, XLSX Diff",
    skills: ["omniforge-engines", "omniforge-quality"],
    keywords: [
      "docx",
      "xlsx",
      "pptx",
      "office",
      "libreoffice",
      "soffice",
      "pandoc",
      "epub",
      "fb2",
      "djvu",
      "eml",
      "msg",
      "csv",
      "json",
      "yaml",
      "xml",
      "кодировк",
      "cp1251",
      "mail merge",
      "diff таблиц",
      "переименован",
      "транслит",
    ],
    docs: ["SPEC.md §4 (Модуль 4, 7)", "AGENT_PLAYBOOK.md §5 (Этап 4)"],
    paths: [
      "lib/engines/office",
      "lib/features/converter",
      "test/engines/office",
    ],
    checks: ["flutter test --no-pub", "node scripts/of-guard.mjs all"],
  },
  {
    id: "ui",
    label:
      "UI/UX: MD3, адаптивность Windows/Android, локализация, доступность, drag-and-drop",
    skills: ["omniforge-ui", "flutter-quality", "omniforge-quality"],
    keywords: [
      "ui",
      "ux",
      "дизайн",
      "design",
      "экран",
      "screen",
      "widget",
      "widget-тест",
      "тема",
      "theme",
      "material",
      "md3",
      "навигац",
      "rail",
      "navigationbar",
      "адаптив",
      "локализац",
      "русск",
      "доступн",
      "a11y",
      "drag",
      "drop",
      "трей",
      "tray",
    ],
    docs: ["SPEC.md §2, §5", "ARCHITECTURE.md §1, §2", "AGENTS.md §2"],
    paths: [
      "lib/app.dart",
      "lib/features/shell",
      "lib/features/dashboard",
      "lib/features/settings",
      "lib/core/theme",
      "lib/core/l10n",
    ],
    checks: ["flutter analyze --no-pub", "flutter test --no-pub", "/ui-review"],
  },
  {
    id: "security",
    label:
      "Безопасность: PIN/биометрия, secure storage, path traversal, zero-trace, аудит",
    skills: [
      "omniforge-security",
      "omniforge-architecture",
      "omniforge-quality",
    ],
    keywords: [
      "безопасн",
      "security",
      "pin",
      "биометр",
      "biometric",
      "local_auth",
      "windows hello",
      "секрет",
      "secret",
      "токен",
      "token",
      "шифрован",
      "cipher",
      "sqlcipher",
      "path traversal",
      "allowlist",
      "zero-trace",
      "чистый след",
      "redact",
      "pii",
      "аудит",
    ],
    docs: ["SPEC.md §1, §5, §6", "INTEGRATION_API.md §5", "ARCHITECTURE.md §8"],
    paths: [
      "lib/core/security",
      "lib/core/storage",
      "lib/integration",
      "test/core/security",
    ],
    checks: [
      "flutter test --no-pub test/core",
      "node scripts/of-guard.mjs secrets",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "integration",
    label:
      "Интеграция: REST/WS shelf, CLI, Android Intents/ContentProvider, LAN Drop, hot folders",
    skills: [
      "omniforge-architecture",
      "omniforge-security",
      "omniforge-quality",
    ],
    keywords: [
      "api",
      "rest",
      "shelf",
      "websocket",
      "ws",
      "cli",
      "omniforge-cli",
      "intent",
      "contentprovider",
      "deep link",
      "lan drop",
      "webhook",
      "watch folder",
      "горяч",
      "папк",
      "48920",
      "omniforge.json",
      "sidecar json",
    ],
    docs: ["INTEGRATION_API.md", "SPEC.md §4 (Модуль 6, 8), §5, §7"],
    paths: [
      "lib/integration",
      "lib/platform",
      "tool/omniforge_cli.dart",
      "test/integration",
    ],
    checks: [
      "flutter test --no-pub test/integration",
      "node scripts/of-guard.mjs all",
    ],
  },
  {
    id: "quality",
    label: "Качество, guard CLI, агентская обвязка, документация",
    skills: ["omniforge-quality", "self-learning", "omniforge-project"],
    keywords: [
      "guard",
      "гард",
      "of-guard",
      "проверк",
      "quality",
      "качеств",
      "opencode",
      "плагин",
      "plugin",
      "навык",
      "skill",
      "команд",
      "command",
      "агент",
      "agent",
      "docs",
      "документац",
      "prettier",
      "todo",
      "заглушк",
    ],
    docs: ["AGENTS.md", "docs/07_AGENT_TOOLING.md", "AGENT_PLAYBOOK.md §6"],
    paths: [
      ".opencode",
      "tools/of-guard",
      "scripts/of-guard.mjs",
      "docs",
      "PROGRESS.md",
    ],
    checks: [
      "node scripts/of-guard.mjs all",
      "node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts",
    ],
  },
  {
    id: "ci",
    label: "CI/CD: GitHub Actions, релизы, подпись Android, зеркала",
    skills: ["omniforge-release-updates", "ci-triage", "omniforge-quality"],
    keywords: [
      "ci",
      "cd",
      "github actions",
      "workflow",
      "build.yml",
      "apk",
      "windows zip",
      "сборк",
      "artifact",
      "артефакт",
      "тег",
      "secrets",
      "keystore",
      "gh run",
      "gh release",
    ],
    docs: ["docs/08_UPDATES.md", "AGENTS.md §4, §6", "SPEC.md §7"],
    paths: [
      ".github/workflows",
      "scripts/generate_update_manifest.mjs",
      "android",
    ],
    checks: [
      "node scripts/of-guard.mjs all",
      "gh run list -R thodstein/omniforge -L 5",
      "gh run view <id> --log-failed",
    ],
  },
];

function keywordMatches(text: string, keyword: string): boolean {
  if (keyword.startsWith(" ") || keyword.endsWith(" "))
    return text.includes(keyword);
  if (/^[a-z0-9_\-+.]+$/i.test(keyword)) {
    const escaped = keyword.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    return new RegExp(`(?:^|[^a-z0-9_])${escaped}(?:$|[^a-z0-9_])`, "i").test(
      text,
    );
  }
  return text.includes(keyword);
}

function routeTask(task: string): string {
  const t = ` ${task.toLowerCase()} `;
  const hits: { route: Route; score: number; words: string[] }[] = [];
  for (const route of ROUTES) {
    const words = route.keywords.filter((kw) => keywordMatches(t, kw));
    if (words.length > 0) hits.push({ route, score: words.length, words });
  }
  hits.sort((a, b) => b.score - a.score);
  if (hits.length === 0) {
    return [
      "project_route: домен не распознан по ключевым словам — выбери вручную из карты.",
      "",
      ...ROUTES.map(
        (r) => `- ${r.id}: ${r.label} → навыки: ${r.skills.join(", ")}`,
      ),
    ].join("\n");
  }
  const lines: string[] = [
    `project_route: «${task.trim()}» → домены: ${hits.map((h) => h.route.id).join(", ")}`,
    "",
  ];
  for (const hit of hits) {
    const r = hit.route;
    lines.push(`## ${r.id} — ${r.label} (совпадения: ${hit.words.join(", ")})`);
    lines.push(`- Навыки: ${r.skills.join(", ")}`);
    lines.push(`- Документы: ${r.docs.join("; ")}`);
    lines.push(`- Файлы/области: ${r.paths.join(", ")}`);
    lines.push(`- Проверки: ${r.checks.join("; ")}`);
    lines.push("");
  }
  lines.push(
    "Маршрут — подсказка, не доказательство: загрузи навыки, проверь файлы и ТЗ самостоятельно.",
  );
  return lines.join("\n");
}

/* ------------------------------------------------------------------ verify */

function hasFlutterProject(cwd: string): boolean {
  return existsSync(join(cwd, "pubspec.yaml"));
}

function isHarnessFile(file: string): boolean {
  return (
    file.startsWith(".opencode/") ||
    file.startsWith("docs/") ||
    file.startsWith("scripts/") ||
    file.startsWith("tools/of-guard/") ||
    [
      "AGENTS.md",
      "ARCHITECTURE.md",
      "PROGRESS.md",
      "README.md",
      "SPEC.md",
      "INTEGRATION_API.md",
      "AGENT_PLAYBOOK.md",
      "FETCH_SCRIPTS.md",
      ".gitignore",
      ".editorconfig",
      ".prettierrc",
      ".prettierignore",
      "package.json",
    ].includes(file)
  );
}

function verifyChanged(cwd: string, files: string[], full: boolean): string {
  const steps: string[] = [];
  const cwdOf = (step: string): string => {
    if (step.startsWith("cd:"))
      return join(cwd, step.slice(3).split("&&")[0].trim());
    return cwd;
  };
  const cmdOf = (step: string): string => {
    if (step.startsWith("cd:"))
      return step.slice(3).split("&&").slice(1).join("&&").trim();
    return step;
  };

  steps.push("node scripts/of-guard.mjs all");

  const hasFlutter = files.some(
    (f) =>
      (f.startsWith("lib/") ||
        f.startsWith("test/") ||
        f.startsWith("tool/")) &&
      f.endsWith(".dart"),
  );
  const hasFlutterConfig = files.some((f) =>
    ["pubspec.yaml", "pubspec.lock", "analysis_options.yaml"].includes(f),
  );
  if ((hasFlutter || hasFlutterConfig) && hasFlutterProject(cwd)) {
    if (hasFlutter)
      steps.push(
        "dart format lib test tool --output=none --set-exit-if-changed",
      );
    steps.push("flutter analyze --no-pub");
    if (full !== false) steps.push("flutter test --no-pub");
  }

  if (
    files.some((f) => f.startsWith(".opencode/plugins/") && f.endsWith(".ts"))
  ) {
    steps.push("node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts");
  }

  if (files.some(isHarnessFile)) {
    const prettier = existsSync(PRETTIER_CJS)
      ? `node "${PRETTIER_CJS}" --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md`.replace(
          /\\/g,
          "/",
        )
      : 'npx --yes prettier@3 --check ".opencode/**" "docs/**/*.md" AGENTS.md ARCHITECTURE.md PROGRESS.md README.md';
    steps.push(prettier);
  }

  const labels: Record<string, string> = {
    "node scripts/of-guard.mjs all": "guard CLI (all)",
    "dart format lib test tool --output=none --set-exit-if-changed":
      "dart format",
    "flutter analyze --no-pub": "flutter analyze",
    "flutter test --no-pub": "flutter test",
    "node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts":
      "plugin syntax",
  };

  const results: StepResult[] = [];
  for (const step of steps) {
    const command = cmdOf(step);
    const result = run(command, cwdOf(step));
    result.label =
      labels[step] ?? (step.startsWith('node "') ? "prettier check" : command);
    results.push(result);
  }
  return formatResults("verify", results);
}

/* ------------------------------------------------------------------ status */

function statusReport(cwd: string): string {
  const rows: [string, string][] = [
    ["flutter", versionOf("flutter --version", cwd, 90_000)],
    ["dart", versionOf("dart --version", cwd, 60_000)],
    ["cargo", versionOf("cargo --version", cwd, 30_000)],
    ["rustc", versionOf("rustc --version", cwd, 30_000)],
    ["node", process.version],
    ["java", versionOf("java -version", cwd, 30_000)],
    ["gh", versionOf("gh --version", cwd, 30_000)],
    ["git", versionOf("git --version", cwd, 20_000)],
    ["adb", versionOf("adb version", cwd, 30_000)],
    ["emulator", versionOf("emulator -version", cwd, 30_000)],
    ["cmake", versionOf("cmake --version", cwd, 20_000)],
  ];
  const files: [string, boolean][] = [
    ["pubspec.yaml", existsSync(join(cwd, "pubspec.yaml"))],
    ["lib/main.dart", existsSync(join(cwd, "lib", "main.dart"))],
    [
      "android/app/build.gradle.kts",
      existsSync(join(cwd, "android", "app", "build.gradle.kts")),
    ],
    [
      "windows/runner/main.cpp",
      existsSync(join(cwd, "windows", "runner", "main.cpp")),
    ],
    [
      "tools/of-guard/target/release/of-guard.exe",
      existsSync(
        join(
          cwd,
          "tools",
          "of-guard",
          "target",
          "release",
          process.platform === "win32" ? "of-guard.exe" : "of-guard",
        ),
      ),
    ],
    [
      "scripts/engines.lock.json",
      existsSync(join(cwd, "scripts", "engines.lock.json")),
    ],
    ["engines/mutool.exe", existsSync(join(cwd, "engines", "mutool.exe"))],
    ["engines/ffmpeg.exe", existsSync(join(cwd, "engines", "ffmpeg.exe"))],
    ["donors", existsSync(join(cwd, "donors"))],
    [
      "docs/AGENTS-MEMORY.md",
      existsSync(join(cwd, "docs", "AGENTS-MEMORY.md")),
    ],
    ["docs/08_UPDATES.md", existsSync(join(cwd, "docs", "08_UPDATES.md"))],
    [
      ".opencode/opencode.jsonc",
      existsSync(join(cwd, ".opencode", "opencode.jsonc")),
    ],
    [
      ".github/workflows/build.yml",
      existsSync(join(cwd, ".github", "workflows", "build.yml")),
    ],
  ];
  const skillsDir = join(cwd, ".opencode", "skills");
  let skillCount = 0;
  try {
    skillCount = readdirSync(skillsDir).filter((name) =>
      existsSync(join(skillsDir, name, "SKILL.md")),
    ).length;
  } catch {
    skillCount = 0;
  }
  const lines = [
    "project_status: окружение и готовность репозитория OmniForge",
    "",
    "Тулчейн:",
    ...rows.map(([name, value]) => `- ${name}: ${value}`),
    "",
    "Репозиторий:",
    ...files.map(([name, ok]) => `- ${ok ? "OK  " : "НЕТ "} ${name}`),
    `- навыков .opencode/skills: ${skillCount}`,
    "",
    "Напоминание: Flutter-сборки Windows/Android доступны локально (VS Build Tools 2022, JDK 21, Android SDK); релизные артефакты подтверждаются в CI.",
  ];
  return lines.join("\n");
}

function tryStat(path: string): boolean {
  try {
    statSync(path);
    return true;
  } catch {
    return false;
  }
}

export default Plugin.define({
  id: "omniforge-tools",
  async setup(ctx) {
    const cwd = ctx.location?.directory || process.cwd();

    // Make sure key directories exist (no-op when present) so status never throws.
    for (const dir of [".opencode", "scripts"]) {
      if (!tryStat(join(cwd, dir))) {
        // directory list is informational only; statusReport handles missing paths
      }
    }

    // Fallback search provider: only registered, NOT set as default (global `local-bing` stays default).
    await ctx.websearch.transform((editor) => {
      editor.add({
        id: "omniforge-search",
        name: "SearXNG (OmniForge fallback)",
        execute: async ({ query }, { signal }) => {
          let lastError: unknown = null;
          for (const base of SEARX_INSTANCES) {
            try {
              const url = `${base}/search?q=${encodeURIComponent(query)}&format=json&language=ru-RU`;
              const response = await fetch(url, {
                signal,
                headers: {
                  Accept: "application/json",
                  "User-Agent":
                    "Mozilla/5.0 (compatible; OmniForge-OpenCode/1.0)",
                },
              });
              if (!response.ok) throw new Error(`HTTP ${response.status}`);
              const payload = (await response.json()) as {
                results?: Array<{
                  url?: string;
                  title?: string;
                  content?: string;
                }>;
              };
              const results = Array.isArray(payload.results)
                ? payload.results
                : [];
              const mapped: SearchResult[] = results
                .slice(0, 12)
                .map((item) => ({
                  url: String(item.url ?? ""),
                  title: String(item.title ?? ""),
                  content: String(item.content ?? ""),
                  time: {},
                }))
                .filter((item) => item.url.length > 0);
              if (mapped.length > 0) return mapped;
            } catch (error) {
              lastError = error;
            }
          }
          throw new Error(
            `SearXNG search failed: ${String(lastError ?? "no results")}`,
          );
        },
      });
    });

    await ctx.tool.transform((editor) => {
      editor.namespace({
        name: "project",
        description:
          "OmniForge project checks and self-learning (memory, skills, verify, route, status)",
      });

      editor.add({
        name: "status",
        description:
          "Показать состояние окружения и репозитория OmniForge: версии flutter/dart/cargo/node/java/gh/adb/emulator/cmake, " +
          "наличие ключевых файлов (pubspec.yaml, lib/main.dart, android/, windows/, guard-бинарник, engines.lock.json, " +
          "движки, доноры, docs, workflow) и число навыков. Ничего не меняет.",
        options: { namespace: "project", codemode: true },
        input: { type: "object", properties: {}, additionalProperties: false },
        execute: async () => ({ content: statusReport(cwd) }),
      });

      editor.add({
        name: "route",
        description:
          "Детерминированная карта задачи: по ключевым словам определяет домены OmniForge (core, updates, engines, pdf, ocr, " +
          "image, office, ui, security, integration, quality, ci) и возвращает нужные навыки, документы, файлы и проверки. " +
          "Это подсказка для планирования, а не доказательство: файлы и ТЗ проверяй сам.",
        options: { namespace: "project", codemode: true },
        input: {
          type: "object",
          properties: {
            task: {
              type: "string",
              description: "Формулировка задачи пользователя.",
            },
          },
          required: ["task"],
          additionalProperties: false,
        },
        execute: async (input) => ({
          content: routeTask(String((input ?? {}).task ?? "")),
        }),
      });

      editor.add({
        name: "verify",
        description:
          "Запустить проверки, которые нужны изменённым файлам: guard CLI (всегда), а также dart format / flutter analyze / " +
          "flutter test (Dart/Flutter), синтаксис плагинов и prettier (агентская обвязка/доки). " +
          "Возвращает отчёт PASS/FAIL по шагам с хвостом вывода. Без аргументов берёт изменения из git status.",
        options: { namespace: "project", codemode: true },
        input: {
          type: "object",
          properties: {
            paths: {
              type: "array",
              items: { type: "string" },
              description:
                "Пути относительно корня репозитория. По умолчанию — изменённые/новые файлы из git status.",
            },
            full: {
              type: "boolean",
              description:
                "false — пропустить flutter test (быстрый прогон). По умолчанию true.",
            },
          },
          additionalProperties: false,
        },
        execute: async (input) => {
          const args = (input ?? {}) as { paths?: string[]; full?: boolean };
          const files =
            Array.isArray(args.paths) && args.paths.length > 0
              ? args.paths.map((p) => p.replace(/\\/g, "/"))
              : changedFiles(cwd);
          if (files.length === 0) {
            return {
              content:
                "verify: изменений не найдено (git status пуст или репозиторий не инициализирован). Передай paths явно, если нужно проверить конкретные файлы.",
            };
          }
          return { content: verifyChanged(cwd, files, args.full !== false) };
        },
      });
    });
  },
});
