#!/usr/bin/env bun
// — Vendored pinned command registries (Wave 75) ————————————————————————————
// The extraction/vendor mechanism for the console's command registries.
//
// Each project in registries/pins.json publishes (or exposes) a registry of
// record. This script extracts a machine-readable commands.manifest.json
// from that registry AT THE PINNED COMMIT and writes it, with full
// provenance, to registries/<key>/commands.manifest.json, plus a combined
// registries/index.json that the server bundles and the palette renders.
//
// A vendored manifest is a copy at the pin. It is NEVER a claim about the
// live deployed version, and the palette labels it that way.
//
// Methods (per pins.json):
//   git-frontmatter-dir — .md files with YAML frontmatter in a directory of
//                         a local git clone, read at the pin via git show.
//   vps-git-show-json   — a JSON registry file read at the pin via
//                         `git show <pin>:<path>` over the VPS SSH wrapper.
//   connector-list-tools— a connector helper's list-tools, read live; the
//                         pin is the source repo HEAD recorded in pins.json
//                         (the script also reports the live HEAD it observes
//                         so drift is visible, never hidden).
//   gh-tree             — files listed and read at the pin via the GitHub
//                         API (gh), for the Code Actions .github repo.
//
// Failure discipline: an extractor that fails writes NOTHING for its
// project (a previous vendored manifest is left untouched) and the run
// exits non-zero listing the failures. Entries are never fabricated: a
// project whose registry cannot be extracted gets no manifest from a
// failed run — a recorded gap (status "gap", written only when pins.json
// declares expectGap with a reason) is the honest alternative.
//
// Run from console/:  bun run vendor-registries

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const consoleDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const registriesDir = path.join(consoleDir, "registries");
const vpsSsh = path.join(homedir(), "workspace/vps-ssh/vps-ssh.sh");
const extractedAt = new Date().toISOString();

const expand = (p) => (p.startsWith("~/") ? path.join(homedir(), p.slice(2)) : p);

function run(cmd, args, opts = {}) {
  return execFileSync(cmd, args, {
    encoding: "utf8",
    maxBuffer: 128 * 1024 * 1024,
    ...opts,
  });
}

