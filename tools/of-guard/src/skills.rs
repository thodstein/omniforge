use std::fs;
use std::path::Path;

use serde_json::Value;

use crate::util::{file_name, list_files, read_rel, Report};

/// Splits `---` frontmatter from the body and returns (frontmatter, body).
fn split_frontmatter(text: &str) -> Option<(String, String)> {
    let normalized = text.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    let rest = normalized.strip_prefix("---\n")?;
    let end = rest.find("\n---\n")?;
    let front = rest[..end].to_string();
    let body = rest[end + 5..].trim().to_string();
    Some((front, body))
}

fn frontmatter_value(front: &str, key: &str) -> Option<String> {
    for line in front.lines() {
        if let Some(rest) = line.strip_prefix(&format!("{key}:")) {
            let value = rest
                .trim()
                .trim_matches('"')
                .trim_matches('\'')
                .trim()
                .to_string();
            if !value.is_empty() {
                return Some(value);
            }
        }
    }
    None
}

fn check_markdown(report: &mut Report, root: &Path, rel: &str, kind: &str) {
    let text = read_rel(root, rel);
    let Some((front, body)) = split_frontmatter(&text) else {
        report.err(format!("{kind} `{rel}`: нет frontmatter `--- ... ---`"));
        return;
    };
    if frontmatter_value(&front, "description").is_none() {
        report.err(format!(
            "{kind} `{rel}`: пустой или отсутствующий `description` во frontmatter"
        ));
    }
    if kind == "навык" && frontmatter_value(&front, "name").is_none() {
        report.err(format!(
            "навык `{rel}`: пустой или отсутствующий `name` во frontmatter"
        ));
    }
    if body.len() < 20 {
        report.err(format!(
            "{kind} `{rel}`: пустое тело (нужен осмысленный текст)"
        ));
    }
}

/// Minimal JSONC -> JSON: strips // and /* */ comments and trailing commas outside strings.
fn strip_jsonc(input: &str) -> String {
    let mut no_comments = String::with_capacity(input.len());
    let chars: Vec<char> = input.chars().collect();
    let mut i = 0;
    let mut in_string = false;
    while i < chars.len() {
        let c = chars[i];
        if in_string {
            no_comments.push(c);
            if c == '\\' && i + 1 < chars.len() {
                no_comments.push(chars[i + 1]);
                i += 2;
                continue;
            }
            if c == '"' {
                in_string = false;
            }
            i += 1;
            continue;
        }
        if c == '"' {
            in_string = true;
            no_comments.push(c);
            i += 1;
            continue;
        }
        if c == '/' && i + 1 < chars.len() && chars[i + 1] == '/' {
            while i < chars.len() && chars[i] != '\n' {
                i += 1;
            }
            continue;
        }
        if c == '/' && i + 1 < chars.len() && chars[i + 1] == '*' {
            i += 2;
            while i + 1 < chars.len() && !(chars[i] == '*' && chars[i + 1] == '/') {
                i += 1;
            }
            i = (i + 2).min(chars.len());
            continue;
        }
        no_comments.push(c);
        i += 1;
    }

    // Remove trailing commas before } or ].
    let chars: Vec<char> = no_comments.chars().collect();
    let mut out = String::with_capacity(no_comments.len());
    let mut in_string = false;
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if in_string {
            out.push(c);
            if c == '\\' && i + 1 < chars.len() {
                out.push(chars[i + 1]);
                i += 2;
                continue;
            }
            if c == '"' {
                in_string = false;
            }
            i += 1;
            continue;
        }
        if c == '"' {
            in_string = true;
            out.push(c);
            i += 1;
            continue;
        }
        if c == ',' {
            let mut j = i + 1;
            while j < chars.len() && chars[j].is_whitespace() {
                j += 1;
            }
            if j < chars.len() && (chars[j] == '}' || chars[j] == ']') {
                i += 1;
                continue;
            }
        }
        out.push(c);
        i += 1;
    }
    out
}

pub fn run(root: &Path) -> i32 {
    let mut report = Report::new();
    let files = list_files(root);

    // --- skills: every directory under .opencode/skills must contain SKILL.md ---
    let skills_dir = root.join(".opencode/skills");
    let mut skill_count = 0usize;
    if let Ok(entries) = fs::read_dir(&skills_dir) {
        for entry in entries.flatten() {
            if !entry.file_type().map(|ft| ft.is_dir()).unwrap_or(false) {
                continue;
            }
            let id = entry.file_name().to_string_lossy().to_string();
            let rel = format!(".opencode/skills/{id}/SKILL.md");
            if !root.join(&rel).is_file() {
                report.err(format!(
                    "каталог навыка `.opencode/skills/{id}` без SKILL.md"
                ));
                continue;
            }
            skill_count += 1;
            check_markdown(&mut report, root, &rel, "навык");
        }
    }
    if skill_count == 0 {
        report.err("в `.opencode/skills/` нет ни одного навыка");
    }

    // --- agents ---
    let mut agent_count = 0usize;
    for rel in &files {
        if rel.starts_with(".opencode/agents/") && rel.ends_with(".md") {
            agent_count += 1;
            check_markdown(&mut report, root, rel, "агент");
        }
    }
    if agent_count == 0 {
        report.err("в `.opencode/agents/` нет ни одного агента");
    }

    // --- commands ---
    let mut command_count = 0usize;
    for rel in &files {
        if rel.starts_with(".opencode/commands/") && rel.ends_with(".md") {
            command_count += 1;
            check_markdown(&mut report, root, rel, "команда");
        }
    }
    if command_count == 0 {
        report.err("в `.opencode/commands/` нет ни одной команды");
    }

    // --- plugins ---
    let mut plugin_count = 0usize;
    for rel in &files {
        if rel.starts_with(".opencode/plugins/") && rel.ends_with(".ts") {
            plugin_count += 1;
            let text = read_rel(root, rel);
            if text.trim().len() < 50 {
                report.err(format!("плагин `{rel}` подозрительно пуст"));
            }
            if !text.contains("Plugin.define") {
                report.err(format!("плагин `{rel}` не использует `Plugin.define`"));
            }
            if !text.contains("export default") {
                report.err(format!("плагин `{rel}` не имеет `export default`"));
            }
            if text.contains("ctx.tool.transform")
                && !text.contains("name: \"status\"")
                && !text.contains("name: \"learn\"")
            {
                report.warn(format!(
                    "плагин `{rel}` трансформирует инструменты, но не регистрирует известных инструментов"
                ));
            }
        }
    }
    if plugin_count == 0 {
        report.err("в `.opencode/plugins/` нет ни одного плагина");
    }

    // --- opencode.jsonc must be valid JSONC ---
    let config_rel = ".opencode/opencode.jsonc";
    let config_text = read_rel(root, config_rel);
    if config_text.trim().is_empty() {
        report.err(format!("`{config_rel}` отсутствует или пуст"));
    } else {
        let cleaned = strip_jsonc(&config_text);
        match serde_json::from_str::<Value>(&cleaned) {
            Ok(_) => {}
            Err(error) => report.err(format!(
                "`{config_rel}` не является валидным JSONC: {error}"
            )),
        }
    }

    for rel in &files {
        let name = file_name(rel);
        if rel.starts_with(".opencode/skills/") && name.ends_with(".md") && name != "SKILL.md" {
            report.note(format!(
                "дополнительный файл навыка `{rel}` (не проверяется как SKILL.md)"
            ));
        }
    }

    report.note(format!(
        "обвязка: навыков {skill_count}, агентов {agent_count}, команд {command_count}, плагинов {plugin_count}"
    ));
    report.finish("skills")
}
