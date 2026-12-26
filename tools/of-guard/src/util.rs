use std::fs;
use std::path::Path;

/// Directory names that are never scanned by repository guards.
pub const SKIP_DIRS: &[&str] = &[
    ".git",
    "node_modules",
    "target",
    ".dart_tool",
    "build",
    "dist",
    "coverage",
    ".idea",
    ".gradle",
    "ephemeral",
    "Pods",
    ".symlinks",
    ".tmp",
    "tmp",
    "donors",
    "engines",
    "models",
    ".omniforge",
];

#[derive(Default)]
pub struct Report {
    pub errors: Vec<String>,
    pub warnings: Vec<String>,
    pub notes: Vec<String>,
}

impl Report {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn err(&mut self, message: impl Into<String>) {
        self.errors.push(message.into());
    }

    pub fn warn(&mut self, message: impl Into<String>) {
        self.warnings.push(message.into());
    }

    pub fn note(&mut self, message: impl Into<String>) {
        self.notes.push(message.into());
    }

    /// Prints the report and returns the process exit code (0 = no errors).
    pub fn finish(self, name: &str) -> i32 {
        let ok = self.errors.is_empty();
        let mut summary = if ok {
            format!("[of-guard] {name}: OK")
        } else {
            format!("[of-guard] {name}: FAIL ({} ошибок)", self.errors.len())
        };
        if !self.warnings.is_empty() {
            summary.push_str(&format!(" (+{} предупреждений)", self.warnings.len()));
        }
        println!("{summary}");
        for note in &self.notes {
            println!("  INFO {note}");
        }
        for warning in &self.warnings {
            println!("  WARN {warning}");
        }
        for error in &self.errors {
            println!("  FAIL {error}");
        }
        if ok {
            0
        } else {
            1
        }
    }
}

/// Walks files under `root`, skipping `SKIP_DIRS`. Returns repository-relative paths with `/`.
pub fn list_files(root: &Path) -> Vec<String> {
    let mut out = Vec::new();
    walk(root, "", SKIP_DIRS, &mut out);
    out.sort();
    out
}

fn walk(root: &Path, dir_rel: &str, skip: &[&str], out: &mut Vec<String>) {
    let dir = if dir_rel.is_empty() {
        root.to_path_buf()
    } else {
        root.join(dir_rel)
    };
    let Ok(entries) = fs::read_dir(&dir) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        let rel = if dir_rel.is_empty() {
            name.clone()
        } else {
            format!("{dir_rel}/{name}")
        };
        let Ok(file_type) = entry.file_type() else {
            continue;
        };
        if file_type.is_dir() {
            if skip
                .iter()
                .any(|skip_name| skip_name.eq_ignore_ascii_case(&name))
            {
                continue;
            }
            walk(root, &rel, skip, out);
        } else if file_type.is_file() {
            out.push(rel);
        }
    }
}

pub fn read_rel(root: &Path, rel: &str) -> String {
    fs::read_to_string(root.join(rel)).unwrap_or_default()
}

pub fn exists_rel(root: &Path, rel: &str) -> bool {
    root.join(rel).exists()
}

pub fn extension(rel: &str) -> String {
    Path::new(rel)
        .extension()
        .map(|ext| ext.to_string_lossy().to_lowercase())
        .unwrap_or_default()
}

pub fn file_name(rel: &str) -> &str {
    rel.rsplit('/').next().unwrap_or(rel)
}

/// True, если в .gitignore есть строка `required` (допускается ведущий `/`).
pub fn gitignore_has(content: &str, required: &str) -> bool {
    let wanted = required.trim().trim_start_matches('/');
    content.lines().any(|line| {
        let candidate = line.trim().trim_start_matches('/');
        candidate == wanted
    })
}
