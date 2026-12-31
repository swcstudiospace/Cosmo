// Path B sync step (ADR-4 §1): sync the merged repo console/ tree over a
// target Space source tree — source files only.
//
//   bun scripts/sync-to-space.mjs <target-space-tree-dir> [--dry-run]
//
// Behaviour:
//  - Walks this console/ tree, skipping build/install artefacts
//    (node_modules/, .bun-cache/, client/dist*, server/dist/,
//    *.tsbuildinfo) and NEVER touching data: any app.db* file is excluded
//    on both sides (ADR-1 step 2 — data is never part of a source sync).
//  - Classifies every source file as added / changed / identical against
//    the target and prints the manifest with counts. Target-only files
//    are listed and LEFT UNTOUCHED: the sync writes over the Space tree,
//    it does not mirror-delete (the Space tree carries platform files the
//    repo does not own).
//  - --dry-run prints the manifest and writes nothing. Without it, the
//    added/changed files are copied and the manifest is printed again
//    with APPLIED. Run the deploy-anchor check
//    (scripts/verify-deploy-anchor.mjs) BEFORE this script, per the
//    README's Deploy section; this script does not re-check the anchor.
//  - Exit 0 on success; exit 1 on usage error or a missing target tree.
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
} from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const sourceRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const dryRun = args.includes("--dry-run");
const targetRoot = args.find((a) => !a.startsWith("--"));

if (!targetRoot || !existsSync(targetRoot)) {
  console.error(
    "usage: bun scripts/sync-to-space.mjs <target-space-tree-dir> [--dry-run]",
  );
  process.exit(1);
}

const SKIP_DIRS = new Set([
  "node_modules",
  ".bun-cache",
  "dist",
  "dist-cvm",
  ".git",
]);
const isData = (name) => name.startsWith("app.db");
const isArtefact = (name) => name.includes(".tsbuildinfo");

function walk(dir, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (!SKIP_DIRS.has(entry.name)) walk(join(dir, entry.name), out);
    } else if (entry.isFile()) {
      if (!isData(entry.name) && !isArtefact(entry.name)) {
        out.push(join(dir, entry.name));
      }
    }
  }
  return out;
}

const hash = (p) => createHash("sha256").update(readFileSync(p)).digest("hex");

const sourceList = walk(sourceRoot);
const added = [];
const changed = [];
let identical = 0;
for (const src of sourceList) {
  const rel = relative(sourceRoot, src);
  const dst = join(targetRoot, rel);
  if (!existsSync(dst)) added.push(rel);
  else if (hash(src) !== hash(dst)) changed.push(rel);
  else identical += 1;
}

const sourceFiles = new Set(sourceList.map((p) => relative(sourceRoot, p)));
const targetOnly = walk(targetRoot)
  .map((p) => relative(targetRoot, p))
  .filter((rel) => !sourceFiles.has(rel));

console.log(
  `sync-to-space: source=${sourceRoot} target=${targetRoot} mode=${dryRun ? "dry-run" : "apply"}`,
);
console.log(
  `added=${added.length} changed=${changed.length} identical=${identical} target-only-left-untouched=${targetOnly.length}`,
);
for (const rel of added) console.log(`  A ${rel}`);
for (const rel of changed) console.log(`  M ${rel}`);

if (!dryRun) {
  for (const rel of [...added, ...changed]) {
    const dst = join(targetRoot, rel);
    mkdirSync(dirname(dst), { recursive: true });
    copyFileSync(join(sourceRoot, rel), dst);
  }
  console.log("APPLIED");
}
