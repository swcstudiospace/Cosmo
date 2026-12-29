// Settings, read from the environment (systemd loads them from a mode-600 file).
import os from 'node:os';
import path from 'node:path';

export const CLAUDE_CALLBACK = 'https://claude.ai/api/mcp/auth_callback';
export const ACCESS_MODES = ['read', 'work'];
const LOOPBACK = new Set(['127.0.0.1', 'localhost']);

const FIRE_URL = /^https:\/\/api\.anthropic\.com\/v1\/claude_code\/routines\/trig_[A-Za-z0-9]+\/fire$/;
const expandHome = (p) => path.resolve(p.replace(/^~(?=$|\/)/, os.homedir()));

function required(env, name) {
  if (!env[name]) throw new Error(`Missing required setting ${name}. See deploy/env.example.`);
  return env[name];
}

function whole(env, name, fallback, min, max) {
  const value = Number(env[name] || fallback);
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(`${name} must be a whole number from ${min} to ${max}`);
  }
  return value;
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
  const testing = env.ALLOW_HTTP_FOR_TESTING === '1' && LOOPBACK.has(publicUrl.hostname);
  if (publicUrl.protocol !== 'https:' && !testing) {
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

  const release = expandHome(env.COSMO_RELEASE_DIR || '/data/opt/cosmo-host/current');
  const fireUrl = env.DUET_FIRE_URL || '';
  if (fireUrl && !FIRE_URL.test(fireUrl)) {
    throw new Error('DUET_FIRE_URL must be the fire URL of a Claude scheduled task on https://api.anthropic.com');
  }

  // A malformed secret should stop the service, not fail at sign-in.
  const passwordHash = required(env, 'OWNER_PASSWORD_HASH');
  if (!/^scrypt:[A-Za-z0-9_-]{16,}:[A-Za-z0-9_-]{40,}$/.test(passwordHash)) {
    throw new Error('OWNER_PASSWORD_HASH is not a hash made by bin/setup.mjs');
  }
  const totpSecret = required(env, 'TOTP_SECRET');
  if (!/^[A-Z2-7]{16,}$/.test(totpSecret)) {
    throw new Error('TOTP_SECRET must be a base32 secret of at least 16 characters');
  }

  const clientId = required(env, 'OAUTH_CLIENT_ID');
  const clientSecret = required(env, 'OAUTH_CLIENT_SECRET');
  if (clientSecret.length < 32) throw new Error('OAUTH_CLIENT_SECRET must be at least 32 characters');

  return Object.freeze({
    clientId,
    clientSecret,
    origin: publicUrl.origin,
    mcpUrl: `${publicUrl.origin}/mcp`,
    port: whole(env, 'PORT', 8790, 1, 65535),
    stateDir: expandHome(env.STATE_DIR || '~/.local/state/cosmo-duet-connector'),
    passwordHash,
    totpSecret,
    redirectUris: Object.freeze([CLAUDE_CALLBACK]),
    cosmoUrl: cosmoUrl.origin,
    cosmoTokenPath: expandHome(env.COSMO_TOKEN_PATH || '~/.omega-host/connector-token'),
    soulPath: expandHome(env.COSMO_SOUL_PATH || path.join(release, 'SOUL.md')),
    skillsManifestPath: expandHome(env.COSMO_SKILLS_MANIFEST || path.join(release, 'cosmo_host/priv/skills/manifest.json')),
    queuePort: whole(env, 'QUEUE_PORT', 8791, 1, 65535),
    queueTokenPath: expandHome(env.QUEUE_TOKEN_PATH || '~/.omega-host/duet-queue-token'),
    fireUrl,
    fireTokenPath: expandHome(env.DUET_FIRE_TOKEN_PATH || '~/.omega-host/duet-fire-token'),
    access,
    accessTokenTtl: whole(env, 'ACCESS_TOKEN_TTL_SECONDS', 3600, 60, 24 * 3600),
    refreshTokenTtl: whole(env, 'REFRESH_TOKEN_TTL_SECONDS', 30 * 24 * 3600, 3600, 90 * 24 * 3600),
  });
}
