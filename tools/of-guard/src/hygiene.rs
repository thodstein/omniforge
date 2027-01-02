use std::path::Path;

use regex::Regex;

use crate::util::{extension, file_name, list_files, read_rel, Report};

/* ------------------------------------------------------------------ no-python */

fn comment_line(trimmed: &str) -> bool {
    trimmed.starts_with('#')
        || trimmed.starts_with("//")
        || trimmed.starts_with('*')
        || trimmed.starts_with("/*")
        || trimmed.starts_with("<!--")
        || trimmed.starts_with(';')
}

pub fn run_no_python(root: &Path) -> i32 {
    let mut report = Report::new();
    // `python`, `python3`, `pythonw`, `py.exe` as standalone tokens (comments are skipped).
    let pattern = Regex::new(r"(?i)(^|[^A-Za-z0-9_-])(python3?|pythonw|py\.exe)($|[^A-Za-z0-9_-])")
        .expect("валидная regex-строка");
    let files = list_files(root);
    let mut scanned = 0usize;

    // Постоянное исключение по прямому разрешению пользователя (2027-01-02):
    // Python разрешён для сервисных инструментов в `tools/` (обновление
    // донорского контента, генераторы), для Python-сайдкаров в
    // `assets/python/` и для моста `lib/core/python/`, который их запускает.
    // Остальной рантайм-код (lib/ вне моста, android/, windows/) — без Python.
    let python_tooling = |rel: &str| {
        rel.starts_with("tools/")
            || rel.starts_with("assets/python/")
            || rel.starts_with("lib/core/python/")
    };

    for rel in &files {
        let ext = extension(rel);
        let name = file_name(rel);
        // Python source files are banned outside the explicitly allowed tooling.
        if ext == "py" || ext == "pyw" || ext == "pyc" || ext == "pyi" {
            if !python_tooling(rel) {
                report.err(format!("Python-файл запрещён: `{rel}`"));
            }
            continue;
        }
        // Docs and the agent harness itself discuss the "no Python" rule in prose.
        if rel.starts_with("docs/")
            || rel.starts_with(".opencode/")
            || rel.starts_with("tools/of-guard/")
            || python_tooling(rel)
            || ext == "md"
            || ext == "txt"
        {
            continue;
        }
        let candidate = name.eq_ignore_ascii_case("dockerfile")
            || rel.ends_with(".sh")
            || rel.ends_with(".ps1")
            || rel.ends_with(".yml")
            || rel.ends_with(".yaml")
            || rel.ends_with(".dart")
            || rel.ends_with(".kt")
            || rel.ends_with(".kts")
            || rel.ends_with(".json")
            || rel.ends_with(".mjs")
            || rel.ends_with(".cjs")
            || rel.ends_with(".js")
            || rel.ends_with(".ts")
            || rel.starts_with("scripts/")
            || rel.starts_with("lib/")
            || rel.starts_with("android/")
            || rel.starts_with("windows/")
            || rel.starts_with("test/")
            || rel.starts_with("tool/")
            || rel.starts_with(".github/");
        if !candidate {
            continue;
        }
        scanned += 1;
        let text = read_rel(root, rel);
        let is_ps1 = rel.ends_with(".ps1");
        let mut in_ps_block_comment = false;
        for (index, line) in text.lines().enumerate() {
            let trimmed = line.trim_start().trim_start_matches('\u{feff}');
            if is_ps1 {
                if in_ps_block_comment {
                    if trimmed.contains("#>") {
                        in_ps_block_comment = false;
                    }
                    continue;
                }
                if trimmed.starts_with("<#") {
                    if !trimmed.contains("#>") {
                        in_ps_block_comment = true;
                    }
                    continue;
                }
            }
            if comment_line(trimmed) {
                continue;
            }
            // URL-пути (например, .../python/rapidocr_paddle/...) — не вызов Python.
            if line.contains("http://") || line.contains("https://") {
                continue;
            }
            // Явные ссылки на разрешённые Python-инструменты (`tools/...`,
            // `assets/python/...`) — исключение по разрешению пользователя.
            if line.contains("tools/donor_sync")
                || line.contains("tools/python")
                || line.contains("assets/python")
                || line.contains("python_sidecar")
            {
                continue;
            }
            if pattern.is_match(line) {
                report.err(format!(
                    "обнаружен Python в `{rel}:{}` — запрещено ТЗ (ноль Python): {}",
                    index + 1,
                    trimmed.chars().take(100).collect::<String>()
                ));
            }
        }
    }

    if report.errors.is_empty() {
        report.note(format!(
            "Python не найден (просканировано {scanned} файлов скриптов/кода)"
        ));
    }
    report.finish("no-python")
}

