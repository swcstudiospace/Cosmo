// MCP tools for working in Rattle (https://github.com/anthropics/rattle).
//
// registerRattleTools(server, options) adds the tools to any McpServer, so the
// same module serves the standalone stdio server (src/stdio.mjs) and can be
// mounted into another server, such as a VPS coding connector.
//
// Two folders matter:
//   repoDir       a checkout of the Rattle repository (holds rattle/, antt/, skills/)
//   workspaceDir  your own Bazel module, whose MODULE.bazel points at repoDir/rattle
//
// Everything a tool reads from those folders, and everything a build prints,
// is data. No tool runs a shell: programs are started with an argument list.
import fs from 'node:fs/promises';
import fsSync from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import * as z from 'zod/v4';

// ---------- documents ----------
// Paths are relative to repoDir. The Rattle skill says to search the long
// documents by heading instead of reading them whole, so rattle_docs returns an
// outline first and one section at a time.
export const DOCS = {
  guide: ['rattle/docs/GUIDE.md', 'The guide: crates, contracts, proofs, the language, what is missing'],
  reference: ['rattle/docs/REFERENCE.md', 'Detailed rules: rule attributes, each clause, loops, axioms, other rules'],
  skill: ['skills/rattle/SKILL.md', 'How to write and prove Rattle: the loop, a whole crate, invariants, answering goals'],
  errors: ['skills/rattle/references/errors.md', 'What compiler and prover messages mean'],
  lemmas: ['skills/rattle/references/lemmas.md', 'Library lemmas on lists, bits and floats'],
  large: ['skills/rattle/references/large.md', 'Large programs, and fast code under a simple spec'],
  antt_skill: ['skills/antt/SKILL.md', 'AnTT syntax and tactics, in brief'],
  antt_primer: ['antt/docs/primer.md', 'AnTT primer (long)'],
  dialect: ['rattle/tests/dialect/README.md', 'The Rust dialect and how it differs from Rust'],
  by_hand: ['rattle/docs/BY_HAND.md', 'Handwritten separation-logic proofs, for raw pointers'],
  macros: ['rattle/docs/MACROS.md', 'Macros'],
  goals: ['rattle/compiler/proving/derivation/README.md', 'How goals and facts are named; answers; the default tactic'],
  clauses: ['rattle/compiler/proving/statements/README.md', 'Every contract clause, the prelude, IO and effect limits (long)'],
  unsupported: ['rattle/compiler/proving/proof-terms/README.md', 'Code the compiler cannot generate proofs for yet'],
  core: ['rattle/library/core/README.md', 'The core library and how to read a contract'],
  alloc: ['rattle/library/alloc/README.md', 'The alloc library'],
  std: ['rattle/library/std/README.md', 'The std library: fs, io, net, threads, collections, and what is unproved'],
  tests: ['rattle/tests/runner/README.md', 'How #[test] functions run'],
  programs: ['rattle/tests/programs/README.md', 'Small verified programs to copy from'],
  build: ['rattle/README.md', 'Building the compiler, building without proofs, layout'],
  threat_model: ['rattle/docs/THREAT_MODEL.md', 'What a verdict claims, and what is trusted'],
};

// Where rattle_search looks, relative to repoDir.
export const SEARCH_AREAS = {
  docs: ['rattle/docs', 'skills', 'rattle/README.md', 'rattle/tests/dialect/README.md', 'antt/docs'],
  library: ['rattle/library'],
  examples: ['rattle/examples', 'rattle/tests/programs', 'rattle/tests/first_programs'],
  tests: ['rattle/tests'],
  compiler: ['rattle/compiler'],
  logic: ['rattle/logic'],
  antt_lib: ['antt/lib'],
  all: ['rattle', 'antt/lib', 'antt/docs', 'skills'],
};

// Where the Rattle skill says library lemmas live.
const LEMMA_DIRS = ['antt/lib/native/src', 'antt/lib/src', 'rattle/library', 'rattle/logic/floats/src/Proofs', 'rattle/logic/sep/src/Proofs'];

