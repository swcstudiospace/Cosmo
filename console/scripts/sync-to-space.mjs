// Path B sync step (ADR-4 §1): sync the merged repo console/ tree over a
// target Space source tree — source files only.
//
//   bun scripts/sync-to-space.mjs <target-space-tree-dir> [--dry-run]
//
// Behaviour:
//  - Walks this console/ tree, skipping build/install artefacts
//    (node_modules/, .bun-cache/, .git/ anywhere; client/dist,
//    client/dist-cvm and server/dist at their exact paths; any
//    *.tsbuildinfo*) and NEVER touching data: any app.db* file is
//    excluded on both sides (ADR-1 step 2 — data is never part of a
//    source sync).
//  - Secret-shaped files are NEVER synced (.env*, *.pem, *.key,
//    *secret*, credentials*): a stray local config file under console/
//    must not ride a deploy into the Space tree. Exclusions are counted
//    and named in the manifest.
//  - Symlinks fail closed: a symlink anywhere in either tree stops the
//    sync with a named error (exit 1) rather than being silently
//    skipped or followed — a destination symlink must never let a copy
//    write through to somewhere outside the tree.
//  - Classifies every source file as added / changed / identical
//    against the target and prints the manifest with counts. Target-only
//    files are LISTED and left untouched: the sync writes over the
//    Space tree, it does not mirror-delete (the Space tree carries
//    platform files the repo does not own). The deployer reviews the
//    target-only list at deploy time; a repo-deleted file that must not
//    stay live is removed by hand in the same deploy and recorded
//    (README, Deploy section).
//  - --dry-run prints the manifest and writes nothing. Without it, the
//    added/changed files are copied (a destination path that is a
//    symlink is refused) and the manifest is printed again with
//    APPLIED. Run the deploy-anchor check
//    (scripts/verify-deploy-anchor.mjs) BEFORE this script, per the
//    README's Deploy section; this script does not re-check the anchor.
//  - Exit 0 on success; exit 1 on usage error, a missing/non-directory
//    target, or a symlink in either tree.
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
} from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const sourceRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const dryRun = args.includes("--dry-run");
const targetRoot = args.find((a) => !a.startsWith("--"));

if (
  !targetRoot ||
  !existsSync(targetRoot) ||
  !statSync(targetRoot).isDirectory()
) {
  console.error(
    "usage: bun scripts/sync-to-space.mjs <target-space-tree-dir> [--dry-run]",
  );
  process.exit(1);
}

const SKIP_DIR_NAMES = new Set(["node_modules", ".bun-cache", ".git"]);
const SKIP_DIR_PATHS = new Set([
  "client/dist",
  "client/dist-cvm",
  "server/dist",
]);
const isData = (name) => name.startsWith("app.db");
const isArtefact = (name) => name.includes(".tsbuildinfo");
const isSecretShape = (name) =>
  name.startsWith(".env") ||
  name.endsWith(".pem") ||
  name.endsWith(".key") ||
  name.toLowerCase().includes("secret") ||
  name.toLowerCase().startsWith("credentials");

const excludedSecrets = [];

function walk(root, dir, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    const rel = relative(root, full);
    if (entry.isSymbolicLink()) {
      console.error(`sync-to-space: symlink in tree, refusing: ${rel}`);
      process.exit(1);
    }
    if (entry.isDirectory()) {
      if (!SKIP_DIR_NAMES.has(entry.name) && !SKIP_DIR_PATHS.has(rel)) {
        walk(root, full, out);
      }
    } else if (entry.isFile()) {
      if (isData(entry.name) || isArtefact(entry.name)) continue;
      if (isSecretShape(entry.name)) {
        excludedSecrets.push(rel);
        continue;
      }
      out.push(full);
    }
  }
  return out;
}

const hash = (p) => createHash("sha256").update(readFileSync(p)).digest("hex");

const sourceList = walk(sourceRoot, sourceRoot);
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
const targetOnly = walk(targetRoot, targetRoot)
  .map((p) => relative(targetRoot, p))
  .filter((rel) => !sourceFiles.has(rel));

console.log(
  `sync-to-space: source=${sourceRoot} target=${targetRoot} mode=${dryRun ? "dry-run" : "apply"}`,
);
console.log(
  `added=${added.length} changed=${changed.length} identical=${identical} target-only-left-untouched=${targetOnly.length} secret-shaped-excluded=${excludedSecrets.length}`,
);
for (const rel of added) console.log(`  A ${rel}`);
for (const rel of changed) console.log(`  M ${rel}`);
for (const rel of targetOnly)
  console.log(`  T ${rel} (target-only, left untouched)`);
for (const rel of excludedSecrets)
  console.log(`  X ${rel} (secret-shaped, excluded)`);

if (!dryRun) {
  for (const rel of [...added, ...changed]) {
    const dst = join(targetRoot, rel);
    if (existsSync(dst) && lstatSync(dst).isSymbolicLink()) {
      console.error(
        `sync-to-space: destination is a symlink, refusing: ${rel}`,
      );
      process.exit(1);
    }
    mkdirSync(dirname(dst), { recursive: true });
    copyFileSync(join(sourceRoot, rel), dst);
  }
  console.log("APPLIED");
}
