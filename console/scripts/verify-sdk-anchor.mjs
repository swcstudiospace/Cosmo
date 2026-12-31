// Verifies the vendored @hatch/space-sdk tarball against an anchor
// pin that does NOT come from the change under test (PR #135 review
// F-3).
//
// scripts/verify-vendor-sdk.mjs proves the tarball, the in-repo pins
// and the lockfile agree with each other — but all of those live in
// the same PR, so a PR that swaps the tarball can regenerate every
// one of them and the check still passes while the tarball's code
// runs during install. This script closes that: the caller supplies
// pin files read from OUTSIDE the change under test (the PR's base
// branch, extracted by the workflows — see console-ci.yml's anchor
// step and the base-controlled console-sdk-anchor.yml), and the
// tarball must match the base branch's current pin
// (vendor/space-sdk.sha512) or its approved next pin
// (vendor/space-sdk.pending.sha512, the pin-first half of the SDK
// update procedure in vendor/PROVENANCE.md).
//
// The tarball is hashed as bytes only — nothing in it is extracted
// or executed — so this check is safe to run before install.
//
// Usage: node scripts/verify-sdk-anchor.mjs <tarball> [pinFile] [pendingPinFile]
// A pin file that does not exist means "no pin recorded at the
// anchor" and is skipped. If NEITHER pin exists, the anchor cannot
// bind yet (bootstrap: the change that records the first pin has
// nothing outside itself to be checked against) — the script says
// so loudly and exits 0; every later change is bound.
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";

const [tarballPath, pinPath, pendingPinPath] = process.argv.slice(2);

function fail(message) {
  console.error(`verify-sdk-anchor: ${message}`);
  process.exit(1);
}

if (!tarballPath) {
  fail("usage: verify-sdk-anchor.mjs <tarball> [pinFile] [pendingPinFile]");
}
if (!existsSync(tarballPath)) {
  fail(`tarball not found: ${tarballPath}`);
}

function readPin(path) {
  if (!path || !existsSync(path)) return null;
  const value = readFileSync(path, "utf8").trim();
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(value) || value.length < 80) {
    fail(`${path} does not contain a base64 sha512 pin.`);
  }
  return value;
}

const currentPin = readPin(pinPath);
const pendingPin = readPin(pendingPinPath);

if (currentPin === null && pendingPin === null) {
  console.log(
    "verify-sdk-anchor: BOOTSTRAP — no SDK pin is recorded outside this change yet, " +
      "so there is no external anchor to check the tarball against. The in-repo pins " +
      "and this change's review are the only anchor for this change; every later " +
      "change is bound by the pin this one records.",
  );
  process.exit(0);
}

const actual = createHash("sha512")
  .update(readFileSync(tarballPath))
  .digest("base64");

if (currentPin !== null && actual === currentPin) {
  console.log(
    "verify-sdk-anchor: tarball matches the anchor pin recorded outside this change.",
  );
  process.exit(0);
}
if (pendingPin !== null && actual === pendingPin) {
  console.log(
    "verify-sdk-anchor: tarball matches the approved next pin recorded outside this change " +
      "(pin-first SDK update, second half).",
  );
  process.exit(0);
}

fail(
  "vendor/space-sdk.tgz does not match any SDK pin recorded outside this change.\n" +
    `  actual (tarball): ${actual}\n` +
    (currentPin !== null ? `  anchor pin:       ${currentPin}\n` : "") +
    (pendingPin !== null ? `  anchor next pin:  ${pendingPin}\n` : "") +
    "A tarball change cannot anchor itself: land the new pin first (vendor/space-sdk.pending.sha512, " +
    "see vendor/PROVENANCE.md), then change the tarball to match it.",
);
