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
//  - Secret-shaped files are NEVER synced. The matcher runs over the
//    full relative path, case-insensitively: .env*, *.pem, *.key,
//    *.p12, *.pfx, id_rsa*, *secret*, credentials*, *token*, .npmrc.
//    A stray local config file under console/ must not ride a deploy
//    into the Space tree. Exclusions are counted and named in the
//    manifest, separately for the source side (excluded from sync) and
//    the target side (reported as a warning — the sync does not delete
//    target files, see below).
//  - Symlinks fail closed: a symlink anywhere in either tree —
//    including the target root itself — stops the sync with a named
//    error (exit 1) rather than being silently skipped or followed: a
//    destination symlink must never let a copy write through to
//    somewhere outside the tree.
//  - Classifies every source file as added / changed / identical
//    against the target and prints the manifest with counts. A
//    destination that exists as a DIRECTORY where a file belongs is a
//    named refusal, not a crash. Target-only files are LISTED and left
//    untouched: the sync writes over the Space tree, it does not
//    mirror-delete (the Space tree carries platform files the repo
//    does not own). The deployer reviews the target-only list at
//    deploy time; a repo-deleted file that must not stay live is
//    removed by hand in the same deploy and recorded (README, Deploy
//    section).
//  - Apply mode pre-flights EVERY destination (not a symlink, not a
//    directory) before the first copy, so the common failure modes
//    abort with nothing written. A mid-copy I/O failure can still
//    leave a partial sync; the script is idempotent (re-run to
//    converge) and the deploy's rollback is version restore
//    (ADR-4 §4).
//  - --dry-run prints the manifest and writes nothing. Run the
//    deploy-anchor check (scripts/verify-deploy-anchor.mjs) BEFORE
//    this script, per the README's Deploy section; this script does
//    not re-check the anchor.
//  - Exit 0 on success; exit 1 on usage error, a missing/non-directory
//    or symlinked target, or a symlink in either tree.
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

class SyncRefusal extends Error {}

const sourceRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const dryRun = args.includes("--dry-run");
const targetRoot = args.find((a) => !a.startsWith("--"));

if (
  !targetRoot ||
  !existsSync(targetRoot) ||
  lstatSync(targetRoot).isSymbolicLink() ||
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
const SECRET_PATH =
  /(^|\/)\.env|secret|credentials|token|\.pem$|\.key$|\.p12$|\.pfx$|id_rsa|\.npmrc$/i;
const isSecretShape = (rel) => SECRET_PATH.test(rel);

function walk(root, dir, excludedSecrets, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    const rel = relative(root, full);
    if (entry.isSymbolicLink()) {
      throw new SyncRefusal(`symlink in tree, refusing: ${rel}`);
    }
    if (entry.isDirectory()) {
      if (!SKIP_DIR_NAMES.has(entry.name) && !SKIP_DIR_PATHS.has(rel)) {
        walk(root, full, excludedSecrets, out);
      }
    } else if (entry.isFile()) {
      if (isData(entry.name) || isArtefact(entry.name)) continue;
      if (isSecretShape(rel)) {
        excludedSecrets.push(rel);
        continue;
      }
      out.push(full);
    }
  }
  return out;
}

const hash = (p) => createHash("sha256").update(readFileSync(p)).digest("hex");

try {
  const sourceSecrets = [];
  const sourceList = walk(sourceRoot, sourceRoot, sourceSecrets);
  const added = [];
  const changed = [];
  let identical = 0;
  for (const src of sourceList) {
    const rel = relative(sourceRoot, src);
    const dst = join(targetRoot, rel);
    if (!existsSync(dst)) added.push(rel);
    else if (lstatSync(dst).isDirectory()) {
      throw new SyncRefusal(
        `destination is a directory where a file belongs: ${rel}`,
      );
    } else if (hash(src) !== hash(dst)) changed.push(rel);
    else identical += 1;
  }

  const sourceFiles = new Set(sourceList.map((p) => relative(sourceRoot, p)));
  const targetSecrets = [];
  const targetOnly = walk(targetRoot, targetRoot, targetSecrets)
    .map((p) => relative(targetRoot, p))
    .filter((rel) => !sourceFiles.has(rel));

  console.log(
    `sync-to-space: source=${sourceRoot} target=${targetRoot} mode=${dryRun ? "dry-run" : "apply"}`,
  );
  console.log(
    `added=${added.length} changed=${changed.length} identical=${identical} target-only-left-untouched=${targetOnly.length} secret-shaped-excluded=${sourceSecrets.length} target-secret-shaped=${targetSecrets.length}`,
  );
  for (const rel of added) console.log(`  A ${rel}`);
  for (const rel of changed) console.log(`  M ${rel}`);
  for (const rel of targetOnly)
    console.log(`  T ${rel} (target-only, left untouched)`);
  for (const rel of sourceSecrets)
    console.log(`  X ${rel} (secret-shaped, excluded from sync)`);
  for (const rel of targetSecrets)
    console.log(`  W ${rel} (secret-shaped file present in target tree)`);

  if (!dryRun) {
    // Pre-flight: refuse before the first write if any destination is
    // unusable (symlink or directory).
    for (const rel of [...added, ...changed]) {
      const dst = join(targetRoot, rel);
      if (existsSync(dst) && !lstatSync(dst).isFile()) {
        throw new SyncRefusal(`destination is not a plain file: ${rel}`);
      }
    }
    for (const rel of [...added, ...changed]) {
      const dst = join(targetRoot, rel);
      mkdirSync(dirname(dst), { recursive: true });
      copyFileSync(join(sourceRoot, rel), dst);
    }
    console.log("APPLIED");
  }
} catch (err) {
  if (err instanceof SyncRefusal) {
    console.error(`sync-to-space: ${err.message}`);
    process.exit(1);
  }
  throw err;
}
