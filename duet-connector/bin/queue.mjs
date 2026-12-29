#!/usr/bin/env node
// Put work into the queue from the server, and see where it stands.
//   node bin/queue.mjs add "the task" [title]
//   node bin/queue.mjs list
//   node bin/queue.mjs show <id>
//   node bin/queue.mjs answer <id> "your answer"
//   node bin/queue.mjs cancel <id>
import crypto from 'node:crypto';
import os from 'node:os';
import path from 'node:path';
import { readToken } from '../src/host.mjs';

const [command, first, second] = process.argv.slice(2);
const port = Number(process.env.QUEUE_PORT || 8791);
const tokenPath = process.env.QUEUE_TOKEN_PATH || path.join(os.homedir(), '.omega-host', 'duet-queue-token');

const requests = {
  add: () =>
    first && [
      'POST',
      '/dispatch',
      {
        tool: 'session.dispatch',
        idempotency_key: `cli-${crypto.randomUUID()}`,
        arguments: { prompt: first, title: second ?? first.slice(0, 80) },
      },
    ],
  list: () => ['GET', '/dispatch'],
  show: () => first && ['GET', `/dispatch/${encodeURIComponent(first)}`],
  answer: () => first && second && ['POST', `/dispatch/${encodeURIComponent(first)}/answer`, { text: second }],
  cancel: () => first && ['POST', `/dispatch/${encodeURIComponent(first)}/cancel`],
};

const request = requests[command]?.();
if (!request) {
  console.error('usage: node bin/queue.mjs add "task" [title] | list | show <id> | answer <id> "text" | cancel <id>');
  process.exit(2);
}
const [method, pathname, body] = request;
try {
  const response = await fetch(`http://127.0.0.1:${port}${pathname}`, {
    method,
    redirect: 'error',
    signal: AbortSignal.timeout(20_000),
    headers: {
      authorization: `Bearer ${await readToken(tokenPath, 'queue token')}`,
      ...(body && { 'content-type': 'application/json' }),
    },
    body: body && JSON.stringify(body),
  });
  console.log(JSON.stringify(await response.json(), null, 2));
  process.exit(response.ok ? 0 : 1);
} catch (error) {
  console.error(error.cause?.code === 'ECONNREFUSED' ? `nothing is listening on 127.0.0.1:${port}` : error.message);
  process.exit(1);
}