/* ------------------------------------------------------------------ stubs */

const SOURCE_EXTENSIONS: &[&str] = &[
    "dart", "kt", "kts", "java", "rs", "ts", "tsx", "js", "mjs", "cjs", "cpp", "cc", "c", "h",
    "hpp", "ps1", "sh", "yml", "yaml",
];

fn is_generated(rel: &str) -> bool {
    let name = file_name(rel).to_lowercase();
    name.ends_with(".g.dart")
        || name.ends_with(".freezed.dart")
        || name.ends_with(".mocks.dart")
        || rel.contains("/generated/")
        || rel.contains("/ephemeral/")
}

pub fn run_stubs(root: &Path) -> i32 {
    let mut report = Report::new();
    let pattern = Regex::new(
        r#"\b(TODO|FIXME|XXX)\b|panic\(\s*"implement|UnimplementedError|NotImplementedException|unimplemented!\(|todo!\(|throw UnimplementedError"#,
    )
    .expect("валидная regex-строка");
    let empty_catch = Regex::new(
        r#"(catch\s*(\([^)]*\))?\s*\{\s*\}|on\s+[A-Za-z0-9_<>]+\s+catch\s*(\([^)]*\))?\s*\{\s*\})"#,
    )
    .expect("валидная regex-строка");

    let files = list_files(root);
    let mut scanned = 0usize;
    let mut hits = 0usize;
    for rel in &files {
        let ext = extension(rel);
        if !SOURCE_EXTENSIONS.contains(&ext.as_str()) {
            continue;
        }
        let in_source_area = rel.starts_with("lib/")
            || rel.starts_with("test/")
            || rel.starts_with("tool/")
            || rel.starts_with("android/")
            || rel.starts_with("windows/")
            || rel.starts_with("scripts/")
            || rel.starts_with(".github/");
        if !in_source_area {
            continue;
        }
        if is_generated(rel) || rel.starts_with("tools/") {
            continue;
        }
        scanned += 1;
        let text = read_rel(root, rel);
        for (index, line) in text.lines().enumerate() {
            if let Some(matched) = pattern.find(line) {
                hits += 1;
                report.err(format!(
                    "заглушка `{}` в `{rel}:{}`: {}",
                    matched.as_str(),
                    index + 1,
                    line.trim().chars().take(120).collect::<String>()
                ));
            }
            if empty_catch.is_match(line) && !line.trim_start().starts_with("//") {
                hits += 1;
                report.err(format!(
                    "пустой catch в `{rel}:{}`: {}",
                    index + 1,
                    line.trim().chars().take(120).collect::<String>()
                ));
            }
        }
    }

    if !report.errors.is_empty() {
        report.err(format!(
            "найдено заглушек/пустых catch: {hits} — запрещены (AGENTS.md §1)"
        ));
    } else if scanned == 0 {
        report.note("исходников пока нет — проверять нечего");
    } else {
        report.note(format!(
            "заглушек и пустых catch не найдено (просканировано {scanned} файлов)"
        ));
    }
    report.finish("stubs")
}

/* ------------------------------------------------------------------ secrets */

