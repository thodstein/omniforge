mod docs;
mod hygiene;
mod skills;
mod structure;
mod util;

use std::path::PathBuf;

fn usage() -> ! {
    eprintln!(
        "usage: of-guard <all|structure|no-python|stubs|secrets|skills|docs> [--root <dir>]"
    );
    std::process::exit(2);
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut cmd: Option<String> = None;
    let mut root: Option<String> = None;
    let mut i = 0;
    while i < args.len() {
        let arg = args[i].as_str();
        if arg == "--root" {
            i += 1;
            if i >= args.len() {
                usage();
            }
            root = Some(args[i].clone());
        } else if let Some(rest) = arg.strip_prefix("--root=") {
            root = Some(rest.to_string());
        } else if arg == "-h" || arg == "--help" {
            usage();
        } else if cmd.is_none() {
            cmd = Some(arg.to_string());
        } else {
            usage();
        }
        i += 1;
    }

    let base = match root {
        Some(value) => PathBuf::from(value),
        None => std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")),
    };
    let base = base.canonicalize().unwrap_or(base);
    let Some(cmd) = cmd else { usage() };

    let code = match cmd.as_str() {
        "all" => {
            let checks: [(&str, fn(&std::path::Path) -> i32); 6] = [
                ("structure", structure::run),
                ("no-python", hygiene::run_no_python),
                ("stubs", hygiene::run_stubs),
                ("secrets", hygiene::run_secrets),
                ("skills", skills::run),
                ("docs", docs::run),
            ];
            let mut failed = 0usize;
            for (_, check) in checks {
                if check(&base) != 0 {
                    failed += 1;
                }
            }
            if failed == 0 {
                println!("[of-guard] ALL: OK (6/6 проверок пройдено)");
                0
            } else {
                println!(
                    "[of-guard] ALL: FAIL ({failed} из {} проверок с ошибками)",
                    checks.len()
                );
                1
            }
        }
        "structure" => structure::run(&base),
        "no-python" => hygiene::run_no_python(&base),
        "stubs" => hygiene::run_stubs(&base),
        "secrets" => hygiene::run_secrets(&base),
        "skills" => skills::run(&base),
        "docs" => docs::run(&base),
        _ => usage(),
    };
    std::process::exit(code);
}
