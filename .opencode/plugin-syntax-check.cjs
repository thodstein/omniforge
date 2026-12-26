// Syntax check for OpenCode plugins (.opencode/plugins/*.ts).
// Strips TypeScript types with Node's built-in module.stripTypeScriptTypes (Node 22.13+/24+)
// and runs `node --check` on the resulting ESM, so no extra dependencies are needed.
// Usage: node .opencode/plugin-syntax-check.cjs .opencode/plugins/*.ts
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const moduleApi = require("node:module");

function expandArgument(argument) {
  argument = argument.replace(/\\/g, "/");
  if (!/[?*]/.test(argument)) return [argument];

  // Windows shells commonly pass `*.ts` literally to Node. Expand simple globs shell-independently.
  const slash = argument.lastIndexOf("/");
  const directory = slash >= 0 ? argument.slice(0, slash) || "." : ".";
  const pattern = slash >= 0 ? argument.slice(slash + 1) : argument;
  const escaped = pattern
    .replace(/[.+^${}()|[\]\\]/g, "\\$&")
    .replace(/\*/g, ".*")
    .replace(/\?/g, ".");
  const matcher = new RegExp(`^${escaped}$`, "i");

  if (!fs.existsSync(directory) || !fs.statSync(directory).isDirectory())
    return [argument];
  return fs
    .readdirSync(directory, { withFileTypes: true })
    .filter((entry) => entry.isFile() && matcher.test(entry.name))
    .map((entry) => path.join(directory, entry.name));
}

function checkFile(file) {
  let source;
  try {
    source = fs.readFileSync(file, "utf8");
  } catch (error) {
    return { ok: false, output: `cannot read file: ${error.message}` };
  }

  let target = file;
  let tempPath = null;
  if (typeof moduleApi.stripTypeScriptTypes === "function") {
    try {
      const stripped = moduleApi.stripTypeScriptTypes(source, {
        mode: "strip",
      });
      tempPath = path.join(
        os.tmpdir(),
        `oc-plugin-check-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.mjs`,
      );
      fs.writeFileSync(tempPath, stripped, "utf8");
      target = tempPath;
    } catch (error) {
      return {
        ok: false,
        output: `TypeScript syntax error: ${error.message}`,
      };
    }
  }

  const args = tempPath
    ? ["--check", target]
    : ["--experimental-strip-types", "--check", target];
  const result = spawnSync(process.execPath, args, { encoding: "utf8" });
  if (tempPath) {
    try {
      fs.unlinkSync(tempPath);
    } catch {
      // ignore temp cleanup errors
    }
  }
  return {
    ok: result.status === 0,
    output: `${result.stdout ?? ""}${result.stderr ?? ""}`.trim(),
  };
}

const files = process.argv.slice(2).flatMap(expandArgument);
if (files.length === 0) {
  console.error("usage: node .opencode/plugin-syntax-check.cjs <files...>");
  process.exit(2);
}

let failed = false;
for (const file of files) {
  const result = checkFile(file);
  if (result.ok) {
    console.log(`OK ${path.basename(file)}`);
    continue;
  }
  failed = true;
  console.log(`FAIL ${path.basename(file)}`);
  const lines = result.output
    .split(/\r?\n/)
    .filter(
      (line) =>
        !line.includes("ExperimentalWarning") &&
        !line.includes("trace-warnings"),
    )
    .slice(0, 20);
  for (const line of lines) console.log(`  ${line}`);
}
process.exit(failed ? 1 : 0);
