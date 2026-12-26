#!/usr/bin/env node
// Generates omniforge_update.json and SHA256SUMS.txt for the in-app updater.
// Usage:
//   node scripts/generate_update_manifest.mjs --dist dist --version 0.1.0 --build 1 \
//     --tag auto-latest --repo thodstein/omniforge [--notes "..."] [--released-at ISO]
// Mirrors are derived from --mirrors (comma separated templates with {url}) or the
// UPDATE_MIRROR_TEMPLATES env variable, falling back to the built-in public proxy list.
import { createHash } from "node:crypto";
import {
  existsSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { join, resolve } from "node:path";

const DEFAULT_MIRROR_TEMPLATES = [
  "https://gh-proxy.com/{url}",
  "https://ghproxy.net/{url}",
  "https://gh-proxy.org/{url}",
  "https://ghfile.geekertao.top/{url}",
];

// Asset key in omniforge_update.json -> file name inside --dist.
const ASSET_FILES = [
  ["android", "OmniForge-android-universal.apk"],
  ["android_arm64", "OmniForge-android-arm64-v8a.apk"],
  ["android_armv7", "OmniForge-android-armeabi-v7a.apk"],
  ["windows", "OmniForge-windows-x64.zip"],
];

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (!arg.startsWith("--")) continue;
    const key = arg.slice(2);
    const value =
      argv[i + 1] && !argv[i + 1].startsWith("--") ? argv[++i] : "true";
    out[key] = value;
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
if (args.help === "true") {
  console.log(
    "Usage: node scripts/generate_update_manifest.mjs --dist dist --version X.Y.Z --build N --tag <auto-latest|vX.Y.Z> --repo owner/name [--notes text] [--released-at ISO] [--mirrors tpl1,tpl2]",
  );
  process.exit(0);
}

const dist = resolve(args.dist ?? "dist");
const version = (args.version ?? "").trim();
const build = Number.parseInt(args.build ?? "0", 10);
const tag = (args.tag ?? "auto-latest").trim();
const repo = (
  args.repo ??
  process.env.GITHUB_REPOSITORY ??
  "thodstein/omniforge"
).trim();
const notes = (args.notes ?? `OmniForge ${version} (сборка ${build})`).trim();
const releasedAt = (
  args["released-at"] ?? new Date().toISOString().replace(/\.\d{3}Z$/, "Z")
).trim();
const mirrorTemplates = (
  args.mirrors ??
  process.env.UPDATE_MIRROR_TEMPLATES ??
  ""
)
  .split(/[\n,]/)
  .map((item) => item.trim())
  .filter(Boolean);
const templates =
  mirrorTemplates.length > 0 ? mirrorTemplates : DEFAULT_MIRROR_TEMPLATES;

if (!version || !Number.isFinite(build) || build <= 0) {
  console.error(
    "generate_update_manifest: нужны --version X.Y.Z и --build N (> 0)",
  );
  process.exit(2);
}
if (!existsSync(dist) || !statSync(dist).isDirectory()) {
  console.error(`generate_update_manifest: каталог ${dist} не найден`);
  process.exit(2);
}

const sha256 = (buffer) => createHash("sha256").update(buffer).digest("hex");

const assets = {};
const checksumLines = [];
for (const [key, fileName] of ASSET_FILES) {
  const filePath = join(dist, fileName);
  if (!existsSync(filePath)) continue;
  const data = readFileSync(filePath);
  const primaryUrl = `https://github.com/${repo}/releases/download/${encodeURIComponent(tag)}/${encodeURIComponent(fileName)}`;
  assets[key] = {
    file_name: fileName,
    size: data.length,
    sha256: sha256(data),
    url: primaryUrl,
    mirrors: templates.map((template) =>
      template.replaceAll("{url}", primaryUrl),
    ),
  };
  checksumLines.push(`${sha256(data)}  ${fileName}`);
}

if (Object.keys(assets).length === 0) {
  console.error(
    `generate_update_manifest: в ${dist} нет ни одного известного артефакта (${ASSET_FILES.map(([, f]) => f).join(", ")})`,
  );
  process.exit(1);
}

const manifest = {
  format: 1,
  version,
  build,
  release_tag: tag,
  released_at: releasedAt,
  notes,
  assets,
};

const manifestPath = join(dist, "omniforge_update.json");
writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, "utf8");
// Checksums for every artifact plus already-generated files in dist (excluding the manifest itself).
for (const name of readdirSync(dist).sort()) {
  if (name === "omniforge_update.json" || name === "SHA256SUMS.txt") continue;
  if (checksumLines.some((line) => line.endsWith(`  ${name}`))) continue;
  const full = join(dist, name);
  if (statSync(full).isFile())
    checksumLines.push(`${sha256(readFileSync(full))}  ${name}`);
}
writeFileSync(
  join(dist, "SHA256SUMS.txt"),
  `${checksumLines.join("\n")}\n`,
  "utf8",
);

console.log(`manifest: ${manifestPath}`);
console.log(`assets: ${Object.keys(assets).join(", ")}`);
console.log(
  `version ${version}, build ${build}, tag ${tag}, mirrors per asset: ${templates.length}`,
);
