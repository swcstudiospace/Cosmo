// Entry point. Two listeners, both on loopback: the connector, which an HTTPS
// reverse proxy puts in front of Claude, and the queue door Cosmo uses.
import path from 'node:path';
import { createApp } from './app.mjs';
import { createBridge } from './bridge.mjs';
import { loadConfig } from './config.mjs';
import { createQueue } from './queue.mjs';
import { createWake } from './wake.mjs';

const config = loadConfig();
const queue = createQueue({ file: path.join(config.stateDir, 'queue.json') });
const wake = createWake({ url: config.fireUrl, tokenPath: config.fireTokenPath, queue });
// Orders a session never picked up are asked for again.
const sweeper = setInterval(wake, 60_000);

const servers = [
  createApp(config, { queue }).listen(config.port, '127.0.0.1', () => {
    console.log(`Cosmo connector on 127.0.0.1:${config.port}, public ${config.mcpUrl}, access: ${config.access}`);
  }),
  createBridge({ queue, tokenPath: config.queueTokenPath, onQueued: () => wake() }).listen(config.queuePort, '127.0.0.1', () => {
    console.log(`Work-order queue on 127.0.0.1:${config.queuePort}`);
  }),
];
for (const server of servers) {
  // A port that is taken must stop the service, so systemd shows it as failed.
  server.on('error', (error) => {
    console.error('cannot listen:', error.message);
    process.exit(1);
  });
}
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    clearInterval(sweeper);
    let open = servers.length;
    for (const server of servers) server.close(() => (--open === 0 ? process.exit(0) : null));
  });
}
