import assert from 'node:assert/strict';
import test from 'node:test';
import { HostError } from '../src/host.mjs';
import { fakeHost, startConnector } from './helpers.mjs';

const READ = [
  'continuum_board',
  'continuum_graphs',
  'continuum_node',
  'continuum_receipts',
  'cosmo_report',
  'cosmo_soul',
  'cosmo_status',
  'skill_read',
  'skills_list',
];
const WORK = ['continuum_propose', 'continuum_transition', 'cosmo_gates_run'];

async function session(t, { access, answers } = {}) {
  const host = fakeHost(answers);
  const c = await startConnector(t, { host, env: access ? { COSMO_CONNECTOR_ACCESS: access } : undefined });
  const { tokens } = await c.signIn();
  const names = async () => (await c.rpc(tokens.access_token, 'tools/list')).body.result.tools.map((tool) => tool.name).sort();
  const call = async (name, args = {}) => {
    const { body } = await c.rpc(tokens.access_token, 'tools/call', { name, arguments: args });
    const result = body.result ?? { isError: true, content: [{ text: body.error.message }] };
    return { isError: Boolean(result.isError), text: result.content[0].text };
  };
  return { host, names, call };
}

test('the default is read-only', async (t) => {
  const s = await session(t);
  assert.deepEqual(await s.names(), READ);
  const refused = await s.call('continuum_transition', { node_id: 'g/n', event: 'activate' });
  assert.ok(refused.isError);
  assert.equal(s.host.calls.length, 0);
});

test('work access adds moving nodes and the test gate, and nothing that answers gates', async (t) => {
  const s = await session(t, { access: 'work' });
  const names = await s.names();
  assert.deepEqual(names, [...READ, ...WORK].sort());
  assert.ok(!names.some((n) => /gate_answer|dispatch|forge|agent|workpool|seed/.test(n)));
});

test('cosmo_report cannot be used to reach an action tool', async (t) => {
  const s = await session(t);
  for (const report of ['dispatch', 'forge_run', 'qua_gates_run', 'skill_read']) {
    assert.ok((await s.call('cosmo_report', { report })).isError, report);
  }
  assert.equal(s.host.calls.length, 0);
  assert.ok((await s.call('cosmo_report', { report: 'lead_doctor', session_id: 's' })).isError);
  assert.equal(s.host.calls.length, 0);
  await s.call('cosmo_report', { report: 'lead_receipt_check', ref: 'r-1' });
  assert.deepEqual(s.host.calls[0].body, { tool: 'lead_receipt_check', args: { ref: 'r-1' } });
});

test('a transition sends exactly the kernel operation', async (t) => {
  const s = await session(t, { access: 'work' });
  await s.call('continuum_transition', { node_id: 'g/n', event: 'gate', question: 'Which?', reason: 'ignored' });
  assert.deepEqual(s.host.calls[0].body, { op: 'gate', node_id: 'g/n', question: 'Which?' });
  const missing = await s.call('continuum_transition', { node_id: 'g/n', event: 'hold' });
  assert.match(missing.text, /hold needs reason/);
  assert.equal(s.host.calls.length, 1);
});

test('an unanswered gate cannot be walked around with repropose', async (t) => {
  const s = await session(t, {
    access: 'work',
    answers: { 'GET /harness/node': { ok: true, result: { state: 'held', gate_question: 'Ship it?' } } },
  });
  const refused = await s.call('continuum_transition', { node_id: 'g/n', event: 'repropose', note: 'again' });
  assert.match(refused.text, /unanswered gate/);
  assert.ok(s.host.calls.every((call) => call.method === 'GET'));
});

test('repropose works once no gate question is open', async (t) => {
  const s = await session(t, {
    access: 'work',
    answers: { 'GET /harness/node': { ok: true, result: { state: 'held', gate_question: null } } },
  });
  await s.call('continuum_transition', { node_id: 'g/n', event: 'repropose', note: 'smaller change' });
  assert.deepEqual(s.host.calls[1].body, { op: 'repropose', node_id: 'g/n', note: 'smaller change' });
});

test('agent-engine nodes are left to their sessions', async (t) => {
  const s = await session(t, { access: 'work' });
  assert.ok((await s.call('continuum_transition', { node_id: 'agent-1/turn', event: 'activate' })).isError);
  assert.ok((await s.call('continuum_propose', { graph_id: 'agent-1', node_name: 'n', title: 't' })).isError);
  assert.equal(s.host.calls.length, 0);
});

test('skills are filtered and read by id, without path tricks', async (t) => {
  const entries = [
    { id: 'commands/audit', name: 'audit', pack: 'commands', bytes: 10 },
    { id: 'quantum-rainforest/qr-level-01', name: 'qr-level-01', pack: 'quantum-rainforest', bytes: 20 },
  ];
  const s = await session(t, { answers: { 'GET /skills': { counts: { total: 2 }, entries } } });
  const found = JSON.parse((await s.call('skills_list', { query: 'QR-LEVEL' })).text);
  assert.deepEqual(found.skills.map((e) => e.id), ['quantum-rainforest/qr-level-01']);
  await s.call('skill_read', { id: 'commands/audit' });
  assert.equal(s.host.calls.at(-1).pathname, '/skills/commands/audit');
  assert.ok((await s.call('skill_read', { id: '../health' })).isError);
  assert.equal(s.host.calls.at(-1).pathname, '/skills/commands/audit');
});

