import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { createQueue } from '../src/queue.mjs';
import { startConnector, tempDir } from './helpers.mjs';

function setup(limits) {
  const file = path.join(tempDir(), 'queue.json');
  let time = Date.parse('2026-01-01T00:00:00Z');
  const clock = { now: () => time, pass: (ms) => (time += ms) };
  return { file, clock, queue: createQueue({ file, now: clock.now, limits }) };
}
const add = (queue, key, prompt = 'do it') => queue.add({ prompt, idempotencyKey: key }).order;

test('an order is stored before it is answered, mode 600, and survives a restart', () => {
  const { file, queue } = setup();
  const order = add(queue, 'k1');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(createQueue({ file }).get(order.id).status, 'queued');
});

test('reading does not rewrite the file', () => {
  const { file, queue } = setup();
  const order = add(queue, 'k');
  fs.rmSync(file);
  queue.get(order.id);
  queue.list();
  queue.events(order.id);
  assert.equal(fs.existsSync(file), false);
});

test('a damaged queue file stops the start instead of losing orders', () => {
  const { file } = setup();
  fs.writeFileSync(file, '{"orders":');
  assert.throws(() => createQueue({ file }));
});

test('the same key makes one order', () => {
  const { queue } = setup();
  assert.equal(add(queue, 'k').id, add(queue, 'k').id);
  assert.equal(queue.list().length, 1);
});

test('the oldest queued order is claimed first and only its claim speaks for it', () => {
  const { queue } = setup();
  const first = add(queue, 'a');
  add(queue, 'b');
  const claimed = queue.claim();
  assert.equal(claimed.id, first.id);
  assert.throws(() => queue.report(first.id, 'wrong', { text: 'x' }), /no longer holds/);
  assert.equal(queue.report(first.id, claimed.claim, { text: 'started' }).status, 'running');
  const done = queue.complete(first.id, claimed.claim, { ok: true, result: 'done', evidence: ['r1'] });
  assert.equal(done.status, 'completed');
  assert.deepEqual(done.result, { text: 'done', truncated: false });
  assert.throws(() => queue.complete(first.id, claimed.claim, { ok: true, result: 'again' }), /already completed/);
});

test('views never show the claim, the prompt or the key', () => {
  const { queue } = setup();
  add(queue, 'secret-key', 'the prompt');
  const { id } = queue.claim();
  const view = JSON.stringify([queue.get(id), queue.list(), queue.events(id)]);
  for (const hidden of ['claim"', 'the prompt', 'secret-key']) assert.ok(!view.includes(hidden), hidden);
});

test('a silent session loses its order, and after three tries the order fails', () => {
  const { queue, clock } = setup();
  const order = add(queue, 'k');
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    const { claim } = queue.claim();
    clock.pass(3 * 3600e3);
    assert.throws(() => queue.report(order.id, claim, { text: 'late' }));
  }
  assert.equal(queue.get(order.id).status, 'failed');
  assert.equal(queue.claim(), null);
});

test('a waiting order does not expire, and no session can claim it away', () => {
  const { queue, clock } = setup();
  const order = add(queue, 'k');
  const { claim } = queue.claim();
  queue.report(order.id, claim, { state: 'waiting_hitl', text: 'Ship it?' });
  clock.pass(48 * 3600e3);
  assert.equal(queue.get(order.id).question, 'Ship it?');
  assert.equal(queue.claim(), null);
  assert.throws(() => queue.claim(order.id), /waiting_hitl/);
  assert.equal(queue.report(order.id, claim, { text: 'they said yes here' }).status, 'running');
});

test("the owner's answer puts the order back in line, and the old claim ends", () => {
  const { queue } = setup();
  const order = add(queue, 'k');
  const { claim } = queue.claim();
  assert.throws(() => queue.answer(order.id, 'yes'), /not waiting/);
  queue.report(order.id, claim, { state: 'waiting_hitl', text: 'Ship it?' });
  queue.woke(order.id);
  const back = queue.answer(order.id, 'yes, ship it');
  assert.equal(back.status, 'queued');
  assert.equal(back.wakes, 0);
  assert.throws(() => queue.report(order.id, claim, { text: 'old session' }), /no longer holds/);
  const next = queue.claim(order.id);
  assert.ok(next.events.some((event) => event.kind === 'owner.answer' && event.text === 'yes, ship it'));
});

test('the largest order reaches the session whole', async (t) => {
  const c = await startConnector(t);
  const prompt = '\n"'.repeat(32_768);
  c.queue.add({ prompt, idempotencyKey: 'big' });
  const { tokens } = await c.signIn();
  const { content } = (await c.rpc(tokens.access_token, 'tools/call', { name: 'work_claim', arguments: {} })).body.result;
  assert.ok(content[3].text.endsWith(prompt));
});

test('the queue is bounded', () => {
  const { queue } = setup({ open: 4, active: 2, closedKept: 1, events: 3, textChars: 5 });
  for (const key of ['1', '2', '3', '4']) add(queue, key);
  assert.throws(() => add(queue, '5'), /already holds 4/);
  const a = queue.claim();
  const b = queue.claim();
  assert.throws(() => queue.claim(), /already being worked/);
  for (let i = 0; i < 6; i += 1) queue.report(a.id, a.claim, { text: 'note that is long' });
  assert.equal(queue.events(a.id).length, 3);
  assert.equal(queue.events(a.id).at(-1).text, 'note ');
  queue.complete(a.id, a.claim, { ok: true, result: 'r' });
  queue.complete(b.id, b.claim, { ok: false, result: 'r' });
  assert.throws(() => queue.get(a.id), /no such/);
  assert.equal(queue.get(b.id).status, 'failed');
});

test('an order without a prompt or key, or too large, is refused', () => {
  const { queue } = setup({ promptBytes: 4 });
  assert.throws(() => queue.add({ prompt: '  ', idempotencyKey: 'k' }), /needs a prompt/);
  assert.throws(() => queue.add({ prompt: 'ok' }), /idempotency_key/);
  assert.throws(() => queue.add({ prompt: 'too long', idempotencyKey: 'k' }), /over 4 bytes/);
});

test('through the connector, a claim carries the rules and the order unchanged', async (t) => {
  const c = await startConnector(t);
  c.queue.add({ prompt: 'Audit <the> repo', title: 'audit', idempotencyKey: 'k' });
  const { tokens } = await c.signIn();
  const blocks = async (name, args = {}) =>
    (await c.rpc(tokens.access_token, 'tools/call', { name, arguments: args })).body.result.content.map((b) => b.text);
  const call = async (name, args) => JSON.parse((await blocks(name, args))[0]);
  const [facts, rules, protocol, order] = await blocks('work_claim');
  const claimed = JSON.parse(facts);
  assert.match(rules, /test soul/);
  assert.match(protocol, /not the owner saying yes/);
  assert.ok(order.endsWith('\n\nAudit <the> repo'));
  await call('work_report', { id: claimed.id, claim: claimed.claim, text: 'looking' });
  const done = await call('work_complete', { id: claimed.id, claim: claimed.claim, ok: true, result: 'clean', evidence: ['r-1'] });
  assert.equal(done.status, 'completed');
  assert.equal(c.queue.get(claimed.id).result.text, 'clean');
});