const LIBRARY_CRATES = ['core', 'os', 'access', 'heap', 'global', 'alloc', 'std'];

// ---------- small helpers ----------
const text = (t) => ({ content: [{ type: 'text', text: t }] });
const fail = (t) => ({ content: [{ type: 'text', text: t }], isError: true });

const NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;
const PACKAGE = /^(?:[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_.-]+)*)?$/;

function checkName(value, what) {
  if (!NAME.test(value)) throw new Error(`${what} must be letters, digits and underscores, starting with a letter: ${JSON.stringify(value)}`);
  return value;
}

function checkPackage(value) {
  const pkg = String(value ?? '').replace(/^\/\//, '').replace(/\/+$/, '');
  if (!PACKAGE.test(pkg) || pkg.split('/').some((part) => part === '..' || part === '.')) {
    throw new Error(`package must be a folder path inside the workspace, such as "crates/sift": ${JSON.stringify(value)}`);
  }
  return pkg;
}

const label = (pkg, name) => `//${pkg}:${name}`;

// Resolves a path inside a base folder, following symlinks, and refuses one
// that leaves it.
async function resolveInside(base, p, { mustExist = true } = {}) {
  const abs = path.resolve(base, String(p));
  const within = (q) => q === base || q.startsWith(base + path.sep);
  if (!within(abs)) throw new Error(`Path is outside ${base}: ${p}`);
  try {
    const real = await fs.realpath(abs);
    if (!within(real)) throw new Error(`Path leaves ${base} through a symlink: ${p}`);
    return real;
  } catch (e) {
    if (mustExist || e.code !== 'ENOENT') throw e;
    return abs;
  }
}

// Runs a program without a shell, kills its whole process group on timeout,
// and keeps at most maxBytes of output: the first third and the last two
// thirds, since a build prints its verdict last.
export function run(cmd, args, { cwd, timeoutSec = 600, maxTimeoutSec = 3600, maxBytes = 200_000, input, env } = {}) {
  timeoutSec = Math.max(1, Math.min(Number(timeoutSec) || 600, maxTimeoutSec));
  const headMax = Math.floor(maxBytes / 3);
  const tailMax = maxBytes - headMax;
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(cmd, args, { cwd, env: env ?? process.env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] });
    } catch (e) {
      resolve({ code: -1, out: `could not start ${cmd}: ${e.message}`, timedOut: false, cut: 0 });
      return;
    }
    let head = '';
    let tail = '';
    let size = 0;
    let timedOut = false;
    const take = (chunk) => {
      const s = chunk.toString('utf8');
      size += s.length;
      if (head.length < headMax) {
        const room = headMax - head.length;
        head += s.slice(0, room);
        tail += s.slice(room);
      } else {
        tail += s;
      }
      if (tail.length > tailMax * 2) tail = tail.slice(-tailMax);
    };
    child.stdout.on('data', take);
    child.stderr.on('data', take);
    child.stdin.on('error', () => {});
    child.stdin.end(input ?? '');
    const kill = (sig) => { try { process.kill(-child.pid, sig); } catch { /* already gone */ } };
    const timer = setTimeout(() => {
      timedOut = true;
      kill('SIGTERM');
      setTimeout(() => kill('SIGKILL'), 5000).unref();
    }, timeoutSec * 1000);
    child.on('error', (e) => {
      clearTimeout(timer);
      resolve({ code: -1, out: `could not start ${cmd}: ${e.message}`, timedOut: false, cut: 0 });
    });
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      if (tail.length > tailMax) tail = tail.slice(-tailMax);
      const cut = size - head.length - tail.length;
      const out = cut > 0 ? `${head}\n\n[... ${cut} characters cut ...]\n\n${tail}` : head + tail;
      resolve({ code: code ?? signal, out, timedOut, cut, timeoutSec });
    });
  });
}

// The skill's filter for long prover output: errors, and the goals they name.
export function goalLines(output) {
  return output.split('\n').filter((line) => /^error|^ {4}goal/.test(line));
}