test('the soul is served and host failures are reported, not hidden', async (t) => {
  const s = await session(t, {
    answers: { 'GET /harness/graphs': new HostError('Cosmo host 422: ledger down', 422) },
  });
  assert.match((await s.call('cosmo_soul')).text, /test soul/);
  const failed = await s.call('continuum_graphs');
  assert.ok(failed.isError);
  assert.match(failed.text, /ledger down/);
});

test('the test gate gets a long timeout', async (t) => {
  const s = await session(t, { access: 'work' });
  await s.call('cosmo_gates_run');
  assert.equal(s.host.calls[0].body.tool, 'qua_gates_run');
  assert.ok(s.host.calls[0].timeout > 900_000);
});

test('only one test gate runs at a time', async (t) => {
  let release;
  const host = fakeHost();
  host.post = () => new Promise((resolve) => (release = () => resolve({ ok: true })));
  const c = await startConnector(t, { host, env: { COSMO_CONNECTOR_ACCESS: 'work' } });
  const { tokens } = await c.signIn();
  const run = () => c.rpc(tokens.access_token, 'tools/call', { name: 'cosmo_gates_run', arguments: {} });
  const first = run();
  while (!release) await new Promise((resolve) => setTimeout(resolve, 10));
  const second = (await run()).body.result;
  assert.ok(second.isError);
  assert.match(second.content[0].text, /already running/);
  release();
  assert.ok(!(await first).body.result.isError);
});

test('the receipts limit applies to a correlation too', async (t) => {
  const rows = [{ receipt_id: 'c' }, { receipt_id: 'b' }, { receipt_id: 'a' }];
  const s = await session(t, { answers: { 'GET /harness/receipts': { ok: true, result: rows } } });
  const got = JSON.parse((await s.call('continuum_receipts', { correlation: 'g/n', limit: 2 })).text);
  assert.deepEqual(got.result, rows.slice(0, 2));
});

test('tools that change things say so', async (t) => {
  const c = await startConnector(t, { env: { COSMO_CONNECTOR_ACCESS: 'work' } });
  const { tokens } = await c.signIn();
  const { tools } = (await c.rpc(tokens.access_token, 'tools/list')).body.result;
  const hints = Object.fromEntries(tools.map((tool) => [tool.name, tool.annotations]));
  assert.equal(hints.continuum_transition.destructiveHint, true);
  assert.equal(hints.cosmo_gates_run.destructiveHint, true);
  assert.equal(hints.continuum_node.readOnlyHint, true);
});

test('landing needs a successful receipt recorded for that node', async (t) => {
  const rows = [
    { receipt_id: 'good', tool: 'qua_secret_scan', outcome: 'ok' },
    { receipt_id: 'book', tool: 'continuum.activate', outcome: 'ok' },
    { receipt_id: 'bad', tool: 'qua_gates_run', outcome: 'error' },
  ];
  const s = await session(t, { access: 'work', answers: { 'GET /harness/receipts': { ok: true, result: rows } } });
  const land = (evidence_ref) => s.call('continuum_transition', { node_id: 'g/n', event: 'land', evidence_ref });
  for (const ref of ['book', 'bad', 'someone-elses']) assert.ok((await land(ref)).isError, ref);
  assert.ok(s.host.calls.every((call) => call.method === 'GET'));
  assert.ok(!(await land('good')).isError);
  assert.deepEqual(s.host.calls.at(-1).body, { op: 'land', node_id: 'g/n', evidence_ref: 'good' });
  assert.deepEqual(s.host.calls[0].query, { correlation: 'g/n' });
});

// A host that writes an "ok" receipt for every gate run, pass or fail.
async function gateHost(t, passes) {
  const rows = [];
  const host = fakeHost();
  const get = host.get;
  host.get = async (pathname, options) =>
    pathname === '/harness/receipts' ? { ok: true, result: [...rows] } : get(pathname, options);
  const post = host.post;
  host.post = async (pathname, body, options) => {
    await post(pathname, body, options);
    if (body.tool !== 'qua_gates_run') return { ok: true, result: {} };
    rows.unshift({ receipt_id: `run-${rows.length + 1}`, tool: 'qua_gates_run', outcome: 'ok' });
    return { ok: true, result: { ok: passes.shift() } };
  };
  const c = await startConnector(t, { host, env: { COSMO_CONNECTOR_ACCESS: 'work' } });
  const { tokens } = await c.signIn();
  const call = async (name, args) =>
    (await c.rpc(tokens.access_token, 'tools/call', { name, arguments: args })).body.result;
  return { host, call };
}

test('a failed gate run cannot land its node; a passing one can', async (t) => {
  const s = await gateHost(t, [false, true]);
  const land = (evidence_ref) => s.call('continuum_transition', { node_id: 'g/n', event: 'land', evidence_ref });

  const failed = JSON.parse((await s.call('cosmo_gates_run', { node_id: 'g/n' })).content[0].text);
  assert.equal(failed.evidence_ref, undefined);
  assert.ok((await land('run-1')).isError);

  const passed = JSON.parse((await s.call('cosmo_gates_run', { node_id: 'g/n' })).content[0].text);
  assert.equal(passed.evidence_ref, 'run-2');
  assert.ok((await land('run-1')).isError, 'the failed run stays unusable');
  assert.ok(!(await land('run-2')).isError);
  assert.deepEqual(s.host.calls.at(-1).body, { op: 'land', node_id: 'g/n', evidence_ref: 'run-2' });
  assert.deepEqual(s.host.calls[0].body, { tool: 'qua_gates_run', args: { correlation: 'g/n' } });
});
