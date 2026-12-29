// The door Cosmo uses: the same dispatch contract the host's Session Provider
// client already speaks (POST /dispatch, GET /dispatch/:id and /events), on a
// loopback port of its own with its own token. The public proxy never sees it.
import crypto from 'node:crypto';
import express from 'express';
import { readToken } from './host.mjs';
import { QueueError } from './queue.mjs';

export function createBridge({ queue, tokenPath, onQueued = () => {}, log = console.error }) {
  const app = express();
  app.disable('x-powered-by');
  app.get('/health', (_req, res) => res.json({ status: 'ok' }));

  app.use(async (req, res, next) => {
    // Loopback names only, so a web page cannot reach this through DNS rebinding.
    if (!/^(127\.0\.0\.1|localhost)(:\d{1,5})?$/.test(String(req.headers.host ?? ''))) {
      return res.status(421).json({ error: 'misdirected_request' });
    }
    let token;
    try {
      token = await readToken(tokenPath, 'queue token');
    } catch (error) {
      log('queue token unusable:', error.message);
      return res.status(503).json({ error: 'queue token not configured' });
    }
    const presented = /^Bearer (.+)$/.exec(req.headers.authorization ?? '')?.[1] ?? '';
    const digest = (value) => crypto.createHash('sha256').update(value).digest();
    if (!crypto.timingSafeEqual(digest(presented), digest(token))) return res.status(401).json({ error: 'unauthorized' });
    return next();
  });
  app.use(express.json({ limit: '256kb' }));

  app.post('/dispatch', (req, res) => {
    const body = req.body ?? {};
    if (body.tool !== 'session.dispatch') throw new QueueError('only session.dispatch is served', 400);
    const args = body.arguments ?? {};
    const { order, created } = queue.add({
      prompt: args.prompt,
      title: args.title,
      tier: args.tier,
      reason: args.reason,
      idempotencyKey: body.idempotency_key,
      correlationId: body.correlation_id,
    });
    if (created) onQueued(order);
    res.status(created ? 201 : 200).json({ dispatch_id: order.id, id: order.id, status: order.status });
  });

  const view = (order) => ({ dispatch_id: order.id, ...order });
  app.get('/dispatch', (req, res) => res.json({ dispatches: queue.list({ status: req.query.status }).map(view) }));
  app.get('/dispatch/:id', (req, res) => res.json(view(queue.get(req.params.id))));
  app.get('/dispatch/:id/events', (req, res) => {
    const after = Number(req.query.after) || 0;
    const limit = Math.min(Number(req.query.limit) || 500, 500);
    res.json({ events: queue.events(req.params.id, { after, limit }) });
  });
  app.post('/dispatch/:id/answer', (req, res) => {
    const order = queue.answer(req.params.id, req.body?.text);
    onQueued(order);
    res.json(view(order));
  });
  app.post('/dispatch/:id/cancel', (req, res) => res.json(view(queue.cancel(req.params.id))));

  app.use((_req, res) => res.status(404).json({ error: 'not_found' }));
  app.use((error, _req, res, _next) => {
    if (error instanceof QueueError) return res.status(error.status).json({ error: error.message });
    if (error?.status >= 400 && error.status < 500) return res.status(error.status).json({ error: 'invalid_request' });
    log('queue request failed:', error?.message ?? error);
    return res.status(500).json({ error: 'server_error' });
  });
  return app;
}
