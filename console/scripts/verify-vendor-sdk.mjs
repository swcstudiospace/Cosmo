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

// Per-file contents manifest: every file inside the tarball is hashed
// and compared against vendor/space-sdk.contents.json, so the SDK's
// contents are reviewed text even though the tarball itself is binary.
const { execFileSync } = await import("node:child_process");
const { mkdtempSync, readdirSync, rmSync } = await import("node:fs");
const { tmpdir } = await import("node:os");
const manifest = JSON.parse(
  readFileSync(join(consoleDir, "vendor", "space-sdk.contents.json"), "utf8"),
);
const extractDir = mkdtempSync(join(tmpdir(), "space-sdk-verify-"));
try {
  // Non-regular entries are verification problems (PR #135 review
  // F-46): a symlink or device entry in the tarball is neither hashed
  // nor in the manifest, so it must fail loudly rather than extract
  // silently. The tar listing's type column is the authority.
  const listing = execFileSync("tar", ["-tvzf", tarballPath], { encoding: "utf8" });
  const memberLines = listing.split("\n").filter((line) => line.length > 0);
  const nonRegular = memberLines
    .filter((line) => line[0] !== "-" && line[0] !== "d")
    .map((line) => line.trim());
  if (nonRegular.length > 0) {
    console.error(
      "verify-vendor-sdk: the tarball contains non-regular entries, which the contents manifest cannot cover:\n" +
        nonRegular.map((l) => `  - ${l}`).join("\n"),
    );
    process.exit(1);
  }
  // Member paths are validated BEFORE anything is extracted (PR #135
  // review F-56): an absolute path or a `..` segment is rejected from
  // the listing alone, so the verifier never writes outside its temp
  // dir on an untrusted archive.
  const memberName = (line) => {
    const m = line.match(/^\S+\s+\S+\s+\d+\s+\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?\s+(.*)$/);
    return m ? m[1] : null;
  };
  const unsafe = memberLines
    .map(memberName)
    .filter(
      (name) =>
        name === null ||
        name.startsWith("/") ||
        name.split("/").includes(".."),
    );
  if (unsafe.length > 0) {
    console.error(
      "verify-vendor-sdk: the tarball contains unsafe member paths:\n" +
        unsafe.map((n) => `  - ${n}`).join("\n"),
    );
    process.exit(1);
  }
  // Extraction happens only after the path validation above; the
  // validated member set contains no absolute or parent-traversing
  // names, so a plain extract into the temp dir cannot escape it.
  execFileSync("tar", ["-xzf", tarballPath, "-C", extractDir]);
  const actualFiles = {};
  const nonRegularOnDisk = [];
  const walk = (dir, prefix) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (entry.isDirectory()) walk(join(dir, entry.name), rel);
      else if (entry.isFile()) {
        actualFiles[rel] = createHash("sha256")
          .update(readFileSync(join(dir, entry.name)))
          .digest("hex");
      } else {
        // Anything tar created that is not a regular file or directory
        // (a symlink, FIFO, socket) is a verification problem, never
        // silently skipped (PR #135 review F-57).
        nonRegularOnDisk.push(rel);
      }
    }
  };
  walk(extractDir, "");
  if (nonRegularOnDisk.length > 0) {
    console.error(
      "verify-vendor-sdk: extraction produced non-regular filesystem objects:\n" +
        nonRegularOnDisk.map((p) => `  - ${p}`).join("\n"),
    );
    process.exit(1);
  }
  const expectedFiles = manifest.files ?? {};
  const problems = [];
  for (const [path, hash] of Object.entries(expectedFiles)) {
    if (actualFiles[path] === undefined) problems.push(`missing from tarball: ${path}`);
    else if (actualFiles[path] !== hash) problems.push(`content differs: ${path}`);
  }
  for (const path of Object.keys(actualFiles)) {
    if (!(path in expectedFiles)) problems.push(`not in the reviewed manifest: ${path}`);
  }
  if (problems.length > 0) {
    console.error(
      "verify-vendor-sdk: tarball contents do not match vendor/space-sdk.contents.json:\n" +
        problems.map((p) => `  - ${p}`).join("\n") +
        "\nIf the SDK was updated deliberately, regenerate the manifest in the same change so every file's new hash is reviewed.",
    );
    process.exit(1);
  }
  console.log(
    `verify-vendor-sdk: tarball matches the reviewed pin, the bun.lock integrity hash, and all ${Object.keys(expectedFiles).length} per-file hashes in the contents manifest.`,
  );
} finally {
  rmSync(extractDir, { recursive: true, force: true });
}