function report(r, what, { summary } = {}) {
  const parts = [`${what}: ${r.timedOut ? `stopped after ${r.timeoutSec} seconds` : `exit ${r.code}`}`];
  if (summary) parts.push(summary);
  parts.push(r.out.trim() || '(no output)');
  return { content: [{ type: 'text', text: parts.join('\n\n') }], isError: r.code !== 0 };
}

// Splits a Markdown document into sections by heading, skipping fenced code,
// where a line may start with '#' (as in `#[total]`).
export function outline(markdown) {
  const lines = markdown.split('\n');
  const sections = [];
  let fenced = false;
  lines.forEach((line, i) => {
    if (/^\s*(```|~~~)/.test(line)) { fenced = !fenced; return; }
    if (fenced) return;
    const m = /^(#{1,6})\s+(.*\S)\s*$/.exec(line);
    if (m) sections.push({ level: m[1].length, title: m[2], start: i });
  });
  sections.forEach((s, i) => {
    const next = sections.slice(i + 1).find((t) => t.level <= s.level);
    s.end = next ? next.start : lines.length;
  });
  return { lines, sections };
}

// ---------- templates for a new crate ----------
// From the Rattle skill's "A whole crate". The AnTT import block is the one it
// says to paste into every specs and proofs file.
const ANTT_IMPORTS = `from Prim.Native.Nat use suc, zero
from RattleGenerated.Prelude use
    Bool, Err, List, None, Ok, Option, Result, Some, [], bit_and, bit_or, bit_xor, cond, drop, eqb, false,
    inl, inr, leb, length, ltb, max, min, not, pos, refl, take, true, ℕ, ℤ, ⊤, ◌%◌, ◌&&◌, ◌*◌, ◌*ℤ◌, ◌++◌,
    ◌+◌, ◌+ℤ◌, ◌-◌, ◌-ℤ◌, ◌/◌, ◌<◌, ◌<ℤ◌, ◌>◌, ◌^◌, ◌||◌, ◌↔◌, ◌∷◌, ◌≡◌, ◌≢◌, ◌≤◌, ◌≤ℤ◌, ◌≥◌, ◌⊎◌
from Rattle.core.specs.Lemmas.Unsafe.Elements use
    at_back, at_bound, at_front, at_set, at_set_other, at_set_same, at_take, drop_next, has_some,
    swap_permutes, take_next
from native.List use
    elements, get_elem?, get_elem?-eq-get_or, get_elem?-eq-none, get_or, lengths, replicate, set
from std.List use Perm, append-nil, append_assoc, map, reverse
use std.List.Perm
from std.Path use ap, subst, sym, ◌∙◌
`;

function crateFiles({ name, kind, style }) {
  const rule = kind === 'binary' ? 'rattle_binary' : 'rattle_library';
  const root = kind === 'binary' ? 'src/main.rt' : 'src/lib.rt';
  const files = {
    'BUILD.bazel': `load("@rattle//bazel:rules.bzl", "${rule}")\n\n${rule}(\n    name = "${name}",\n    deps = ["@rattle//library/std"],\n)\n`,
  };
  if (style === 'rust_dialect') {
    // Safe by construction, with no contracts: the starting point for a port.
    files[root] = kind === 'binary'
      ? '#![dialect(Rust)]\n\nfn main() {\n    println!("hello from Rattle");\n}\n'
      : '#![dialect(Rust)]\n';
    return files;
  }
  files[root] = kind === 'binary'
    ? '#![targets("x86_64-linux")]\n\n#[unconfined]\nfn main() {\n    println!("hello from Rattle");\n}\n'
    : '#![targets("x86_64-linux")]\n';
  files['specs/Lib.antt'] = `${ANTT_IMPORTS}\n-- Definitions that contracts use. Write \`abbrev pub\`, also for recursive ones.\n`;
  files['proofs/Invariants.antt'] = `from RattleGenerated.Prelude use ThisTarget\nmod invariants ⦃this_target : ThisTarget⦄ where\n\n${ANTT_IMPORTS}\n-- One record per function with a loop: \`abbrev pub f {𝓁} : f-given {𝓁, _}\`.\n`;
  files['proofs/Lib.antt'] = `from RattleGenerated.Prelude use ThisTarget\nmod proofs ⦃this_target : ThisTarget⦄ where\n\nfrom Rattle.core.specs.Lemmas.Auto use auto\n${ANTT_IMPORTS}\npub ruleset default_tactic = (auto, append-nil, append_assoc)\n`;
  return files;
}

// ---------- the tools ----------
export function registerRattleTools(server, options = {}) {
  const repoDir = path.resolve(options.repoDir ?? process.env.RATTLE_REPO ?? '.');
  const workspaceDir = path.resolve(options.workspaceDir ?? process.env.RATTLE_WORKSPACE ?? '.');
  const bazel = options.bazel ?? process.env.RATTLE_BAZEL ?? 'bazel';
  const rg = options.rg ?? 'rg';
  const env = options.env;
  const rattleDir = path.join(repoDir, 'rattle');
  const compiler = path.join(rattleDir, 'build', 'rattle');
  const maxTimeoutSec = options.maxTimeoutSec ?? 3600;
  const exec = (cmd, args, opts = {}) => run(cmd, args, { env, maxTimeoutSec, ...opts });
  const timeoutField = z.number().int().min(1).max(maxTimeoutSec).optional()
    .describe(`Seconds before the command is stopped (default 600, most ${maxTimeoutSec}). A first build checks the logic and the library, which takes minutes.`);

  const guard = (handler) => async (input) => {
    try {
      return await handler(input);
    } catch (e) {
      return fail(e.message);
    }
  };

  server.registerTool('rattle_status', {
    title: 'Rattle toolchain status',
    description: 'Say whether the Rattle checkout, its compiler (rattle/build/rattle), Bazel and your workspace module are in place. Call this first.',
    inputSchema: {},
    annotations: { readOnlyHint: true },
  }, guard(async () => {
    const exists = (p) => fsSync.existsSync(p);
    const lines = [];
    lines.push(`Rattle checkout: ${repoDir} ${exists(path.join(rattleDir, 'bootstrap.sh')) ? '(found)' : '(NOT FOUND: set RATTLE_REPO)'}`);
    lines.push(`Compiler: ${compiler} ${exists(compiler) ? '(built)' : '(NOT BUILT: run ./bootstrap.sh in rattle/, which takes hours)'}`);
    const version = await exec(bazel, ['--version'], { cwd: repoDir, timeoutSec: 60 });
    lines.push(`Bazel: ${version.code === 0 ? version.out.trim() : `NOT FOUND as "${bazel}" (install Bazelisk as bazel)`}`);
    const wanted = path.join(rattleDir, '.bazelversion');
    if (exists(wanted)) lines.push(`Bazel version the repository pins: ${fsSync.readFileSync(wanted, 'utf8').trim()}`);
    const module = path.join(workspaceDir, 'MODULE.bazel');
    lines.push(`Workspace: ${workspaceDir} ${exists(module) ? '(MODULE.bazel found)' : '(no MODULE.bazel: call rattle_new_workspace)'}`);
    lines.push('Target: x86-64 Linux only. A crate builds with proofs through Bazel, or without them through rattle_build_unproved.');
    return text(lines.join('\n'));
  }));

  server.registerTool('rattle_docs', {
    title: 'Read Rattle documentation',
    description: 'Read the Rattle and AnTT documentation by heading. With no topic, lists the topics. With a topic and no heading, returns that document\'s outline. With a heading (any part of its title), returns that section.',
    inputSchema: {
      topic: z.enum(Object.keys(DOCS)).optional(),
      heading: z.string().optional().describe('Part of a heading\'s title, case ignored, such as "Invariants"'),
      max_chars: z.number().int().min(500).max(60000).default(12000),
    },
    annotations: { readOnlyHint: true },
  }, guard(async ({ topic, heading, max_chars }) => {
    if (!topic) {
      return text(Object.entries(DOCS).map(([key, [file, about]]) => `${key}: ${about} (${file})`).join('\n'));
    }
    const file = path.join(repoDir, DOCS[topic][0]);
    const { lines, sections } = outline(await fs.readFile(file, 'utf8'));
    if (!heading) {
      const list = sections.map((s) => `${'  '.repeat(s.level - 1)}${s.title}  (${s.end - s.start} lines)`);
      return text(`${DOCS[topic][0]}, ${lines.length} lines. Headings:\n${list.join('\n')}`);
    }
    const wanted = heading.toLowerCase();
    const hits = sections.filter((s) => s.title.toLowerCase().includes(wanted));
    if (hits.length === 0) {
      return fail(`No heading in ${topic} contains "${heading}". Headings:\n${sections.map((s) => s.title).join('\n')}`);
    }
    const exact = hits.find((s) => s.title.toLowerCase() === wanted) ?? hits[0];
    let body = lines.slice(exact.start, exact.end).join('\n');
    if (body.length > max_chars) body = `${body.slice(0, max_chars)}\n\n[section cut at ${max_chars} characters; ask for a narrower heading or raise max_chars]`;
    const others = hits.filter((s) => s !== exact).map((s) => s.title);
    return text(others.length ? `${body}\n\n[other headings that match: ${others.join('; ')}]` : body);
  }));

  server.registerTool('rattle_search', {
    title: 'Search the Rattle repository',
    description: 'Search the Rattle checkout with ripgrep (regular expressions), following links, since many files there are links. Use it to find syntax, library functions and examples to copy.',
    inputSchema: {
      pattern: z.string().min(1),
      area: z.enum(Object.keys(SEARCH_AREAS)).default('docs'),
      glob: z.string().optional().describe('Only files matching this glob, such as "*.rt" or "*.antt"'),
      context: z.number().int().min(0).max(10).default(0).describe('Lines of context around each match'),
      ignore_case: z.boolean().default(false),
      fixed_strings: z.boolean().default(false),
      max_count_per_file: z.number().int().min(1).max(200).default(10),
    },
    annotations: { readOnlyHint: true },
  }, guard(async ({ pattern, area, glob, context, ignore_case, fixed_strings, max_count_per_file }) => {
    const roots = SEARCH_AREAS[area].filter((p) => fsSync.existsSync(path.join(repoDir, p)));
    if (roots.length === 0) return fail(`Nothing to search: ${repoDir} has none of ${SEARCH_AREAS[area].join(', ')}`);
    const args = ['-L', '--line-number', '--color=never', '--max-columns=300', '-m', String(max_count_per_file)];
    if (context) args.push('-C', String(context));
    if (ignore_case) args.push('-i');
    if (fixed_strings) args.push('-F');
    if (glob) args.push('-g', glob);
    args.push('-e', pattern, '--', ...roots);
    const r = await exec(rg, args, { cwd: repoDir, timeoutSec: 120, maxBytes: 60_000 });
    if (r.code === 1) return text('No matches.');
    return report(r, 'search');
  }));

  server.registerTool('rattle_find_lemma', {
    title: 'Find a library lemma',
    description: 'Find public AnTT definitions and lemmas whose name starts with a word, in AnTT\'s libraries and Rattle\'s library specs and logic. Look for a lemma before proving one.',
    inputSchema: {
      word: z.string().regex(/^[A-Za-z0-9_?'-]+$/).describe('Start of the name, such as "append" or "get_elem"'),
    },
    annotations: { readOnlyHint: true },
  }, guard(async ({ word }) => {
    const roots = LEMMA_DIRS.filter((p) => fsSync.existsSync(path.join(repoDir, p)));
    const escaped = word.replace(/[?]/g, '\\$&');
    const args = ['-L', '--line-number', '--color=never', '--max-columns=300', '-A', '2', '-g', '*.antt',
      '-e', `^ *((abbrev|unfoldable) )?pub [^ ]*${escaped}`, '--', ...roots];
    const r = await exec(rg, args, { cwd: repoDir, timeoutSec: 120, maxBytes: 60_000 });
    if (r.code === 1) return text(`No public name starts with or contains "${word}" there. State the lemma and prove it.`);
    return report(r, 'lemmas');
  }));

  server.registerTool('rattle_contract', {
    title: 'Show a library function\'s contract',
    description: 'Show where the standard library defines a function, with the lines after it, which hold its requires and ensures clauses. Many rarer methods have no contract yet.',
    inputSchema: {
      function: z.string().regex(NAME).describe('The function\'s name, such as "swap" or "push"'),
      crate: z.enum(['core', 'alloc', 'std', 'os', 'heap', 'any']).default('any'),
      lines_after: z.number().int().min(1).max(40).default(8),
    },
    annotations: { readOnlyHint: true },
  }, guard(async ({ function: fn, crate, lines_after }) => {
    const root = crate === 'any' ? 'rattle/library' : `rattle/library/${crate}/src`;
    const args = ['-L', '--line-number', '--color=never', '--max-columns=300', '-A', String(lines_after), '-g', '*.rt',
      '-e', `fn ${fn}\\b`, '--', root];
    const r = await exec(rg, args, { cwd: repoDir, timeoutSec: 120, maxBytes: 60_000 });
    if (r.code === 1) return text(`The library has no function named ${fn} in ${root}.`);
    return report(r, 'contract');
  }));

  server.registerTool('rattle_new_workspace', {
    title: 'Start a Bazel module for Rattle crates',
    description: 'Write MODULE.bazel and .bazelrc in the workspace folder so that crates there can use Rattle\'s rules from the checkout. Refuses if MODULE.bazel is already there.',
    inputSchema: {
      module_name: z.string().regex(/^[a-z][a-z0-9_.-]*$/).default('rattle_workspace'),
    },
  }, guard(async ({ module_name }) => {
    const module = path.join(workspaceDir, 'MODULE.bazel');
    if (fsSync.existsSync(module)) return fail(`${module} already exists; nothing was written.`);
    await fs.mkdir(workspaceDir, { recursive: true });
    const rel = path.relative(workspaceDir, rattleDir) || '.';
    await fs.writeFile(module, `module(name = "${module_name}")\n\nbazel_dep(name = "rattle")\nlocal_path_override(\n    module_name = "rattle",\n    path = "${rel}",\n)\n`);
    // As the checkout's own outside module does (rattle/tests/outside): take
    // your options for Rattle's folder, if you keep any.
    const rc = path.join(workspaceDir, '.bazelrc');
    if (!fsSync.existsSync(rc)) await fs.writeFile(rc, `try-import ${path.join(rattleDir, 'user.bazelrc')}\n`);
    const version = path.join(rattleDir, '.bazelversion');
    const pinned = path.join(workspaceDir, '.bazelversion');
    if (fsSync.existsSync(version) && !fsSync.existsSync(pinned)) await fs.copyFile(version, pinned);
    return text(`Wrote ${module}, pointing at ${rel}. Add crates with rattle_new_crate.`);
  }));

  server.registerTool('rattle_new_crate', {
    title: 'Scaffold a Rattle crate',
    description: 'Create a crate folder in the workspace: BUILD.bazel and src/, plus specs/ and proofs/ with the standard AnTT imports. style "rust_dialect" starts from #![dialect(Rust)], which needs no contracts and is the usual first step of a port; "verified" starts plain Rattle. Refuses to overwrite.',
    inputSchema: {
      package: z.string().describe('Folder inside the workspace, such as "crates/sift"'),
      name: z.string().describe('The crate\'s name'),
      kind: z.enum(['binary', 'library']).default('library'),
      style: z.enum(['rust_dialect', 'verified']).default('rust_dialect'),
    },
  }, guard(async ({ package: pkgInput, name, kind, style }) => {
    const pkg = checkPackage(pkgInput);
    checkName(name, 'name');
    if (LIBRARY_CRATES.includes(name)) return fail(`A program that uses std can't have a crate named ${name}.`);
    const dir = await resolveInside(workspaceDir, pkg, { mustExist: false });
    if (fsSync.existsSync(path.join(dir, 'BUILD.bazel'))) return fail(`${pkg}/BUILD.bazel already exists; nothing was written.`);
    const files = crateFiles({ name, kind, style });
    for (const [file, body] of Object.entries(files)) {
      const target = path.join(dir, file);
      await fs.mkdir(path.dirname(target), { recursive: true });
      await fs.writeFile(target, body, { flag: 'wx' });
    }
    return text(`Created ${label(pkg, name)} (${kind}, ${style}):\n${Object.keys(files).map((f) => `  ${path.join(pkg, f)}`).join('\n')}\nNext: rattle_check, then rattle_build for the verdict.`);
  }));

  server.registerTool('rattle_check', {
    title: 'Check a crate incrementally',
    description: 'Run `bazel run //PACKAGE:NAME.dev`, which rechecks only what changed and prints each open goal, the facts it may use and the text to paste. Returns the error and goal lines first, then the output. It gives no verdict: use rattle_build for that. Set tests to check the crate\'s #[test] functions instead.',
    inputSchema: {
      package: z.string(),
      name: z.string(),
      only: z.string().regex(/^[A-Za-z0-9_:.-]+$/).optional().describe('Only functions whose name starts with this'),
      tests: z.boolean().default(false),
      timeout_seconds: timeoutField,
    },
  }, guard(async ({ package: pkgInput, name, only, tests, timeout_seconds }) => {
    const target = label(checkPackage(pkgInput), `${checkName(name, 'name')}${tests ? '.tests' : ''}.dev`);
    const args = ['run', target];
    if (only) args.push('--', '--only', only);
    const r = await exec(bazel, args, { cwd: workspaceDir, timeoutSec: timeout_seconds });
    const goals = goalLines(r.out);
    const summary = goals.length
      ? `${goals.length} error and goal lines:\n${goals.join('\n')}`
      : 'No error or goal lines. That is not a verdict: run rattle_build.';
    return report(r, `bazel ${args.join(' ')}`, { summary });
  }));

  server.registerTool('rattle_build', {
    title: 'Build and verify a crate',
    description: 'Run `bazel build //PACKAGE:NAME`. Building verifies the crate, so exit 0 is the verdict that every proof checks. A passing build prints nothing about its proofs except any axioms.',
    inputSchema: {
      package: z.string(),
      name: z.string(),
      timeout_seconds: timeoutField,
    },
  }, guard(async ({ package: pkgInput, name, timeout_seconds }) => {
    const args = ['build', label(checkPackage(pkgInput), checkName(name, 'name'))];
    const r = await exec(bazel, args, { cwd: workspaceDir, timeoutSec: timeout_seconds });
    const goals = goalLines(r.out);
    const summary = r.code === 0 ? 'Verdict: built and verified.'
      : `No verdict.${goals.length ? ` ${goals.length} error and goal lines:\n${goals.join('\n')}` : ''}`;
    return report(r, `bazel ${args.join(' ')}`, { summary });
  }));

  server.registerTool('rattle_test', {
    title: 'Run a crate\'s tests',
    description: 'Run `bazel test` on a target in the workspace, such as the test target of a crate\'s #[test] functions. The tests run unverified programs.',
    inputSchema: {
      package: z.string(),
      name: z.string().describe('The test target\'s name, such as "stack_test"'),
      timeout_seconds: timeoutField,
    },
  }, guard(async ({ package: pkgInput, name, timeout_seconds }) => {
    const args = ['test', '--test_output=errors', label(checkPackage(pkgInput), checkName(name, 'name'))];
    const r = await exec(bazel, args, { cwd: workspaceDir, timeoutSec: timeout_seconds });
    return report(r, `bazel ${args.join(' ')}`);
  }));

  server.registerTool('rattle_run', {
    title: 'Build, verify and run a program',
    description: 'Run `bazel run //PACKAGE:NAME -- ARGS`, with optional text on standard input. The program runs on this machine with this user\'s rights.',
    inputSchema: {
      package: z.string(),
      name: z.string(),
      args: z.array(z.string()).default([]),
      stdin: z.string().optional(),
      timeout_seconds: timeoutField,
    },
    annotations: { openWorldHint: true },
  }, guard(async ({ package: pkgInput, name, args: programArgs, stdin, timeout_seconds }) => {
    const args = ['run', label(checkPackage(pkgInput), checkName(name, 'name'))];
    if (programArgs.length) args.push('--', ...programArgs);
    const r = await exec(bazel, args, { cwd: workspaceDir, timeoutSec: timeout_seconds, input: stdin });
    return report(r, `bazel ${args.join(' ')}`);
  }));

  server.registerTool('rattle_build_unproved', {
    title: 'Build a program without proofs',
    description: 'Build one binary crate with `rattle build --unproved`, which skips every proof and is the fastest way to iterate. Rattle makes no guarantees for such a build, and even safe code can corrupt memory. Optionally run the result.',
    inputSchema: {
      package: z.string().describe('The crate\'s folder inside the workspace; its root is src/main.rt'),
      name: z.string(),
      run: z.boolean().default(false),
      args: z.array(z.string()).default([]),
      stdin: z.string().optional(),
      timeout_seconds: timeoutField,
    },
    annotations: { openWorldHint: true },
  }, guard(async ({ package: pkgInput, name, run: runIt, args: programArgs, stdin, timeout_seconds }) => {
    const pkg = checkPackage(pkgInput);
    checkName(name, 'name');
    if (!fsSync.existsSync(compiler)) return fail(`${compiler} is not built yet. Run ./bootstrap.sh in ${rattleDir} first.`);
    const main = await resolveInside(workspaceDir, path.join(pkg, 'src', 'main.rt'));
    // The library's compiled interfaces come from Bazel, as rattle/README.md says.
    const libs = await exec(bazel, ['build', '--output_groups=code', ...LIBRARY_CRATES.map((c) => `//library/${c}`)],
      { cwd: rattleDir, timeoutSec: timeout_seconds });
    if (libs.code !== 0) return report(libs, 'bazel build of the library');
    const outDir = path.join(workspaceDir, 'build');
    await fs.mkdir(outDir, { recursive: true });
    const output = path.join(outDir, name);
    const buildArgs = ['build', '--unproved', '--crate-name', name, '--output', output,
      '--library-crates', LIBRARY_CRATES.join(','),
      ...LIBRARY_CRATES.map((c) => `${c}=${path.join(rattleDir, 'bazel-bin', 'library', c, `${c}.rti`)}`),
      `${name}=${main},core,std`];
    const built = await exec(compiler, buildArgs, { cwd: rattleDir, timeoutSec: timeout_seconds });
    if (built.code !== 0 || !runIt) return report(built, 'rattle build --unproved', { summary: built.code === 0 ? `Built ${output}, with no proofs checked.` : undefined });
    const ran = await exec(output, programArgs, { cwd: workspaceDir, timeoutSec: timeout_seconds, input: stdin });
    return report(ran, `${path.relative(workspaceDir, output)} (unproved build)`);
  }));

  server.registerTool('rattle_format', {
    title: 'Format Rattle source',
    description: 'Format .rt files in place with the repository\'s formatter (`bazel run //tools/format/cli:rattle_format`). It lays out Rattle only, and leaves AnTT text as written.',
    inputSchema: {
      files: z.array(z.string()).min(1).max(200).describe('Files inside the workspace, such as "crates/sift/src/lib.rt"'),
      timeout_seconds: timeoutField,
    },
  }, guard(async ({ files, timeout_seconds }) => {
    const full = [];
    for (const f of files) {
      if (!/\.(rt|rs)$/.test(f)) return fail(`Only .rt and .rs files are formatted: ${f}`);
      full.push(await resolveInside(workspaceDir, f));
    }
    const r = await exec(bazel, ['run', '//tools/format/cli:rattle_format', '--', ...full], { cwd: rattleDir, timeoutSec: timeout_seconds });
    return report(r, 'rattle_format', { summary: r.code === 0 ? `Formatted ${full.length} file(s).` : undefined });
  }));
}
