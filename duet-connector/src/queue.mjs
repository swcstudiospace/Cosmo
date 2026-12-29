// The work-order queue of the Duet Session Provider: store and forward. Cosmo
// puts an order in, a Claude session claims it, works it and reports back.
// One process owns the file, and a change is on disk before it is answered.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

export const CLOSED = new Set(['completed', 'failed', 'cancelled']);
const LEASED = new Set(['claimed', 'running']);

export const LIMITS = Object.freeze({
  open: 20, // orders not yet finished
  active: 3, // orders being worked at once, the host's own in-flight bound
  promptBytes: 65_536,
  textChars: 4_000,
  resultChars: 64_000,
  events: 500, // per order
  evidence: 50,
  closedKept: 200,
  attempts: 3,
  leaseMs: 2 * 60 * 60 * 1000,
});

export class QueueError extends Error {
  constructor(message, status = 409) {
    super(message);
    this.name = 'QueueError';
    this.status = status;
  }
}

const id = (prefix) => `${prefix}-${crypto.randomBytes(8).toString('hex')}`;

function load(file) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }
  // A damaged file stops the service: starting empty would lose work orders.
  const data = JSON.parse(text);
  if (!Array.isArray(data?.orders)) throw new Error(`${file} is not a work-order queue`);
  return data.orders;
}

function store(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  const next = `${file}.next`;
  const handle = fs.openSync(next, 'w', 0o600);
  try {
    fs.writeFileSync(handle, text);
    fs.fsyncSync(handle);
  } finally {
    fs.closeSync(handle);
  }
  fs.renameSync(next, file);
}

