// Verifies the vendored @hatch/space-sdk tarball against the reviewed
// pins (PR #135 review F-20/F-46/F-56/F-57/F-94).
//
// The tarball is a binary build artifact of the platform SDK: its bytes
// cannot be reviewed in a diff, yet bun install and the builds execute
// its code. Two reviewed-text pins anchor it: vendor/space-sdk.sha512
// (the whole-archive hash) and vendor/space-sdk.contents.json (a
// sha256 for every file inside). This check fails unless the tarball,
// both pins and the bun.lock integrity hash all agree — so replacing
// the tarball requires a visible, reviewable change to the pins in
// the same PR.
//
// What this check does NOT prove (PR #135 review F-3): that the
// tarball is the platform-issued build. Every pin here lives in the
// same PR as the tarball, so a PR that swaps the tarball can
// regenerate them all. That binding comes from outside the PR:
// scripts/verify-sdk-anchor.mjs compares the tarball against the pin
// recorded on the base branch — run by console-ci.yml before install
// and by the base-controlled console-sdk-anchor.yml at the gate —
// and the deploy step compares it against the platform-issued copy
// (console/README.md, vendor/PROVENANCE.md).
//
// The archive is parsed IN-PROCESS (gunzip + ustar headers) and never
// extracted: no external tool touches it, nothing is written to disk,
// and the member list and the hashed contents come from the same byte
// stream, so they cannot desynchronize (a member name containing a
// newline is just bytes in a header field here, not a forged listing
// line). Non-regular members (symlinks, devices, fifos) and unsafe
// member paths (absolute, `..` segments) are verification failures.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync } from "node:zlib";

const consoleDir = join(dirname(fileURLToPath(import.meta.url)), "..");
const tarballPath = join(consoleDir, "vendor", "space-sdk.tgz");
const pinPath = join(consoleDir, "vendor", "space-sdk.sha512");

function fail(message) {
  console.error(`verify-vendor-sdk: ${message}`);
  process.exit(1);
}

const expected = readFileSync(pinPath, "utf8").trim();
if (!/^[A-Za-z0-9+/]+={0,2}$/.test(expected) || expected.length < 80) {
  fail(`${pinPath} does not contain a base64 sha512 pin.`);
}

const tarballBytes = readFileSync(tarballPath);
const actual = createHash("sha512").update(tarballBytes).digest("base64");
if (actual !== expected) {
  fail(
    "vendor/space-sdk.tgz does not match the reviewed pin in vendor/space-sdk.sha512.\n" +
      `  expected (pin): ${expected}\n  actual (file):  ${actual}\n` +
      "If the SDK was updated deliberately, update the pin file in the same change so the new hash is reviewed.",
  );
}

const lock = readFileSync(join(consoleDir, "bun.lock"), "utf8");
if (!lock.includes(`sha512-${expected}`)) {
  fail(
    "bun.lock does not carry the pinned sha512 for @hatch/space-sdk — the lockfile and the pin file disagree.",
  );
}

// — Minimal ustar reader ————————————————————————————————————————————
function readField(buf, start, length) {
  const slice = buf.subarray(start, start + length);
  const end = slice.indexOf(0);
  return slice.subarray(0, end === -1 ? length : end).toString("utf8");
}

function readSize(buf, start) {
  // Octal size field; the base-256 high-bit form is rejected (fail
  // closed) rather than misread.
  if (buf[start] & 0x80) throw new Error("base-256 size field not supported");
  const text = readField(buf, start, 12).trim();
  return text === "" ? 0 : parseInt(text, 8);
}

function parseTar(buf) {
  const members = [];
  let offset = 0;
  let longName = null;
  let paxPath = null;
  while (offset + 512 <= buf.length) {
    const header = buf.subarray(offset, offset + 512);
    if (header.every((b) => b === 0)) break; // end-of-archive blocks
    let name = readField(buf, offset, 100);
    const prefix = readField(buf, offset + 345, 155);
    if (prefix) name = `${prefix}/${name}`;
    if (longName !== null) {
      name = longName;
      longName = null;
    }
    if (paxPath !== null) {
      name = paxPath;
      paxPath = null;
    }
    const size = readSize(buf, offset + 124);
    const type = String.fromCharCode(buf[offset + 156]);
    const dataStart = offset + 512;
    const data = buf.subarray(dataStart, dataStart + size);
    if (type === "L") {
      longName = data.toString("utf8").replace(/\0.*$/s, "");
    } else if (type === "x" || type === "g") {
      // pax extended header: records of "LEN KEY=VALUE\n"; only the
      // path override matters for member identity.
      const text = data.toString("utf8");
      const m = text.match(/\d+ path=([^\n]*)/);
      if (type === "x" && m) paxPath = m[1];
    } else {
      members.push({ name, type, data });
    }
    offset = dataStart + Math.ceil(size / 512) * 512;
  }
  return members;
}

let members;
try {
  members = parseTar(gunzipSync(tarballBytes));
} catch (err) {
  fail(`could not parse vendor/space-sdk.tgz as a gzipped tar: ${err.message}`);
}

const problems = [];
const actualFiles = {};
for (const member of members) {
  if (member.type === "5") continue; // directory
  if (member.type !== "0" && member.type !== "\0") {
    problems.push(`non-regular member (type '${member.type}'): ${JSON.stringify(member.name)}`);
    continue;
  }
  if (
    member.name.startsWith("/") ||
    member.name.split("/").includes("..") ||
    member.name.includes("\\")
  ) {
    problems.push(`unsafe member path: ${JSON.stringify(member.name)}`);
    continue;
  }
  actualFiles[member.name] = createHash("sha256").update(member.data).digest("hex");
}
if (problems.length > 0) {
  fail(`tarball members are not covered by the reviewed manifest:\n${problems.map((p) => `  - ${p}`).join("\n")}`);
}

const manifest = JSON.parse(
  readFileSync(join(consoleDir, "vendor", "space-sdk.contents.json"), "utf8"),
);
const expectedFiles = manifest.files ?? {};
const mismatches = [];
for (const [path, hash] of Object.entries(expectedFiles)) {
  if (actualFiles[path] === undefined) mismatches.push(`missing from tarball: ${path}`);
  else if (actualFiles[path] !== hash) mismatches.push(`content differs: ${path}`);
}
for (const path of Object.keys(actualFiles)) {
  if (!(path in expectedFiles)) mismatches.push(`not in the reviewed manifest: ${path}`);
}
if (mismatches.length > 0) {
  fail(
    "tarball contents do not match vendor/space-sdk.contents.json:\n" +
      mismatches.map((p) => `  - ${p}`).join("\n") +
      "\nIf the SDK was updated deliberately, regenerate the manifest in the same change so every file's new hash is reviewed.",
  );
}

console.log(
  `verify-vendor-sdk: tarball matches the reviewed pin, the bun.lock integrity hash, and all ${Object.keys(expectedFiles).length} per-file hashes in the contents manifest.`,
);
