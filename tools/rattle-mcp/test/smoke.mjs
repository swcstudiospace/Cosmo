// End-to-end check: starts the stdio server and calls every tool through a real
// MCP client.
//
//   RATTLE_REPO=/path/to/rattle-checkout node test/smoke.mjs
//
// The documentation and search tools run against the real checkout. The build
// tools run against a stand-in for Bazel (test/fake-bazel.sh) that records how
// it was called, so this checks the commands, folders, timeouts and output
// handling, not the Rattle compiler itself.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';
import { goalLines, outline } from '../src/rattle-tools.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = process.env.RATTLE_REPO;
assert.ok(repo && fs.existsSync(path.join(repo, 'rattle', 'bootstrap.sh')), 'set RATTLE_REPO to a Rattle checkout');

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'rattle-mcp-'));
const workspace = path.join(tmp, 'workspace');
const callLog = path.join(tmp, 'bazel-calls.log');
fs.writeFileSync(path.join(tmp, 'outside.rt'), 'fn secret() {}\n');

const transport = new StdioClientTransport({
  command: process.execPath,
  args: [path.join(here, '..', 'src', 'stdio.mjs')],
  env: { ...process.env, RATTLE_REPO: repo, RATTLE_WORKSPACE: workspace,
    RATTLE_BAZEL: path.join(here, 'fake-bazel.sh'), FAKE_BAZEL_LOG: callLog },
});
const client = new Client({ name: 'smoke', version: '0' });
await client.connect(transport);

let passed = 0;
const ok = (name) => { passed += 1; console.log('ok -', name); };
const call = async (name, args = {}) => {
  const r = await client.callTool({ name, arguments: args });
  return { text: r.content.map((c) => c.text).join('\n'), isError: Boolean(r.isError) };
};
const lastCall = () => fs.readFileSync(callLog, 'utf8').trim().split('\n').at(-1);