export function createQueue({ file, now = Date.now, limits = {} }) {
  const max = { ...LIMITS, ...limits };
  let orders = load(file);
  const serialise = (list) => JSON.stringify({ version: 1, orders: list });
  let saved = serialise(orders);
  const stamp = () => new Date(now()).toISOString();

  function addEvent(order, kind, text) {
    order.seq += 1;
    order.events.push({ seq: order.seq, at: stamp(), kind, text: String(text).slice(0, max.textChars) });
    if (order.events.length > max.events) order.events.splice(0, order.events.length - max.events);
    order.updated_at = stamp();
  }

  function setStatus(order, status, text) {
    order.status = status;
    addEvent(order, `status.${status}`, text);
    if (CLOSED.has(status)) {
      delete order.claim;
      delete order.lease_until;
    }
  }

  // A session that dies leaves its order behind; give it to the next one.
  function reapLeases(list) {
    for (const order of list) {
      if (!LEASED.has(order.status) || order.lease_until > now()) continue;
      delete order.claim;
      delete order.lease_until;
      if (order.attempts >= max.attempts) setStatus(order, 'failed', `no session finished it in ${max.attempts} attempts`);
      else setStatus(order, 'queued', 'the session holding it stopped reporting');
    }
  }

  // Run one change on a copy, write it, and only then make it the truth.
  function change(fn) {
    const next = structuredClone(orders);
    reapLeases(next);
    const out = fn(next);
    const closed = next.filter((order) => CLOSED.has(order.status));
    const drop = new Set(closed.slice(0, Math.max(0, closed.length - max.closedKept)));
    const kept = next.filter((order) => !drop.has(order));
    const text = serialise(kept);
    if (text !== saved) store(file, text); // reads do not rewrite the file
    saved = text;
    orders = kept;
    return structuredClone(out);
  }

  function find(list, orderId) {
    const order = list.find((o) => o.id === orderId);
    if (!order) throw new QueueError('no such work order', 404);
    return order;
  }

  // Only the session that holds the claim may speak for an order.
  function held(list, orderId, claim) {
    const order = find(list, orderId);
    if (CLOSED.has(order.status)) throw new QueueError(`this work order is already ${order.status}`);
    const a = Buffer.from(String(order.claim ?? ''));
    const b = Buffer.from(String(claim ?? ''));
    if (!a.length || a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
      throw new QueueError('this claim no longer holds the work order; claim it again');
    }
    return order;
  }

  const summary = ({ claim: _claim, events: _events, prompt: _prompt, idempotency_key: _key, seq: _seq, lease_until: _lease, ...rest }) => rest;

  return {
    /** Adds an order. The same idempotency key returns the order already made. */
    add({ prompt, title = 'Cosmo work order', tier = '', reason = '', idempotencyKey, correlationId = '' }) {
      if (typeof prompt !== 'string' || !prompt.trim()) throw new QueueError('the work order needs a prompt', 400);
      if (Buffer.byteLength(prompt) > max.promptBytes) throw new QueueError(`the prompt is over ${max.promptBytes} bytes`, 413);
      const key = String(idempotencyKey ?? '').trim();
      if (!key || key.length > 200) throw new QueueError('idempotency_key is required, up to 200 characters', 400);
      return change((list) => {
        const same = list.find((o) => o.idempotency_key === key);
        if (same) return { order: summary(same), created: false };
        if (list.filter((o) => !CLOSED.has(o.status)).length >= max.open) {
          throw new QueueError(`the queue already holds ${max.open} open work orders`, 429);
        }
        const order = {
          id: id('dsp'),
          status: 'queued',
          title: String(title).slice(0, 200),
          tier: String(tier).slice(0, 50),
          reason: String(reason).slice(0, max.textChars),
          correlation_id: String(correlationId).slice(0, 200),
          idempotency_key: key,
          prompt,
          attempts: 0,
          seq: 0,
          events: [],
          created_at: stamp(),
          updated_at: stamp(),
        };
        addEvent(order, 'status.queued', 'work order received');
        list.push(order);
        return { order: summary(order), created: true };
      });
    },

    /** Orders, newest last, without prompts or claims. */
    list({ status } = {}) {
      return change((list) => list.filter((o) => !status || o.status === status).map(summary));
    },

    get(orderId) {
      return change((list) => summary(find(list, orderId)));
    },

    events(orderId, { after = 0, limit = 500 } = {}) {
      return change((list) => find(list, orderId).events.filter((e) => e.seq > after).slice(0, limit));
    },

    /** Claims the oldest queued order, or the one named. */
    claim(orderId) {
      return change((list) => {
        const order = orderId ? find(list, orderId) : list.find((o) => o.status === 'queued');
        if (!order) return null;
        if (order.status !== 'queued') throw new QueueError(`this work order is ${order.status}`);
        if (list.filter((o) => LEASED.has(o.status)).length >= max.active) {
          throw new QueueError(`${max.active} work orders are already being worked`, 429);
        }
        order.claim = crypto.randomBytes(24).toString('base64url');
        order.lease_until = now() + max.leaseMs;
        order.attempts += 1;
        setStatus(order, 'claimed', 'claimed by a session');
        return order;
      });
    },

    /** A progress note, or a question for the owner. Keeps the claim alive. */
    report(orderId, claim, { state = 'running', text }) {
      if (!['running', 'waiting_hitl'].includes(state)) throw new QueueError('state is running or waiting_hitl', 400);
      if (!String(text ?? '').trim()) throw new QueueError('say what happened', 400);
      return change((list) => {
        const order = held(list, orderId, claim);
        order.lease_until = now() + max.leaseMs;
        if (state === 'waiting_hitl') order.question = String(text).slice(0, max.textChars);
        else delete order.question;
        if (order.status !== state) setStatus(order, state, text);
        else addEvent(order, 'note', text);
        return summary(order);
      });
    },

    /** Finishes an order with its result and what backs it up. */
    complete(orderId, claim, { ok, result, evidence = [] }) {
      if (!String(result ?? '').trim()) throw new QueueError('a result is required, also when the work failed', 400);
      return change((list) => {
        const order = held(list, orderId, claim);
        const text = String(result);
        order.result = { text: text.slice(0, max.resultChars), truncated: text.length > max.resultChars };
        order.evidence = evidence.slice(0, max.evidence).map((e) => String(e).slice(0, 500));
        delete order.question;
        setStatus(order, ok ? 'completed' : 'failed', ok ? 'completed' : 'failed');
        return summary(order);
      });
    },

    /**
     * The owner's answer to a waiting order. Only the queue door offers this,
     * so no session can answer for the owner. The order goes back in line.
     */
    answer(orderId, text) {
      if (!String(text ?? '').trim()) throw new QueueError('an answer is required', 400);
      return change((list) => {
        const order = find(list, orderId);
        if (order.status !== 'waiting_hitl') throw new QueueError(`this work order is ${order.status}, not waiting on the owner`);
        addEvent(order, 'owner.answer', text);
        delete order.claim;
        delete order.lease_until;
        delete order.question;
        delete order.woken_at;
        order.wakes = 0;
        order.attempts = 0;
        setStatus(order, 'queued', 'answered by the owner');
        return summary(order);
      });
    },

    /** Records that a session was asked for. */
    woke(orderId) {
      return change((list) => {
        const order = find(list, orderId);
        order.wakes = (order.wakes ?? 0) + 1;
        order.woken_at = stamp();
        addEvent(order, 'wake', 'asked for a Claude session');
        return summary(order);
      });
    },

    cancel(orderId) {
      return change((list) => {
        const order = find(list, orderId);
        if (CLOSED.has(order.status)) throw new QueueError(`this work order is already ${order.status}`);
        setStatus(order, 'cancelled', 'cancelled');
        return summary(order);
      });
    },
  };
}
