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
//   bun scripts/verify-deploy-anchor.mjs --pin <base64-sha512> <target>
//   VERIFY_DEPLOY_ANCHOR_SHA512=<base64-sha512> bun scripts/verify-deploy-anchor.mjs <target>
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
//
// Wave 74.1 round 2 hardening:
// - F-2: every path is resolved/normalised before use. A package.json
//   file: dependency is resolved against the target tree and CONFINED
//   to it — a "../" traversal escaping the tree fails closed instead
//   of letting the "target tarball" be any file on disk.
// - F-12: the enforcement is inherently partly self-referential — the
//   script, the pin and the repo tarball live in the same tree the
//   operator syncs, and Ove has ACCEPTED that vendored-SDK trust model
//   as the documented owner position (2026-12-18; see the wave
//   record). What code can still strengthen, it does: (a) the script
//   refuses to run against its own tree — verifying the repo against
//   itself proves nothing and is treated as an operator error, not a
//   pass; (b) an out-of-band pin supplied via --pin or the
//   VERIFY_DEPLOY_ANCHOR_SHA512 environment variable, when provided,
//   is authoritative: both tarballs must match IT, and the in-tree
//   pin must agree with it, so a tree that quietly re-pinned itself
//   cannot pass an operator who supplies the pin from outside.
import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import { dirname, isAbsolute, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const consoleDir = resolve(join(dirname(fileURLToPath(import.meta.url)), ".."));
const repoTarball = join(consoleDir, "vendor", "space-sdk.tgz");

function fail(message) {
  console.error(`verify-deploy-anchor: ${message}`);
  process.exit(1);
}

const argv = process.argv.slice(2);
let outOfBandPin = process.env.VERIFY_DEPLOY_ANCHOR_SHA512 ?? null;
const positional = [];
for (let i = 0; i < argv.length; i++) {
  const arg = argv[i];
  if (arg === "--pin") {
    const next = argv[i + 1];
    if (!next) fail("--pin requires a base64 sha512 value.");
    outOfBandPin = next;
    i += 1;
  } else if (typeof arg === "string" && arg.startsWith("--pin=")) {
    outOfBandPin = arg.slice("--pin=".length);
  } else {
    positional.push(arg);
  }
}

const targetArg = positional[0];
if (!targetArg) {
  fail(
    "usage: bun scripts/verify-deploy-anchor.mjs [--pin <base64-sha512>] <target-space-tree-dir>\n" +
      "  The target is the Space source tree the merged console/ tree is\n" +
      "  about to be synced over (see the Deploy steps in console/README.md).",
  );
}

function checkPinFormat(pin, label) {
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(pin) || pin.length < 80) {
    fail(`${label} does not contain a base64 sha512 pin.`);
  }
}

const pinPath = join(consoleDir, "vendor", "space-sdk.sha512");
let inTreePin;
try {
  inTreePin = readFileSync(pinPath, "utf8").trim();
} catch {
  fail(`cannot read the reviewed pin at ${pinPath}.`);
}
checkPinFormat(inTreePin, pinPath);

let expected = inTreePin;
if (outOfBandPin !== null) {
  outOfBandPin = outOfBandPin.trim();
  checkPinFormat(
    outOfBandPin,
    "the out-of-band pin (--pin / VERIFY_DEPLOY_ANCHOR_SHA512)",
  );
  if (outOfBandPin !== inTreePin) {
    fail(
      "the out-of-band pin does not agree with the in-tree pin in\n" +
        `  vendor/space-sdk.sha512 — the tree's pin changed outside the\n` +
        "  operator's view, which is exactly what the out-of-band pin\n" +
        "  exists to catch. Do not sync; review the pin change in a PR.\n" +
        `  expected (out-of-band): ${outOfBandPin}\n  actual (in-tree pin):   ${inTreePin}`,
    );
  }
  expected = outOfBandPin;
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

const repoHash = sha512Of(repoTarball, "the repo tarball");
if (repoHash !== expected) {
  fail(
    "the repo tarball does not match the reviewed pin in vendor/space-sdk.sha512.\n" +
      `  expected (pin):  ${expected}\n  actual (repo):   ${repoHash}\n` +
      "Run scripts/verify-vendor-sdk.mjs for the full in-repo check.",
  );
}

// Resolve the target before any use of it (F-2), and refuse the
// self-verification the F-12 disposition names: the target must be a
// DIFFERENT tree from the one this script ships in.
const targetPath = resolve(targetArg);
if (targetPath === consoleDir) {
  fail(
    "the target is this script's own console/ tree. Verifying the repo\n" +
      "  against itself proves nothing — pass the platform-issued Space\n" +
      "  source tree the deploy is about to sync over.",
  );
}

function locateTargetTarball(dir) {
  if (dir.endsWith(".tgz")) {
    let isFile = false;
    try {
      isFile = statSync(dir).isFile();
    } catch {
      isFile = false;
    }
    if (!isFile) fail(`the target tarball path ${dir} is not a readable file.`);
    if (dir === repoTarball) {
      fail(
        "the target tarball is the repo's own vendor/space-sdk.tgz — self-verification proves nothing.",
      );
    }
    return dir;
  }
  const vendored = join(dir, "vendor", "space-sdk.tgz");
  if (existsSync(vendored)) {
    if (vendored === repoTarball) {
      fail(
        "the target tree's vendored tarball is the repo's own — self-verification proves nothing.",
      );
    }
    return vendored;
  }
  try {
    const pkg = JSON.parse(readFileSync(join(dir, "package.json"), "utf8"));
    const dep = pkg.dependencies?.["@hatch/space-sdk"] ?? "";
    if (typeof dep === "string" && dep.startsWith("file:")) {
      const p = dep.slice("file:".length);
      const depPath = isAbsolute(p) ? resolve(p) : resolve(dir, p);
      // Confine the read to the target tree (F-2): a file: dependency
      // that resolves outside the tree (../ traversal or an absolute
      // escape) is not the tree's platform-issued tarball.
      if (depPath !== dir && !depPath.startsWith(dir + sep)) {
        fail(
          `the target tree's @hatch/space-sdk file: dependency resolves\n` +
            `  outside the target tree (${depPath}) — refusing to read\n` +
            "  outside the tree being verified.",
        );
      }
      if (depPath === repoTarball) {
        fail(
          "the target tree's file: dependency points at the repo's own tarball — self-verification proves nothing.",
        );
      }
      return depPath;
    }
  } catch (err) {
    if (err && err.code === "E_ANCHOR_FAIL") throw err;
    // Fall through to the failure below.
  }
  fail(
    `cannot locate the platform-issued SDK tarball in ${dir}: no ` +
      "vendor/space-sdk.tgz and no file: @hatch/space-sdk dependency in " +
      "its package.json.",
  );
}

const targetHash = sha512Of(
  locateTargetTarball(targetPath),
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
    `matches the reviewed pin${outOfBandPin !== null ? " (confirmed against the out-of-band pin)" : ""}; the deploy may proceed to the sync step.`,
);