const SECRET_SCAN_EXTENSIONS: &[&str] = &[
    "dart",
    "kt",
    "kts",
    "rs",
    "ts",
    "tsx",
    "js",
    "mjs",
    "cjs",
    "yml",
    "yaml",
    "json",
    "toml",
    "sh",
    "ps1",
    "env",
    "properties",
    "gradle",
    "xml",
    "cpp",
    "h",
];

fn is_secret_scan_file(rel: &str) -> bool {
    if rel.starts_with("docs/")
        || rel.starts_with(".opencode/")
        || rel.starts_with("tools/of-guard/")
        || rel.starts_with("node_modules/")
    {
        return false;
    }
    let name = file_name(rel);
    if name == ".env.example" || name.ends_with(".env.example") || name.ends_with(".md") {
        return false;
    }
    if name == ".env" || name.starts_with(".env.") {
        return true;
    }
    SECRET_SCAN_EXTENSIONS.contains(&extension(rel).as_str())
}

pub fn run_secrets(root: &Path) -> i32 {
    let mut report = Report::new();
    let private_key =
        Regex::new(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----").expect("валидная regex-строка");
    let hardcoded = Regex::new(
        r#"(?i)(api[_-]?key|client[_-]?secret|secret|password|passwd|token)\s*[:=]\s*["']([A-Za-z0-9_\-+/=]{16,})["']"#,
    )
    .expect("валидная regex-строка");
    let placeholder_markers = [
        "change_me",
        "your_",
        "example",
        "placeholder",
        "replace_with",
        "test_",
        "dummy",
        "xxx",
    ];

    // .gitignore must protect secrets and Rust build artifacts.
    let gitignore = read_rel(root, ".gitignore");
    for required in [
        ".env",
        "tools/of-guard/target/",
        "android/key.properties",
        "*.jks",
        "donors/",
        "engines/",
        "models/",
    ] {
        if !crate::util::gitignore_has(&gitignore, required) {
            report.err(format!(".gitignore: нет обязательной записи `{required}`"));
        }
    }

    // A local .env is allowed (gitignored) but must never be committed; warn loudly.
    for candidate in [".env", ".env.local"] {
        if root.join(candidate).exists() {
            report.warn(format!(
                "`{candidate}` существует локально — убедись, что он в .gitignore и не коммитится"
            ));
        }
    }
    // Keystore files must never appear at the repository root or inside android/app tracked paths.
    for candidate in [
        "android/key.properties",
        "android/app/upload-keystore.jks",
        "android/app/key.jks",
    ] {
        if root.join(candidate).exists() {
            report.warn(format!(
                "локальный файл подписи `{candidate}` существует — он в .gitignore, не коммить его"
            ));
        }
    }

    let files = list_files(root);
    let mut scanned = 0usize;
    for rel in &files {
        if !is_secret_scan_file(rel) {
            continue;
        }
        scanned += 1;
        let text = read_rel(root, rel);
        for (index, line) in text.lines().enumerate() {
            if private_key.is_match(line) {
                report.err(format!("похоже на приватный ключ: `{rel}:{}`", index + 1));
                continue;
            }
            if let Some(captures) = hardcoded.captures(line) {
                let value = captures.get(2).map(|m| m.as_str()).unwrap_or("");
                let lowered = value.to_lowercase();
                if placeholder_markers
                    .iter()
                    .any(|marker| lowered.contains(marker))
                {
                    continue;
                }
                if value.starts_with("${") || value.contains("${") {
                    continue;
                }
                report.err(format!(
                    "возможный захардкоженный секрет ({}): `{rel}:{}`",
                    captures.get(1).map(|m| m.as_str()).unwrap_or("secret"),
                    index + 1
                ));
            }
        }
    }

    if report.errors.is_empty() {
        report.note(format!(
            "секретов в коде/конфигах не найдено (просканировано {scanned} файлов)"
        ));
    }
    report.finish("secrets")
}
