// Path B sync step (ADR-4 §1): sync the merged repo console/ tree over a
// target Space source tree — source files only.
//
//   bun scripts/sync-to-space.mjs <target-space-tree-dir> [--dry-run]
//
// Behaviour:
//  - Arguments are strict: exactly one positional target directory and
//    the single optional flag --dry-run. Any unknown flag or extra
//    positional is a usage error (exit 1) — a typo such as --dryrun
//    must never silently turn into an apply.
//  - Walks this console/ tree, skipping build/install artefacts
//    (node_modules/, .bun-cache/, .git/ anywhere; client/dist,
//    client/dist-cvm and server/dist at their exact paths; any
//    *.tsbuildinfo*) and NEVER touching data: any app.db* file is
//    excluded on both sides (ADR-1 step 2 — data is never part of a
//    source sync).
//  - Secret-shaped files are NEVER synced. The matcher runs over the
//    full relative path, case-insensitively: any *.env / .env.* path
//    component (incl. prod.env / production.env), *.pem, *.key,
//    *.p12, *.pfx, id_* private-key names (id_rsa, id_ed25519,
//    id_ecdsa, …), *secret*, credentials*, *token*, .netrc, .npmrc.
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
//    against the target and prints the manifest with counts. Every
//    destination is lstat-checked BEFORE it is hashed or read: a
//    symlink, a directory, or any non-regular file (FIFO, socket,
//    device) where a file belongs is a named refusal, never an
//    uncaught error or a blocking read. Target-only files are LISTED
//    and left untouched: the sync writes over the Space tree, it does
//    not mirror-delete (the Space tree carries platform files the repo
//    does not own). The deployer reviews the target-only list at
//    deploy time; a repo-deleted file that must not stay live is
//    removed by hand in the same deploy and recorded (README, Deploy
//    section).
//  - The manifest (or, on a refusal, a summary with the counts and
//    lists accumulated so far) is printed BEFORE the refusal is
//    reported and the exit taken, so the deployer always sees what
//    state the sync assessed.
//  - Apply mode pre-flights EVERY destination (not a symlink, not a
//    directory) AND every ancestor directory of every destination
//    (an existing non-directory ancestor is a named refusal) before
//    the first copy, so the common failure modes abort with nothing
//    written. A mid-copy I/O failure can still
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
const positionals = [];
let dryRun = false;
let argsOk = true;
for (const a of args) {
  if (a === "--dry-run") dryRun = true;
  else if (a.startsWith("--")) argsOk = false;
  else positionals.push(a);
}
if (positionals.length !== 1) argsOk = false;
const targetRoot = positionals[0];

if (
  !argsOk ||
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
  /(^|\/)[^/]*\.env($|\.)|secret|credentials|token|\.(pem|key|p12|pfx)$|(^|\/)id_[a-z0-9_]+|\.netrc$|\.npmrc$/i;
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

// Manifest accumulators live outside the try so a refusal can still
// print the state assessed so far (header counts + lists) before the
// refusal line and exit.
const added = [];
const changed = [];
let identical = 0;
const sourceSecrets = [];
let targetOnly = null;
const targetSecrets = [];
let manifestPrinted = false;

function printManifest() {
  console.log(
    `sync-to-space: source=${sourceRoot} target=${targetRoot} mode=${dryRun ? "dry-run" : "apply"}`,
  );
  console.log(
    `added=${added.length} changed=${changed.length} identical=${identical} target-only-left-untouched=${targetOnly === null ? "unknown (target walk refused)" : targetOnly.length} secret-shaped-excluded=${sourceSecrets.length} target-secret-shaped=${targetSecrets.length}`,
  );
  for (const rel of added) console.log(`  A ${rel}`);
  for (const rel of changed) console.log(`  M ${rel}`);
  if (targetOnly !== null) {
    for (const rel of targetOnly)
      console.log(`  T ${rel} (target-only, left untouched)`);
  }
  for (const rel of sourceSecrets)
    console.log(`  X ${rel} (secret-shaped, excluded from sync)`);
  for (const rel of targetSecrets)
    console.log(`  W ${rel} (secret-shaped file present in target tree)`);
  manifestPrinted = true;
}

try {
  const sourceList = walk(sourceRoot, sourceRoot, sourceSecrets);
  for (const src of sourceList) {
    const rel = relative(sourceRoot, src);
    const dst = join(targetRoot, rel);
    let dstStat = null;
    try {
      dstStat = lstatSync(dst);
    } catch (err) {
      if (err.code === "ENOTDIR") {
        throw new SyncRefusal(
          `destination ancestor is not a directory: ${rel}`,
        );
      }
      if (err.code !== "ENOENT") throw err;
      dstStat = null; // genuinely does not exist
    }
    if (dstStat === null) {
      // A dangling symlink is invisible to lstat only via ENOENT on its
      // target with follow-symlinks calls; lstat itself reports it, so
      // reaching here means the destination genuinely does not exist.
      added.push(rel);
    } else if (dstStat.isSymbolicLink()) {
      throw new SyncRefusal(`symlink in tree, refusing: ${rel}`);
    } else if (dstStat.isDirectory()) {
      throw new SyncRefusal(
        `destination is a directory where a file belongs: ${rel}`,
      );
    } else if (!dstStat.isFile()) {
      throw new SyncRefusal(`destination is not a plain file: ${rel}`);
    } else if (hash(src) !== hash(dst)) changed.push(rel);
    else identical += 1;
  }

  const sourceFiles = new Set(sourceList.map((p) => relative(sourceRoot, p)));
  let targetRefusal = null;
  try {
    targetOnly = walk(targetRoot, targetRoot, targetSecrets)
      .map((p) => relative(targetRoot, p))
      .filter((rel) => !sourceFiles.has(rel));
  } catch (err) {
    if (err instanceof SyncRefusal) targetRefusal = err;
    else throw err;
  }

  printManifest();
  if (targetRefusal) throw targetRefusal;

  if (!dryRun) {
    // Pre-flight: refuse before the first write if any destination is
    // unusable (symlink or directory) or any ancestor of a destination
    // exists as a non-directory.
    for (const rel of [...added, ...changed]) {
      const dst = join(targetRoot, rel);
      if (existsSync(dst) && !lstatSync(dst).isFile()) {
        throw new SyncRefusal(`destination is not a plain file: ${rel}`);
      }
      const parts = rel.split("/");
      let ancestor = targetRoot;
      for (let i = 0; i < parts.length - 1; i++) {
        ancestor = join(ancestor, parts[i]);
        let ancStat = null;
        try {
          ancStat = lstatSync(ancestor);
        } catch {
          ancStat = null; // does not exist yet — mkdir will create it
        }
        if (ancStat !== null && !ancStat.isDirectory()) {
          throw new SyncRefusal(
            `destination ancestor is not a directory: ${parts.slice(0, i + 1).join("/")}`,
          );
        }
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
    if (!manifestPrinted) printManifest();
    console.error(`sync-to-space: ${err.message}`);
    process.exit(1);
  }
  throw err;
}
