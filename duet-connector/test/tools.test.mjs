import assert from 'node:assert/strict';
import test from 'node:test';
import { HostError } from '../src/host.mjs';
import { fakeHost, startConnector } from './helpers.mjs';

const QUEUE = ['work_claim', 'work_complete', 'work_list', 'work_report'];
const READ = ['cosmo_read', 'cosmo_soul', 'cosmo_status', 'cosmo_tools', 'skill_read', 'skills_list', ...QUEUE].sort();
const WORK = ['cosmo_act', 'cosmo_approved_act'];
const GRANTED = ['qua_gates_run', 'skill_read', 'lead_brief', 'qua_receipt_approve', 'brand_new_tool'];

async function session(t, { access, answers = {}, host } = {}) {
  const fake = host ?? fakeHost({ 'GET /connector/tools': { tools: GRANTED }, ...answers });
  const c = await startConnector(t, { host: fake, env: access ? { COSMO_CONNECTOR_ACCESS: access } : undefined });
  const { tokens } = await c.signIn();
  const list = async () => (await c.rpc(tokens.access_token, 'tools/list')).body.result.tools;
  const names = async () => (await list()).map((tool) => tool.name).sort();
  const call = async (name, args = {}) => {
    const { body } = await c.rpc(tokens.access_token, 'tools/call', { name, arguments: args });
    const result = body.result ?? { isError: true, content: [{ text: body.error.message }] };
    return { isError: Boolean(result.isError), text: result.content[0].text };
  };
  const json = async (name, args) => JSON.parse((await call(name, args)).text);
  return { host: fake, list, names, call, json };
}

const posts = (s) => s.host.calls.filter((call) => call.method === 'POST');

test('the default offers no tool that changes the host', async (t) => {
  const s = await session(t);
  assert.deepEqual(await s.names(), READ);
  assert.ok((await s.call('cosmo_act', { tool: 'qua_gates_run' })).isError);
  assert.equal(posts(s).length, 0);
});

test('work access adds acting and approved acting, and marks them as changing things', async (t) => {
  const s = await session(t, { access: 'work' });
  assert.deepEqual(await s.names(), [...READ, ...WORK].sort());
  const hints = Object.fromEntries((await s.list()).map((tool) => [tool.name, tool.annotations]));
  assert.equal(hints.cosmo_act.destructiveHint, true);
  assert.equal(hints.cosmo_approved_act.destructiveHint, true);
  assert.equal(hints.cosmo_read.readOnlyHint, true);
});

test('each kind of host tool goes through its own door', async (t) => {
  const s = await session(t, { access: 'work' });
  for (const tool of ['qua_gates_run', 'qua_receipt_approve', 'brand_new_tool', 'dispatch']) {
    assert.ok((await s.call('cosmo_read', { tool })).isError, `${tool} is not a read`);
  }
  assert.ok((await s.call('cosmo_act', { tool: 'qua_receipt_approve' })).isError);
  assert.ok((await s.call('cosmo_approved_act', { tool: 'qua_gates_run', owner_said: 'yes' })).isError);
  assert.equal(posts(s).length, 0);
});

test('a call goes to the connector surface and nowhere else', async (t) => {
  const s = await session(t, {
    answers: { 'POST /connector/tools/run': { tool: 'lead_brief', ok: true, result: { a: 1 }, xml: '<event/>' } },
  });
  const answer = await s.json('cosmo_read', { tool: 'lead_brief', args: { deadline_ms: 5 } });
  assert.deepEqual(answer, { tool: 'lead_brief', ok: true, result: { a: 1 } });
  assert.deepEqual(posts(s), [
    { method: 'POST', pathname: '/connector/tools/run', body: { tool: 'lead_brief', args: { deadline_ms: 5 } }, timeout: undefined },
  ]);
});

test('approval cannot be slipped into the arguments', async (t) => {
  const s = await session(t, { access: 'work' });
  for (const [door, tool] of [['cosmo_read', 'lead_brief'], ['cosmo_act', 'brand_new_tool']]) {
    const refused = await s.call(door, { tool, args: { approved: true } });
    assert.match(refused.text, /approved is not an argument/);
  }
  assert.equal(posts(s).length, 0);
});

test('an approved call needs the owner words and only then carries the approval', async (t) => {
  const s = await session(t, { access: 'work' });
  assert.ok((await s.call('cosmo_approved_act', { tool: 'qua_receipt_approve', args: {} })).isError);
  assert.equal(posts(s).length, 0);
  await s.call('cosmo_approved_act', { tool: 'qua_receipt_approve', args: { receipt_id: 'r' }, owner_said: 'yes approve r' });
  assert.deepEqual(posts(s)[0].body, { tool: 'qua_receipt_approve', args: { receipt_id: 'r', approved: true } });
});

test('what the host does not grant stays refused by the host, and the refusal is shown', async (t) => {
  const s = await session(t, {
    answers: { 'POST /connector/tools/run': new HostError('Cosmo host 403: not in the connector allowlist', 403) },
  });
  const refused = await s.call('cosmo_read', { tool: 'ult_status' });
  assert.ok(refused.isError);
  assert.match(refused.text, /allowlist/);
});

test('the granted tools are listed with their kind, and unknown ones count as changing', async (t) => {
  const s = await session(t);
  const listed = await s.json('cosmo_tools');
  assert.deepEqual(listed.map((e) => [e.tool, e.kind]), [
    ['qua_gates_run', 'act'],
    ['skill_read', 'read'],
    ['lead_brief', 'read'],
    ['qua_receipt_approve', 'approval'],
    ['brand_new_tool', 'act'],
  ]);
});

test('skills come from the manifest and are read by the host', async (t) => {
  const s = await session(t);
  const found = await s.json('skills_list', { query: 'QR-LEVEL' });
  assert.deepEqual(found.skills.map((e) => e.id), ['quantum-rainforest/qr-level-01']);
  await s.call('skill_read', { id: 'commands/audit' });
  assert.deepEqual(posts(s)[0].body, { tool: 'skill_read', args: { id: 'commands/audit' } });
});

test('the soul is served, and status reports a host that is down', async (t) => {
  const s = await session(t, {
    answers: { 'GET /health': new HostError('the Cosmo host is not reachable'), 'GET /connector/tools': { tools: ['skill_read'] } },
  });
  assert.match((await s.call('cosmo_soul')).text, /test soul/);
  const status = await s.json('cosmo_status');
  assert.match(status.host.error, /not reachable/);
  assert.equal(status.host_tools, 1);
});

test('only one test gate runs at a time, with a long timeout', async (t) => {
  let release;
  const timeouts = [];
  const host = fakeHost();
  host.post = (_path, _body, options) => {
    timeouts.push(options.timeout);
    return new Promise((resolve) => (release = () => resolve({ ok: true })));
  };
  const s = await session(t, { access: 'work', host });
  const first = s.call('cosmo_act', { tool: 'qua_gates_run' });
  while (!release) await new Promise((resolve) => setTimeout(resolve, 10));
  assert.match((await s.call('cosmo_act', { tool: 'qua_gates_run' })).text, /already running/);
  release();
  assert.ok(!(await first).isError);
  assert.ok(timeouts[0] > 900_000);
});

test('claiming an empty queue says so', async (t) => {
  const s = await session(t);
  assert.equal((await s.call('work_claim')).text, 'No work order is waiting.');
});
