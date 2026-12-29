import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import test from 'node:test';
import { createBridge } from '../src/bridge.mjs';
import { createQueue } from '../src/queue.mjs';
import { createWake } from '../src/wake.mjs';
import { tempDir } from './helpers.mjs';

const TOKEN = 'queue-token-for-tests-only';

function tokenFile(mode = 0o600, value = TOKEN) {
  const file = path.join(tempDir(), 'token');
  fs.writeFileSync(file, `${value}\n`, { mode });
  fs.chmodSync(file, mode);
  return file;
}

async function start(t, { tokenPath = tokenFile() } = {}) {
  const queue = createQueue({ file: path.join(tempDir(), 'queue.json') });
  const queued = [];
  const app = createBridge({ queue, tokenPath, onQueued: (order) => queued.push(order.id), log: () => {} });
  const server = await new Promise((resolve) => {
    const s = app.listen(0, '127.0.0.1', () => resolve(s));
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const base = `http://127.0.0.1:${server.address().port}`;
  const request = async (method, pathname, body, token = TOKEN) => {
    const response = await fetch(`${base}${pathname}`, {
      method,
      headers: { ...(token && { authorization: `Bearer ${token}` }), 'content-type': 'application/json' },
      body: body && JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  };
  return { queue, queued, base, request };
}

// The body CosmoHost.SessionProvider.submit/2 sends.
const dispatch = (key = 'idem-1') => ({
  contract_version: '1.0.0',
  plugin_id: 'muse-session-provider',
  correlation_id: 'corr-1',
  idempotency_key: key,
  caller: { harness: 'omega-host-phoenix' },
  tool: 'session.dispatch',
  arguments: { prompt: 'say hello', tier: 'ember', reason: 'proof', title: 'hello' },
});

test("the host's own dispatch body is accepted once and read back in its own terms", async (t) => {
  const s = await start(t);
  const made = await s.request('POST', '/dispatch', dispatch());
  assert.equal(made.status, 201);
  const again = await s.request('POST', '/dispatch', dispatch());
  assert.equal(again.status, 200);
  assert.equal(again.body.dispatch_id, made.body.dispatch_id);
  assert.deepEqual(s.queued, [made.body.dispatch_id]);

  const { id, claim } = s.queue.claim();
  s.queue.complete(id, claim, { ok: true, result: 'hello' });
  const meta = await s.request('GET', `/dispatch/${id}`);
  assert.equal(meta.body.status, 'completed');
  assert.equal(meta.body.result.text, 'hello');
  const events = await s.request('GET', `/dispatch/${id}/events?after=1&limit=500`);
  assert.ok(events.body.events.every((event) => event.seq > 1));
});

test('no token, a wrong token and an open token file are refused', async (t) => {
  const s = await start(t);
  assert.equal((await s.request('POST', '/dispatch', dispatch(), null)).status, 401);
  assert.equal((await s.request('GET', '/dispatch', undefined, 'wrong')).status, 401);
  const open = await start(t, { tokenPath: tokenFile(0o644) });
  assert.equal((await open.request('GET', '/dispatch')).status, 503);
  assert.equal(s.queue.list().length, 0);
});

test('another host name is turned away', async (t) => {
  const s = await start(t);
  const status = await new Promise((resolve, reject) => {
    const req = http.request(`${s.base}/dispatch`, { headers: { host: 'evil.example.com' } }, (res) => {
      res.resume();
      resolve(res.statusCode);
    });
    req.on('error', reject);
    req.end();
  });
  assert.equal(status, 421);
});

test('the owner answers a waiting order through this door', async (t) => {
  const s = await start(t);
  const made = await s.request('POST', '/dispatch', dispatch());
  const { id, claim } = s.queue.claim();
  s.queue.report(id, claim, { state: 'waiting_hitl', text: 'Which branch?' });
  assert.equal((await s.request('POST', `/dispatch/${id}/answer`, {})).status, 400);
  const answered = await s.request('POST', `/dispatch/${id}/answer`, { text: 'main' });
  assert.equal(answered.body.status, 'queued');
  assert.deepEqual(s.queued, [made.body.dispatch_id, made.body.dispatch_id]);
});

test('bad bodies and unknown ids are answered plainly', async (t) => {
  const s = await start(t);
  assert.equal((await s.request('POST', '/dispatch', { ...dispatch(), tool: 'shell' })).status, 400);
  assert.equal((await s.request('GET', '/dispatch/dsp-none')).status, 404);
  assert.equal((await s.request('GET', '/nothing')).status, 404);
  const made = await s.request('POST', '/dispatch', dispatch('k2'));
  assert.equal((await s.request('POST', `/dispatch/${made.body.id}/cancel`)).body.status, 'cancelled');
});

function waker({ tokenPath = tokenFile(), ...limits } = {}) {
  let time = Date.parse('2026-01-01T00:00:00Z');
  const clock = { now: () => time, pass: (ms) => (time += ms) };
  const queue = createQueue({ file: path.join(tempDir(), 'queue.json'), now: clock.now });
  const sent = [];
  const logs = [];
  const trigger = { fail: false };
  const sweep = createWake({
    url: 'https://api.anthropic.com/v1/claude_code/routines/trig_abc/fire',
    tokenPath,
    queue,
    now: clock.now,
    limits,
    log: (...line) => logs.push(line.join(' ')),
    fetchImpl: async (url, options) => {
      sent.push({ url, ...options });
      if (trigger.fail) throw new Error('offline');
      return new Response('{}', { status: 200 });
    },
  });
  const add = (key) => queue.add({ prompt: 'private words', idempotencyKey: key }).order;
  return { queue, sweep, sent, logs, trigger, clock, add };
}

test('each queued order is fired once, naming only its id', async () => {
  const w = waker();
  const a = w.add('a');
  const b = w.add('b');
  await Promise.all([w.sweep(), w.sweep()]);
  assert.equal(w.sent.length, 2);
  assert.equal(w.sent[0].headers.authorization, `Bearer ${TOKEN}`);
  assert.deepEqual(
    w.sent.map((s) => JSON.parse(s.body).text),
    [a, b].map((order) => `A work order is waiting in the Cosmo queue: ${order.id}`),
  );
  assert.ok(w.sent.every((s) => !s.body.includes('private')));
});

test('an order nobody claims is fired again, three times at most', async () => {
  const w = waker();
  w.add('a');
  w.trigger.fail = true;
  for (let i = 0; i < 6; i += 1) {
    await w.sweep();
    w.clock.pass(20 * 60_000);
  }
  assert.equal(w.sent.length, 3);
  assert.ok(w.logs.length && w.logs.every((line) => !line.includes(TOKEN)));
});

test('a claimed order is not fired, and fires stay under the hourly limit', async () => {
  const w = waker({ hourly: 2 });
  w.add('a');
  w.add('b');
  w.add('c');
  w.add('d');
  w.queue.claim();
  await w.sweep();
  assert.equal(w.sent.length, 2);
  await w.sweep();
  assert.equal(w.sent.length, 2);
  w.clock.pass(61 * 60_000);
  await w.sweep();
  assert.equal(w.sent.length, 4);
});

test('with no trigger configured nothing is sent', async () => {
  const w = waker();
  w.add('a');
  assert.equal(await createWake({ url: '', queue: w.queue })(), 0);
  assert.equal(w.sent.length, 0);
});