try {
  // ----- pure helpers -----
  assert.deepEqual(goalLines('note\nerror: open goal\n    goal find-returns\n  goal indented less\nok'),
    ['error: open goal', '    goal find-returns']);
  const o = outline('# A\n```rattle\n#[total]\n```\n## B\ntext\n# C\n');
  assert.deepEqual(o.sections.map((s) => s.title), ['A', 'B', 'C']);
  assert.equal(o.sections[0].end, 6);
  ok('goal filter and outline skip code fences');

  // ----- the tool list -----
  const names = (await client.listTools()).tools.map((t) => t.name).sort();
  assert.deepEqual(names, ['rattle_build', 'rattle_build_unproved', 'rattle_check', 'rattle_contract', 'rattle_docs',
    'rattle_find_lemma', 'rattle_format', 'rattle_new_crate', 'rattle_new_workspace', 'rattle_run', 'rattle_search',
    'rattle_status', 'rattle_test']);
  ok('13 tools listed');

  // ----- status -----
  let r = await call('rattle_status');
  assert.match(r.text, /Rattle checkout: .*\(found\)/);
  assert.match(r.text, /fake-bazel 0\.0/);
  assert.match(r.text, /no MODULE\.bazel/);
  ok('status reports the checkout, Bazel and the missing workspace');

  // ----- documentation, against the real checkout -----
  r = await call('rattle_docs');
  assert.match(r.text, /^guide: /m);
  r = await call('rattle_docs', { topic: 'guide' });
  assert.match(r.text, /Contracts/);
  assert.match(r.text, /What is missing/);
  r = await call('rattle_docs', { topic: 'guide', heading: 'contracts' });
  assert.match(r.text, /^## Contracts/);
  assert.match(r.text, /requires \{ P \}/);
  assert.doesNotMatch(r.text, /^## Proofs/m);
  r = await call('rattle_docs', { topic: 'reference' });
  assert.doesNotMatch(r.text, /\[total\]/, 'an attribute inside a code fence is not a heading');
  r = await call('rattle_docs', { topic: 'skill', heading: 'Rust habits that fail' });
  assert.match(r.text, /println!/);
  r = await call('rattle_docs', { topic: 'guide', heading: 'no such heading' });
  assert.equal(r.isError, true);
  r = await call('rattle_docs', { topic: 'antt_primer', heading: 'a', max_chars: 500 });
  assert.match(r.text, /section cut at 500/);
  ok('docs: topics, outline, one section, a miss, a cut');

  r = await call('rattle_search', { pattern: 'never_panics', area: 'docs' });
  assert.match(r.text, /GUIDE\.md:\d+:/);
  r = await call('rattle_search', { pattern: 'zzz_no_such_thing_zzz', area: 'docs' });
  assert.equal(r.text, 'No matches.');
  r = await call('rattle_search', { pattern: 'dialect(Rust)', area: 'examples', glob: '*.rt', fixed_strings: true, max_count_per_file: 1 });
  assert.match(r.text, /first_programs\/bank\/src\/main\.rt/);
  ok('search: docs, no match, examples with a glob');

  r = await call('rattle_find_lemma', { word: 'append_assoc' });
  assert.match(r.text, /pub append_assoc/);
  r = await call('rattle_contract', { function: 'swap', crate: 'core' });
  assert.match(r.text, /fn swap/);
  r = await call('rattle_contract', { function: 'zzz_no_such_fn', crate: 'core' });
  assert.match(r.text, /no function named/);
  ok('lemma and contract lookups');

  // ----- scaffolding -----
  r = await call('rattle_new_workspace');
  assert.equal(r.isError, false);
  const module = fs.readFileSync(path.join(workspace, 'MODULE.bazel'), 'utf8');
  assert.match(module, /bazel_dep\(name = "rattle"\)/);
  assert.ok(fs.existsSync(path.resolve(workspace, /path = "([^"]+)"/.exec(module)[1], 'bootstrap.sh')), 'the override points at rattle/');
  assert.equal(fs.readFileSync(path.join(workspace, '.bazelversion'), 'utf8'), fs.readFileSync(path.join(repo, 'rattle', '.bazelversion'), 'utf8'));
  r = await call('rattle_new_workspace');
  assert.equal(r.isError, true);
  ok('new workspace, and no overwrite');

  r = await call('rattle_new_crate', { package: 'crates/sift', name: 'sift', kind: 'library', style: 'verified' });
  assert.equal(r.isError, false);
  for (const f of ['BUILD.bazel', 'src/lib.rt', 'specs/Lib.antt', 'proofs/Lib.antt', 'proofs/Invariants.antt']) {
    assert.ok(fs.existsSync(path.join(workspace, 'crates/sift', f)), f);
  }
  assert.match(fs.readFileSync(path.join(workspace, 'crates/sift/BUILD.bazel'), 'utf8'), /rattle_library\(\n {4}name = "sift"/);
  assert.match(fs.readFileSync(path.join(workspace, 'crates/sift/proofs/Lib.antt'), 'utf8'), /pub ruleset default_tactic/);
  r = await call('rattle_new_crate', { package: 'crates/port', name: 'port', kind: 'binary' });
  assert.match(fs.readFileSync(path.join(workspace, 'crates/port/src/main.rt'), 'utf8'), /^#!\[dialect\(Rust\)\]/);
  assert.ok(!fs.existsSync(path.join(workspace, 'crates/port/specs')), 'the dialect needs no specs');
  for (const bad of [
    { package: 'crates/sift', name: 'sift' },          // already there
    { package: '../escape', name: 'x' },               // leaves the workspace
    { package: '/etc/x', name: 'x' },                  // absolute
    { package: 'crates/a', name: 'std' },              // a library crate's name
    { package: 'crates/a', name: 'x; rm -rf /' },      // not a name
  ]) {
    r = await call('rattle_new_crate', bad);
    assert.equal(r.isError, true, JSON.stringify(bad));
  }
  assert.ok(!fs.existsSync(path.join(tmp, 'escape')));
  ok('new crates in both styles, and five refusals');

  // ----- builds, against the stand-in for Bazel -----
  r = await call('rattle_check', { package: 'crates/sift', name: 'sift', only: 'find' });
  assert.equal(lastCall(), `${fs.realpathSync(workspace)}|run //crates/sift:sift.dev -- --only find`);
  assert.equal(r.isError, false);
  assert.match(r.text, /not a verdict/);
  r = await call('rattle_check', { package: '//crates/broken/', name: 'broken', tests: true });
  assert.equal(lastCall(), `${fs.realpathSync(workspace)}|run //crates/broken:broken.tests.dev`);
  assert.equal(r.isError, true);
  assert.match(r.text, /2 error and goal lines:\nerror: 1 goal is open\n {4}goal find-returns-clause-miss/);
  ok('check: the command, its folder, --only, tests, and the goal lines');

  r = await call('rattle_build', { package: 'crates/sift', name: 'sift' });
  assert.equal(lastCall().split('|')[1], 'build //crates/sift:sift');
  assert.match(r.text, /Verdict: built and verified/);
  r = await call('rattle_build', { package: 'crates/broken', name: 'broken' });
  assert.equal(r.isError, true);
  assert.match(r.text, /No verdict/);
  r = await call('rattle_test', { package: 'crates/sift', name: 'sift_test' });
  assert.equal(lastCall().split('|')[1], 'test --test_output=errors //crates/sift:sift_test');
  r = await call('rattle_run', { package: 'crates/port', name: 'port', args: ['--flag', 'two words'], stdin: 'hello stdin\n' });
  assert.equal(lastCall().split('|')[1], 'run //crates/port:port -- --flag two words');
  assert.match(r.text, /hello stdin/);
  ok('build verdicts, test, and run with arguments and standard input');

  let started = Date.now();
  r = await call('rattle_build', { package: 'crates/slow', name: 'slow', timeout_seconds: 1 });
  assert.equal(r.isError, true);
  assert.match(r.text, /stopped after 1 seconds/);
  assert.ok(Date.now() - started < 10_000, 'the whole process group is stopped');
  ok('a build that hangs is stopped at its timeout');

  r = await call('rattle_build', { package: 'crates/loud', name: 'loud' });
  assert.match(r.text, /characters cut/);
  assert.match(r.text, /first line/);
  assert.match(r.text, /last line/);
  assert.ok(r.text.length < 220_000);
  ok('long output keeps its start and its end');

  r = await call('rattle_format', { files: ['crates/sift/src/lib.rt'] });
  const [cwd, formatArgs] = lastCall().split('|');
  assert.equal(cwd, fs.realpathSync(path.join(repo, 'rattle')));
  assert.equal(formatArgs, `run //tools/format/cli:rattle_format -- ${fs.realpathSync(path.join(workspace, 'crates/sift/src/lib.rt'))}`);
  fs.symlinkSync(path.join(tmp, 'outside.rt'), path.join(workspace, 'crates/sift/src/sneaky.rt'));
  for (const files of [['../outside.rt'], ['crates/sift/src/sneaky.rt'], ['crates/sift/BUILD.bazel'], ['crates/sift/src/missing.rt']]) {
    r = await call('rattle_format', { files });
    assert.equal(r.isError, true, files[0]);
  }
  ok('format: full paths from rattle/, and four refusals');

  r = await call('rattle_build_unproved', { package: 'crates/port', name: 'port' });
  assert.equal(r.isError, true);
  assert.match(r.text, /is not built yet/);
  ok('an unproved build says the compiler is missing');

  console.log(`\n${passed} checks passed`);
} finally {
  await client.close();
  fs.rmSync(tmp, { recursive: true, force: true });
}
