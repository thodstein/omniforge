#!/usr/bin/env node
// Generates omniforge_update.json and SHA256SUMS.txt for the in-app updater.
// Usage:
//   node scripts/generate_update_manifest.mjs --dist dist --version 0.1.0 --build 1 \
//     --tag auto-latest --repo thodstein/omniforge [--cdn-dir dist-cdn] [--cdn-branch dist] \
//     [--notes "..."] [--released-at ISO]
//
// Mirror strategy (works without VPN):
//   1. GitHub Releases primary URL (always listed first in `url`).
//   2. Files <= 19 MiB are mirrored as-is to the `dist` branch (passed via --cdn-dir) and exposed through
//      jsDelivr, raw.githack and raw.githubusercontent — these CDNs are reachable in regions where
//      GitHub / public gh-proxy mirrors are slow or blocked.
//   3. Larger files (APKs) are split into <= 18 MiB parts in the `dist` branch (field `parts`), so the
//      app can fetch every part from the same CDNs and assemble/verify the whole file locally.
//   4. Public gh-proxy templates ({url}) are appended as an additional fallback layer.
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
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

// Asset key in omniforge_update.json -> file name inside --dist (and --cdn-dir).
const ASSET_FILES = [
  ["android", "OmniForge-android-universal.apk"],
  ["android_arm64", "OmniForge-android-arm64-v8a.apk"],
  ["android_armv7", "OmniForge-android-armeabi-v7a.apk"],
  ["windows", "OmniForge-windows-x64.zip"],
];

const CDN_PART_THRESHOLD = 19 * 1024 * 1024; // jsDelivr serves files up to 20 MiB
const CDN_PART_SIZE = 18 * 1024 * 1024;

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
    "Usage: node scripts/generate_update_manifest.mjs --dist dist --version X.Y.Z --build N --tag <auto-latest|vX.Y.Z> --repo owner/name [--cdn-dir dir] [--cdn-branch dist] [--notes text] [--released-at ISO] [--mirrors tpl1,tpl2]",
  );
  process.exit(0);
}

const dist = resolve(args.dist ?? "dist");
const cdnDir = args["cdn-dir"] ? resolve(args["cdn-dir"]) : null;
const cdnBranch = (args["cdn-branch"] ?? "dist").trim();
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
  .filter((item) => item && item.includes("{url}"));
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
if (cdnDir) mkdirSync(cdnDir, { recursive: true });

const sha256 = (buffer) => createHash("sha256").update(buffer).digest("hex");
const encodePath = (name) => encodeURIComponent(name);

// CDN URLs for a file/part in the `dist` branch: raw.githack (fresh branch content) →
// raw.githubusercontent → jsDelivr (≤ 20 MiB, branch-alias cache may lag behind force-pushes,
// so it is tried last; the app verifies SHA-256 and falls back on mismatch).
function cdnUrlsFor(fileName, size) {
  const encoded = encodePath(fileName);
  const urls = [
    `https://raw.githack.com/${repo}/${cdnBranch}/${encoded}`,
    `https://raw.githubusercontent.com/${repo}/${cdnBranch}/${encoded}`,
  ];
  if (size <= CDN_PART_THRESHOLD) {
    urls.push(`https://cdn.jsdelivr.net/gh/${repo}@${cdnBranch}/${encoded}`);
  }
  return urls;
}

const assets = {};
const checksumLines = [];
for (const [key, fileName] of ASSET_FILES) {
  const filePath = join(dist, fileName);
  if (!existsSync(filePath)) continue;
  const data = readFileSync(filePath);
  const digest = sha256(data);
  const primaryUrl = `https://github.com/${repo}/releases/download/${encodeURIComponent(tag)}/${encodePath(fileName)}`;
  const asset = {
    file_name: fileName,
    size: data.length,
    sha256: digest,
    url: primaryUrl,
    mirrors: [],
  };
  if (cdnDir) {
    if (data.length <= CDN_PART_THRESHOLD) {
      // Whole file mirrored to the dist branch (served by jsDelivr, raw.githack, raw.githubusercontent).
      writeFileSync(join(cdnDir, fileName), data);
      asset.mirrors.push(...cdnUrlsFor(fileName, data.length));
    } else {
      // Split into parts <= 18 MiB so every part fits the jsDelivr 20 MiB limit.
      const parts = [];
      let offset = 0;
      let index = 1;
      while (offset < data.length) {
        const end = Math.min(offset + CDN_PART_SIZE, data.length);
        const chunk = data.subarray(offset, end);
        const partName = `${fileName}.part${String(index).padStart(2, "0")}`;
        writeFileSync(join(cdnDir, partName), chunk);
        parts.push({
          file_name: partName,
          size: chunk.length,
          sha256: sha256(chunk),
          // Cached CDN URLs in priority order; the app also derives its own candidates from AppConfig.
          urls: cdnUrlsFor(partName, chunk.length),
        });
        offset = end;
        index++;
      }
      asset.parts = parts;
    }
  }
  // Public gh-proxy mirrors of the GitHub Release asset.
  asset.mirrors.push(
    ...templates.map((template) => template.replaceAll("{url}", primaryUrl)),
  );
  assets[key] = asset;
  checksumLines.push(`${digest}  ${fileName}`);
}

if (Object.keys(assets).length === 0) {
  console.error(
    `generate_update_manifest: в ${dist} нет ни одного известного артефакта (${ASSET_FILES.map(([, f]) => f).join(", ")})`,
  );
  process.exit(1);
}

// Дополнительные артефакты релиза (не участвуют в автообновлении, но входят в SHA256SUMS).
for (const fileName of [
  `OmniForge-setup-${version}.exe`,
  "OmniForge-android-x86_64.apk",
  "OmniForge-android-universal.aab",
]) {
  const filePath = join(dist, fileName);
  if (!existsSync(filePath)) continue;
  checksumLines.push(`${sha256(readFileSync(filePath))}  ${fileName}`);
}

const manifest = {
  format: 2,
  version,
  build,
  release_tag: tag,
  released_at: releasedAt,
  notes,
  cdn: {
    branch: cdnBranch,
    part_size: CDN_PART_SIZE,
  },
  assets,
};

const manifestJson = `${JSON.stringify(manifest, null, 2)}\n`;
const manifestPath = join(dist, "omniforge_update.json");
writeFileSync(manifestPath, manifestJson, "utf8");
if (cdnDir) {
  writeFileSync(join(cdnDir, "omniforge_update.json"), manifestJson, "utf8");
}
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
for (const [key, asset] of Object.entries(assets)) {
  const partInfo = asset.parts ? `, parts: ${asset.parts.length}` : "";
  console.log(`  ${key}: ${asset.file_name} (${asset.size} bytes${partInfo})`);
}
console.log(
  `version ${version}, build ${build}, tag ${tag}, cdn branch ${cdnDir ? cdnBranch : "(disabled)"}`,
);
