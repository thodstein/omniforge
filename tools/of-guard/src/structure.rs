use std::path::Path;

use crate::util::{exists_rel, Report};

const REQUIRED_FILES: &[&str] = &[
    "AGENTS.md",
    "ARCHITECTURE.md",
    "PROGRESS.md",
    "README.md",
    "SPEC.md",
    "INTEGRATION_API.md",
    "AGENT_PLAYBOOK.md",
    "FETCH_SCRIPTS.md",
    ".gitignore",
    ".gitattributes",
    ".editorconfig",
    ".prettierrc",
    "package.json",
    "docs/01_SPEC.md",
    "docs/02_INTEGRATION_API.md",
    "docs/03_AGENT_PLAYBOOK.md",
    "docs/04_FETCH_SCRIPTS.md",
    "docs/07_AGENT_TOOLING.md",
    "docs/08_UPDATES.md",
    "docs/AGENTS-MEMORY.md",
    ".opencode/opencode.jsonc",
    ".opencode/plugin-syntax-check.cjs",
    "scripts/of-guard.mjs",
    "scripts/keep-awake.ps1",
    "scripts/fetch_engines.ps1",
    "scripts/fetch_android_models.sh",
    "scripts/fetch_donors.ps1",
    "scripts/fetch_donors.sh",
    "scripts/engines.lock.json",
    "scripts/generate_update_manifest.mjs",
    "tools/of-guard/Cargo.toml",
    "tools/of-guard/src/main.rs",
    ".github/workflows/build.yml",
];

const REQUIRED_DIRS: &[&str] = &[
    "docs",
    "scripts",
    "tools/of-guard",
    ".opencode/agents",
    ".opencode/commands",
    ".opencode/plugins",
    ".opencode/skills",
    ".github/workflows",
];

/// Files that must exist once the Flutter project is scaffolded (stage 1).
const FLUTTER_FILES: &[&str] = &[
    "pubspec.yaml",
    "analysis_options.yaml",
    "lib/main.dart",
    "lib/app.dart",
    "test",
    "android/app/build.gradle.kts",
    "windows/runner/main.cpp",
];

pub fn run(root: &Path) -> i32 {
    let mut report = Report::new();

    for rel in REQUIRED_FILES {
        if !exists_rel(root, rel) {
            report.err(format!("нет обязательного файла `{rel}`"));
        }
    }
    for rel in REQUIRED_DIRS {
        if !root.join(rel).is_dir() {
            report.err(format!("нет обязательного каталога `{rel}/`"));
        }
    }

    // Once pubspec.yaml exists, the Flutter scaffold must be complete.
    if exists_rel(root, "pubspec.yaml") {
        for rel in FLUTTER_FILES {
            if !exists_rel(root, rel) {
                report.err(format!(
                    "Flutter-проект создан, но отсутствует `{rel}` (этап 1)"
                ));
            }
        }
    }

    // .gitignore must protect heavy assets and secrets.
    let gitignore = crate::util::read_rel(root, ".gitignore");
    for required in [
        "donors/",
        "engines/",
        "models/",
        "tools/of-guard/target/",
        "android/key.properties",
    ] {
        if !crate::util::gitignore_has(&gitignore, required) {
            report.err(format!(".gitignore: нет обязательной записи `{required}`"));
        }
    }

    // package.json must keep the guard scripts wired to the Rust CLI.
    let pkg = crate::util::read_rel(root, "package.json");
    if !pkg.is_empty() {
        match serde_json::from_str::<serde_json::Value>(&pkg) {
            Ok(value) => {
                let scripts = value.get("scripts");
                let guard = scripts
                    .and_then(|s| s.get("verify:guards"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("");
                if !guard.contains("scripts/of-guard.mjs") {
                    report.err(
                        "package.json: скрипт `verify:guards` должен вызывать `node scripts/of-guard.mjs all`",
                    );
                }
            }
            Err(error) => report.err(format!("package.json: невалидный JSON ({error})")),
        }
    }

    if report.errors.is_empty() {
        report.note(format!(
            "структура репозитория соответствует ТЗ ({} файлов и {} каталогов на месте)",
            REQUIRED_FILES.len(),
            REQUIRED_DIRS.len()
        ));
    }
    report.finish("structure")
}
