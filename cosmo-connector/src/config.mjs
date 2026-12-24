// Settings, read from the environment (systemd loads them from a mode-600 file).
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const CLAUDE_CALLBACK = 'https://claude.ai/api/mcp/auth_callback';
export const ACCESS_MODES = ['read', 'work'];
const LOOPBACK = new Set(['127.0.0.1', 'localhost']);

const here = path.dirname(fileURLToPath(import.meta.url));
const expandHome = (p) => path.resolve(p.replace(/^~(?=$|\/)/, os.homedir()));

function required(env, name) {
  if (!env[name]) throw new Error(`Missing required setting ${name}. See deploy/env.example.`);
  return env[name];
}

function originOnly(value, name) {
  const url = new URL(value);
  if (url.pathname !== '/' || url.search || url.hash || url.username || url.password) {
    throw new Error(`${name} must be an origin only, like https://cosmo.example.com`);
  }
  return url;
}

export function loadConfig(env = process.env) {
  const publicUrl = originOnly(required(env, 'PUBLIC_URL'), 'PUBLIC_URL');
  if (publicUrl.protocol !== 'https:' && !LOOPBACK.has(publicUrl.hostname)) {
    throw new Error('PUBLIC_URL must use https://');
  }

  // The host's tokens are only ever sent to this machine.
  const cosmoUrl = originOnly(env.COSMO_URL || 'http://127.0.0.1:4000', 'COSMO_URL');
  if (!LOOPBACK.has(cosmoUrl.hostname)) {
    throw new Error('COSMO_URL must be a loopback address (127.0.0.1 or localhost)');
  }

  const access = env.COSMO_CONNECTOR_ACCESS || 'read';
  if (!ACCESS_MODES.includes(access)) {
    throw new Error(`COSMO_CONNECTOR_ACCESS must be one of: ${ACCESS_MODES.join(', ')}`);
  }

  const port = Number(env.PORT || 8790);
  if (!Number.isInteger(port) || port < 0 || port > 65535) throw new Error('PORT must be a port number');

  // A malformed secret should stop the service, not fail at sign-in.
  const passwordHash = required(env, 'OWNER_PASSWORD_HASH');
  if (!/^scrypt\$[A-Za-z0-9_-]{16,}\$[A-Za-z0-9_-]{40,}$/.test(passwordHash)) {
    throw new Error('OWNER_PASSWORD_HASH is not a hash made by bin/setup.mjs');
  }
  const totpSecret = required(env, 'TOTP_SECRET');
  if (!/^[A-Z2-7]{16,}$/.test(totpSecret)) {
    throw new Error('TOTP_SECRET must be a base32 secret of at least 16 characters');
  }

  return Object.freeze({
    origin: publicUrl.origin,
    mcpUrl: `${publicUrl.origin}/mcp`,
    port,
    stateDir: expandHome(env.STATE_DIR || '~/.local/state/cosmo-connector'),
    passwordHash,
    totpSecret,
    redirectUris: Object.freeze([CLAUDE_CALLBACK]),
    cosmoUrl: cosmoUrl.origin,
    cosmoTokenPath: expandHome(env.COSMO_TOKEN_PATH || '~/.omega-host/operator-token'),
    soulPath: env.COSMO_SOUL_PATH ? expandHome(env.COSMO_SOUL_PATH) : path.resolve(here, '../../SOUL.md'),
    access,
    accessTokenTtl: Number(env.ACCESS_TOKEN_TTL_SECONDS || 3600),
    refreshTokenTtl: Number(env.REFRESH_TOKEN_TTL_SECONDS || 30 * 24 * 3600),
  });
}