function parseFrontmatter(text) {
  const m = text.match(/^---\r?\n([\s\S]*?)\r?\n---/);
  if (!m) return {};
  const out = {};
  for (const line of m[1].split(/\r?\n/)) {
    const kv = line.match(/^([A-Za-z0-9_-]+):\s*(.*)$/);
    if (kv) out[kv[1]] = kv[2].trim().replace(/^["']|["']$/g, "");
  }
  return out;
}

function extractGitFrontmatterDir(pin) {
  const clone = path.resolve(consoleDir, expand(pin.clone));
  const names = run("git", [
    "-C",
    clone,
    "ls-tree",
    "-r",
    "--name-only",
    pin.pinnedCommit,
    "--",
    pin.registryPath,
  ])
    .split("\n")
    .map((s) => s.trim())
    .filter((s) => s.endsWith(".md"))
    .sort();
  const entries = [];
  for (const file of names) {
    const text = run("git", ["-C", clone, "show", `${pin.pinnedCommit}:${file}`]);
    const fm = parseFrontmatter(text);
    if (!fm.name) throw new Error(`${file}: no frontmatter name at ${pin.pinnedCommit}`);
    entries.push({
      name: fm.name,
      ...(fm.description ? { description: fm.description } : {}),
    });
  }
  let observedHead = null;
  try {
    observedHead = run("git", ["-C", clone, "rev-parse", "HEAD"]).trim();
  } catch {
    observedHead = null;
  }
  return { entries, observedHead };
}

// The VPS SSH wrapper executes its single string argument in a remote
// shell, so every pins.json value interpolated into it is validated first:
// pinnedCommit must be a 40-hex hash and paths must match a strict
// allowlist (no whitespace or shell metacharacters, no leading "-").
function assertRemotePin(pin, { commit = false, registry = false } = {}) {
  if (commit && !/^[0-9a-f]{40}$/i.test(pin.pinnedCommit ?? "")) {
    throw new Error(`pinnedCommit for ${pin.key} is not a 40-hex commit hash: ${pin.pinnedCommit}`);
  }
  const pathOk = (v) =>
    typeof v === "string" &&
    /^[A-Za-z0-9_./~:-]+$/.test(v) &&
    !v.startsWith("-") &&
    !v.includes("..");
  if (!pathOk(pin.vpsPath)) {
    throw new Error(`vpsPath for ${pin.key} is not a safe remote path: ${pin.vpsPath}`);
  }
  if (registry && !pathOk(pin.registryPath)) {
    throw new Error(`registryPath for ${pin.key} is not a safe remote path: ${pin.registryPath}`);
  }
}

function extractVpsGitShowJson(pin) {
  assertRemotePin(pin, { commit: true, registry: true });
  const remote = `git -C ${pin.vpsPath} show ${pin.pinnedCommit}:${pin.registryPath}`;
  const raw = run(vpsSsh, [remote]);
  const data = JSON.parse(raw);
  if (!Array.isArray(data.tools)) throw new Error("registry JSON has no tools array");
  const entries = data.tools.map((t) => ({
    name: t.name,
    meta: [t.kind, t.suite_entry].filter(Boolean).join(" · "),
  }));
  return { entries, observedHead: pin.pinnedCommit };
}

function extractConnectorListTools(pin) {
  assertRemotePin(pin);
  const helper = expand(pin.helper);
  const raw = run("python3", [helper, "list-tools"]);
  const data = JSON.parse(raw);
  if (!Array.isArray(data.tools)) throw new Error("helper list-tools returned no tools array");
  const entries = data.tools.map((t) =>
    typeof t === "string"
      ? { name: t }
      : { name: t.name, ...(t.description ? { description: t.description } : {}) },
  );
  let observedHead = null;
  try {
    observedHead = run(vpsSsh, [`git -C ${pin.vpsPath} rev-parse HEAD`]).trim();
  } catch {
    observedHead = null;
  }
  return { entries, observedHead };
}

function extractGhTree(pin) {
  const repo = pin.sourceRepo;
  const treeRaw = run("gh", [
    "api",
    `repos/${repo}/git/trees/${pin.pinnedCommit}?recursive=1`,
  ]);
  const tree = JSON.parse(treeRaw).tree.map((t) => t.path);
  const workflows = tree
    .filter((p) => /^\.github\/workflows\/[^/]+\.ya?ml$/.test(p))
    .sort();
  const actions = tree.filter((p) => /^actions\/[^/]+\/action\.ya?ml$/.test(p)).sort();
  const readAtPin = (p) =>
    run("gh", ["api", `repos/${repo}/contents/${p}?ref=${pin.pinnedCommit}`, "--jq", ".content"])
      .replace(/\s+/g, "");
  const decode = (b64) => Buffer.from(b64, "base64").toString("utf8");
  const topLevel = (text, key) => {
    const lines = text.split(/\r?\n/);
    const idx = lines.findIndex((l) => new RegExp(`^${key}:\\s*(.*)$`).test(l));
    if (idx === -1) return null;
    const rest = lines[idx].match(new RegExp(`^${key}:\\s*(.*)$`))[1].trim();
    // YAML block scalar (>, >-, |, |-, optional chomping/indent indicator):
    // the value is the following indented lines, never the indicator itself.
    if (/^([>|])[+-]?\d*$/.test(rest) || /^([>|])\d*[+-]?$/.test(rest)) {
      const folded = rest.startsWith(">");
      const block = [];
      let indent = null;
      for (let i = idx + 1; i < lines.length; i++) {
        const line = lines[i];
        if (line.trim() === "") {
          block.push("");
          continue;
        }
        const m = line.match(/^(\s+)/);
        if (!m) break;
        if (indent === null) indent = m[1].length;
        if (m[1].length < indent) break;
        block.push(line.slice(indent));
      }
      const value = (folded ? block.join(" ") : block.join("\n")).replace(/\s+/g, " ").trim();
      return value || null;
    }
    return rest.replace(/^["']|["']$/g, "") || null;
  };
  const entries = [];
  for (const p of workflows) {
    const text = decode(readAtPin(p));
    const name = topLevel(text, "name") ?? path.basename(p).replace(/\.ya?ml$/, "");
    const reusable = /^\s+workflow_call:/m.test(text);
    entries.push({
      name,
      meta: reusable ? `reusable workflow · ${path.basename(p)}` : `workflow · ${path.basename(p)}`,
    });
  }
  for (const p of actions) {
    const text = decode(readAtPin(p));
    const name = topLevel(text, "name") ?? path.basename(path.dirname(p));
    const description = topLevel(text, "description");
    entries.push({
      name,
      ...(description ? { description } : {}),
      meta: `composite action · ${path.basename(path.dirname(p))}`,
    });
  }
  entries.sort((a, b) => a.name.localeCompare(b.name));
  return { entries, observedHead: pin.pinnedCommit };
}

const EXTRACTORS = {
  "git-frontmatter-dir": extractGitFrontmatterDir,
  "vps-git-show-json": extractVpsGitShowJson,
  "connector-list-tools": extractConnectorListTools,
  "gh-tree": extractGhTree,
};

const pinsDoc = JSON.parse(readFileSync(path.join(registriesDir, "pins.json"), "utf8"));
const failures = [];
const indexRows = [];

for (const pin of pinsDoc.projects) {
  const dir = path.join(registriesDir, pin.key);
  const manifestPath = path.join(dir, "commands.manifest.json");
  try {
    const extractor = EXTRACTORS[pin.method];
    if (!extractor) throw new Error(`unknown method ${pin.method}`);
    const { entries, observedHead } = extractor(pin);
    if (entries.length === 0) throw new Error("extractor returned zero entries");
    const manifest = {
      schema: "omega-prime-console/commands.manifest/v1",
      project: pin.key,
      title: pin.title,
      sourceRepo: pin.sourceRepo,
      pinnedCommit: pin.pinnedCommit,
      registryPath: pin.registryPath,
      status: "extracted",
      extractedAt,
      extraction: {
        method: pin.method,
        detail: pin.methodDetail,
        extractedBy: "console/scripts/vendor-registries.mjs",
        ...(observedHead ? { observedHead } : {}),
        ...(observedHead && observedHead !== pin.pinnedCommit
          ? {
              driftNote: `The source's live HEAD at extraction was ${observedHead}, which differs from the pin ${pin.pinnedCommit}. The entries above were read AT THE PIN where the method is content-addressed, or from the live surface recorded against the pin where it is not — see the method detail.`,
            }
          : {}),
      },
      entryCount: entries.length,
      entries,
    };
    mkdirSync(dir, { recursive: true });
    writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
    indexRows.push({
      project: pin.key,
      title: pin.title,
      sourceRepo: pin.sourceRepo,
      pinnedCommit: pin.pinnedCommit,
      status: "extracted",
      entryCount: entries.length,
      extractedAt,
      manifest: `registries/${pin.key}/commands.manifest.json`,
    });
    console.log(`ok ${pin.key}: ${entries.length} entries @ ${pin.pinnedCommit.slice(0, 12)}`);
  } catch (err) {
    failures.push({ project: pin.key, error: String(err && err.message ? err.message : err) });
    console.error(`FAIL ${pin.key}: ${failures[failures.length - 1].error}`);
    if (pin.expectGap) {
      const manifest = {
        schema: "omega-prime-console/commands.manifest/v1",
        project: pin.key,
        title: pin.title,
        sourceRepo: pin.sourceRepo,
        pinnedCommit: pin.pinnedCommit,
        registryPath: pin.registryPath,
        status: "gap",
        extractedAt,
        extraction: { method: pin.method, detail: pin.methodDetail, extractedBy: "console/scripts/vendor-registries.mjs" },
        entryCount: 0,
        entries: [],
        gapReason: pin.expectGap,
      };
      mkdirSync(dir, { recursive: true });
      writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
      indexRows.push({
        project: pin.key,
        title: pin.title,
        sourceRepo: pin.sourceRepo,
        pinnedCommit: pin.pinnedCommit,
        status: "gap",
        entryCount: 0,
        extractedAt,
        manifest: `registries/${pin.key}/commands.manifest.json`,
        note: pin.expectGap,
      });
    } else if (existsSync(manifestPath)) {
      const prev = JSON.parse(readFileSync(manifestPath, "utf8"));
      indexRows.push({
        project: prev.project,
        title: prev.title,
        sourceRepo: prev.sourceRepo,
        pinnedCommit: prev.pinnedCommit,
        status: prev.status,
        entryCount: prev.entryCount,
        extractedAt: prev.extractedAt,
        manifest: `registries/${pin.key}/commands.manifest.json`,
        note: "Previous vendored manifest kept — this run's extraction failed; see the run output.",
      });
    } else {
      // No previous manifest and no declared gap: record an explicit gap
      // (manifest + index row) so the project is never silently dropped
      // from the index this run writes.
      const reason = `Extraction failed and no previous vendored manifest exists: ${failures[failures.length - 1].error}`;
      const manifest = {
        schema: "omega-prime-console/commands.manifest/v1",
        project: pin.key,
        title: pin.title,
        sourceRepo: pin.sourceRepo,
        pinnedCommit: pin.pinnedCommit,
        registryPath: pin.registryPath,
        status: "gap",
        extractedAt,
        extraction: { method: pin.method, detail: pin.methodDetail, extractedBy: "console/scripts/vendor-registries.mjs" },
        entryCount: 0,
        entries: [],
        gapReason: reason,
      };
      mkdirSync(dir, { recursive: true });
      writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
      indexRows.push({
        project: pin.key,
        title: pin.title,
        sourceRepo: pin.sourceRepo,
        pinnedCommit: pin.pinnedCommit,
        status: "gap",
        entryCount: 0,
        extractedAt,
        manifest: `registries/${pin.key}/commands.manifest.json`,
        note: reason,
      });
    }
  }
}

const index = {
  schema: "omega-prime-console/vendored-registries/v1",
  generatedAt: extractedAt,
  generatedBy: "console/scripts/vendor-registries.mjs",
  note: "Vendored pins: each registry below is a copy of that project's registry of record at the pinned commit, vendored into this repo. A pin is NOT the live deployed version — it is the version this console build ships with, and the palette labels it as such.",
  registries: indexRows,
};
writeFileSync(path.join(registriesDir, "index.json"), JSON.stringify(index, null, 2) + "\n");
console.log(`index: ${indexRows.length} registries written`);

if (failures.length > 0) {
  console.error(`\n${failures.length} extraction failure(s):`);
  for (const f of failures) console.error(` - ${f.project}: ${f.error}`);
  process.exit(1);
}
