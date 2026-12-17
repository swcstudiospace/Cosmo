// Verifies the vendored @hatch/space-sdk tarball against the reviewed
// pin in vendor/space-sdk.sha512 (PR #135 review F-20).
//
// The tarball is a binary build artifact of the platform SDK: its bytes
// cannot be reviewed in a diff, yet bun install and the builds execute
// its code. The pin file is plain text, so replacing the tarball
// requires a visible, reviewable change to the expected hash in the
// same PR — and this check (run in console-ci before install) fails
// the build whenever the two disagree, or when the bun.lock integrity
// pin disagrees with either.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const consoleDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const tarballPath = join(consoleDir, "vendor", "space-sdk.tgz");
const pinPath = join(consoleDir, "vendor", "space-sdk.sha512");

const expected = readFileSync(pinPath, "utf8").trim();
if (!/^[A-Za-z0-9+/]+={0,2}$/.test(expected) || expected.length < 80) {
  console.error(`verify-vendor-sdk: ${pinPath} does not contain a base64 sha512 pin.`);
  process.exit(1);
}

const actual = createHash("sha512").update(readFileSync(tarballPath)).digest("base64");
if (actual !== expected) {
  console.error(
    "verify-vendor-sdk: vendor/space-sdk.tgz does not match the reviewed pin in vendor/space-sdk.sha512.\n" +
      `  expected (pin): ${expected}\n  actual (file):  ${actual}\n` +
      "If the SDK was updated deliberately, update the pin file in the same change so the new hash is reviewed.",
  );
  process.exit(1);
}

const lock = readFileSync(join(consoleDir, "bun.lock"), "utf8");
if (!lock.includes(`sha512-${expected}`)) {
  console.error(
    "verify-vendor-sdk: bun.lock does not carry the pinned sha512 for @hatch/space-sdk — the lockfile and the pin file disagree.",
  );
  process.exit(1);
}

console.log("verify-vendor-sdk: tarball matches the reviewed pin and the bun.lock integrity hash.");
