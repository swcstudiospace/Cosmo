// Deploy-anchor enforcement for the vendored Space SDK (PR #135
// follow-up F-109).
//
// The in-repo checks (scripts/verify-vendor-sdk.mjs, run in CI) prove
// the tarball, the sha512 pin, the contents manifest and bun.lock all
// agree with EACH OTHER — but every one of those anchors is PR-
// controlled, so a PR could replace the tarball and its pins together
// and stay self-consistent. The one external anchor is the
// platform-issued copy already in the target Space tree: the deploy
// must not proceed on a tarball whose sha512 differs from it. That
// comparison used to live only as prose in console/README.md's deploy
// steps; this script is the code enforcement of that step, run BEFORE
// the merged tree is synced over the Space source tree:
//
//   bun scripts/verify-deploy-anchor.mjs <target-space-tree-dir>
//
// It fails closed (exit 1) when: the target tree or its tarball is
// missing, either tarball cannot be hashed, the repo tarball does not
// match the reviewed pin in vendor/space-sdk.sha512, or the target
// tree's tarball sha512 differs from the pin. It writes nothing.
//
// The target argument is the Space source tree; the platform-issued
// tarball inside it is located as <tree>/vendor/space-sdk.tgz when the
// tree carries the vendored layout, and otherwise via the tree's
// package.json "@hatch/space-sdk" file: dependency (the pre-vendoring
// layout, where the dependency points at the platform's own dist
// tarball). A direct path to a .tgz file is also accepted.
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

const consoleDir = join(dirname(fileURLToPath(import.meta.url)), "..");

function fail(message) {
  console.error(`verify-deploy-anchor: ${message}`);
  process.exit(1);
}

const targetDir = process.argv[2];
if (!targetDir) {
  fail(
    "usage: bun scripts/verify-deploy-anchor.mjs <target-space-tree-dir>\n" +
      "  The target is the Space source tree the merged console/ tree is\n" +
      "  about to be synced over (see the Deploy steps in console/README.md).",
  );
}

const pinPath = join(consoleDir, "vendor", "space-sdk.sha512");
let expected;
try {
  expected = readFileSync(pinPath, "utf8").trim();
} catch {
  fail(`cannot read the reviewed pin at ${pinPath}.`);
}
if (!/^[A-Za-z0-9+/]+={0,2}$/.test(expected) || expected.length < 80) {
  fail(`${pinPath} does not contain a base64 sha512 pin.`);
}

function sha512Of(path, label) {
  let bytes;
  try {
    bytes = readFileSync(path);
  } catch {
    fail(`cannot read ${label} at ${path}.`);
  }
  return createHash("sha512").update(bytes).digest("base64");
}

const repoHash = sha512Of(
  join(consoleDir, "vendor", "space-sdk.tgz"),
  "the repo tarball",
);
if (repoHash !== expected) {
  fail(
    "the repo tarball does not match the reviewed pin in vendor/space-sdk.sha512.\n" +
      `  expected (pin):  ${expected}\n  actual (repo):   ${repoHash}\n` +
      "Run scripts/verify-vendor-sdk.mjs for the full in-repo check.",
  );
}

function locateTargetTarball(dir) {
  if (dir.endsWith(".tgz")) return dir;
  const vendored = join(dir, "vendor", "space-sdk.tgz");
  if (existsSync(vendored)) return vendored;
  try {
    const pkg = JSON.parse(readFileSync(join(dir, "package.json"), "utf8"));
    const dep = pkg.dependencies?.["@hatch/space-sdk"] ?? "";
    if (typeof dep === "string" && dep.startsWith("file:")) {
      const p = dep.slice("file:".length);
      return isAbsolute(p) ? p : join(dir, p);
    }
  } catch {
    // Fall through to the failure below.
  }
  fail(
    `cannot locate the platform-issued SDK tarball in ${dir}: no ` +
      "vendor/space-sdk.tgz and no file: @hatch/space-sdk dependency in " +
      "its package.json.",
  );
}

const targetHash = sha512Of(
  locateTargetTarball(targetDir),
  "the target Space tree's tarball",
);
if (targetHash !== expected) {
  fail(
    "DEPLOY STOPPED: the target Space tree's platform-issued SDK tarball\n" +
      "does not match the merged tree's reviewed pin — the binary changed\n" +
      "outside a platform re-export, which vendor/PROVENANCE.md forbids.\n" +
      `  expected (pin):   ${expected}\n  actual (target):  ${targetHash}\n` +
      "Do not sync. Re-export the Space tree from the platform and review\n" +
      "the pin change in a PR instead.",
  );
}

console.log(
  "verify-deploy-anchor: the target Space tree's platform-issued tarball " +
    "matches the reviewed pin; the deploy may proceed to the sync step.",
);
