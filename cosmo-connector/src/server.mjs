// Entry point. Listens on loopback only; an HTTPS reverse proxy sits in front.
import { createApp } from './app.mjs';
import { loadConfig } from './config.mjs';

const config = loadConfig();
const server = createApp(config).listen(config.port, '127.0.0.1', () => {
  console.log(`Cosmo connector on 127.0.0.1:${config.port}, public ${config.mcpUrl}, access: ${config.access}`);
});
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => server.close(() => process.exit(0)));
}
