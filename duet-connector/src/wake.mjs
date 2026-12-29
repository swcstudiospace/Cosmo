// Optional: Cosmo starts its own Claude sessions. Each queued order fires the
// API trigger of a Claude scheduled task, naming only the order's id. The fire
// endpoint has no idempotency key, so the queue is what keeps one order to one
// worker: a second session finds it claimed. Without this, orders wait for the
// next scheduled run.
import { readToken } from './host.mjs';

export const FIRE_LIMITS = Object.freeze({
  hourly: 30, // the endpoint's own limit per scheduled task
  tries: 3, // fires per order
  retryMs: 15 * 60 * 1000, // before an order nobody claimed is fired again
});

export function createWake({ url, tokenPath, queue, fetchImpl = fetch, now = Date.now, log = console.error, limits = {} }) {
  const max = { ...FIRE_LIMITS, ...limits };
  const sent = [];
  let running = null;

  async function fire(orderId) {
    try {
      const token = await readToken(tokenPath, 'trigger token');
      const response = await fetchImpl(url, {
        method: 'POST',
        redirect: 'error',
        signal: AbortSignal.timeout(20_000),
        headers: {
          authorization: `Bearer ${token}`,
          'anthropic-beta': 'experimental-cc-routine-2026-04-01',
          'anthropic-version': '2023-06-01',
          'content-type': 'application/json',
        },
        body: JSON.stringify({ text: `A work order is waiting in the Cosmo queue: ${orderId}` }),
      });
      await response.body?.cancel();
      if (!response.ok) throw new Error(`the trigger answered ${response.status}`);
      return true;
    } catch (error) {
      log('could not start a Claude session:', error.message);
      return false;
    }
  }

  async function pass() {
    let fired = 0;
    for (const order of queue.list({ status: 'queued' })) {
      if ((order.wakes ?? 0) >= max.tries) continue;
      if (order.woken_at && now() - Date.parse(order.woken_at) < max.retryMs) continue;
      while (sent.length && now() - sent[0] >= 3_600_000) sent.shift();
      if (sent.length >= max.hourly) break;
      sent.push(now());
      queue.woke(order.id); // counted before the call, so a failing trigger is not hammered
      if (await fire(order.id)) fired += 1;
    }
    return fired;
  }

  /** Fires for every queued order that is due. Safe to call at any time. */
  return function sweep() {
    if (!url) return Promise.resolve(0);
    running = (running ?? Promise.resolve())
      .then(pass)
      .catch((error) => {
        log('could not start Claude sessions:', error.message);
        return 0;
      });
    return running;
  };
}
