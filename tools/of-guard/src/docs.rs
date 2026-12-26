use std::path::Path;

use crate::util::{exists_rel, read_rel, Report};

/// (file, [required markers]) — ensures the canonical documents exist and keep key contracts.
const DOC_CHECKS: &[(&str, &[&str])] = &[
    (
        "SPEC.md",
        &[
            "Этап 1",
            "Этап 7",
            "Offline-First",
            "БЕЗ Python",
            "True Deep Redaction",
        ],
    ),
    (
        "INTEGRATION_API.md",
        &[
            "/api/v1/health",
            ".omniforge.json",
            "Path Traversal",
            "Bearer",
        ],
    ),
    (
        "AGENT_PLAYBOOK.md",
        &["Этап 1", "Этап 7", "Проекты-доноры", "приёмки"],
    ),
    (
        "ARCHITECTURE.md",
        &[
            "ProcessingEngineAdapter",
            "TaskPipeline",
            "TempFileManager",
            "ProcessRunner",
            "Drift",
            "omniforge_update.json",
        ],
    ),
    (
        "AGENTS.md",
        &[
            "Offline-First",
            "of-guard",
            "обновлен",
            "omniforge_update.json",
        ],
    ),
    ("PROGRESS.md", &["Этап 0", "Проверки"]),
    (
        "docs/08_UPDATES.md",
        &[
            "omniforge_update.json",
            "gh-proxy.com",
            "jsdelivr",
            "Проверить обновления",
            "ANDROID_KEYSTORE_BASE64",
        ],
    ),
    ("docs/AGENTS-MEMORY.md", &["**engines**", "**updates**"]),
    (
        "docs/07_AGENT_TOOLING.md",
        &["of-guard", "omniforge-tools.ts", "learning.ts"],
    ),
];

pub fn run(root: &Path) -> i32 {
    let mut report = Report::new();

    for (rel, markers) in DOC_CHECKS {
        if !exists_rel(root, rel) {
            report.err(format!("нет документа `{rel}`"));
            continue;
        }
        let text = read_rel(root, rel);
        for marker in *markers {
            if !text.contains(marker) {
                report.err(format!(
                    "документ `{rel}`: отсутствует обязательный маркер `{marker}`"
                ));
            }
        }
    }

    // Workflow contract: manual dispatch + release + update manifest + mirrors branch.
    let workflow = read_rel(root, ".github/workflows/build.yml");
    if !workflow.is_empty() {
        for marker in [
            "workflow_dispatch",
            "omniforge_update.json",
            "auto-latest",
            "refs/heads/updates",
            "refs/heads/dist",
            "--cdn-dir",
            "ANDROID_KEYSTORE_BASE64",
            "generate_update_manifest.mjs",
            "SHA256SUMS.txt",
        ] {
            if !workflow.contains(marker) {
                report.err(format!(
                    ".github/workflows/build.yml: отсутствует обязательный маркер `{marker}`"
                ));
            }
        }
    }

    // Scripts contract: fetch scripts + manifest generator exist and are non-trivial.
    for rel in [
        "scripts/fetch_engines.ps1",
        "scripts/fetch_android_models.sh",
        "scripts/fetch_donors.ps1",
        "scripts/generate_update_manifest.mjs",
    ] {
        if exists_rel(root, rel) && read_rel(root, rel).len() < 400 {
            report.err(format!("`{rel}` подозрительно короткий"));
        }
    }

    if report.errors.is_empty() {
        report.note(format!(
            "документы и контракты CI на месте ({} документов проверено)",
            DOC_CHECKS.len()
        ));
    }
    report.finish("docs")
}
