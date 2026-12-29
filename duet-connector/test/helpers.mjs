import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createApp } from '../src/app.mjs';
import { createQueue } from '../src/queue.mjs';
import { createAuth } from '../src/auth.mjs';
import { CLAUDE_CALLBACK, loadConfig } from '../src/config.mjs';
import { base32Encode, hashPassword, totpAt } from '../src/secrets.mjs';

export const PASSWORD = 'correct horse battery staple';
export const CLIENT_ID = 'cosmo-test-client';
export const CLIENT_SECRET = 'test-client-secret-0123456789-abcdefgh';
export const TOTP_SECRET = base32Encode(Buffer.from('12345678901234567890'));
const PASSWORD_HASH = hashPassword(PASSWORD);

export function tempDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'cosmo-connector-test-'));
}

export function testConfig(env = {}) {
  const dir = tempDir();
  const soul = path.join(dir, 'SOUL.md');
  fs.writeFileSync(soul, '# Cosmo\n\ntest soul\n');
  const manifest = path.join(dir, 'manifest.json');
  const entries = [
    { id: 'commands/audit', name: 'audit', pack: 'commands', bytes: 10 },
    { id: 'quantum-rainforest/qr-level-01', name: 'qr-level-01', pack: 'quantum-rainforest', bytes: 20 },
  ];
  fs.writeFileSync(manifest, JSON.stringify({ count: entries.length, entries }));
  return loadConfig({
    PUBLIC_URL: 'http://127.0.0.1:8790',
    ALLOW_HTTP_FOR_TESTING: '1',
    STATE_DIR: path.join(dir, 'state'),
    OWNER_PASSWORD_HASH: PASSWORD_HASH,
    TOTP_SECRET,
    OAUTH_CLIENT_ID: CLIENT_ID,
    OAUTH_CLIENT_SECRET: CLIENT_SECRET,
    COSMO_SOUL_PATH: soul,
    COSMO_SKILLS_MANIFEST: manifest,
    ...env,
  });
}

// A stand-in for the Cosmo host that records what it was asked.
export function fakeHost(answers = {}) {
  const calls = [];
  const answer = (method, pathname, extra) => {
    calls.push({ method, pathname, ...extra });
    const found = answers[`${method} ${pathname}`];
    if (found instanceof Error) return Promise.reject(found);
    return Promise.resolve(found ?? { ok: true, result: {} });
  };
  return {
    calls,
    get: (pathname, options = {}) => answer('GET', pathname, { query: options.query }),
    post: (pathname, body, options = {}) => answer('POST', pathname, { body, timeout: options.timeout }),
  };
}

export async function startConnector(t, { env, host = fakeHost(), clock, maxAddresses, maxChecks } = {}) {
  const config = testConfig(env);
  const logs = [];
  const now = clock ?? Date.now;
  const auth = createAuth(config, { now, log: (line) => logs.push(line), maxAddresses, maxChecks });
  const queue = createQueue({ file: path.join(config.stateDir, 'queue.json') });
  const app = createApp(config, { host, auth, queue, log: (...line) => logs.push(line.join(' ')) });
  const server = await new Promise((resolve) => {
    const s = app.listen(0, '127.0.0.1', () => resolve(s));
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const base = `http://127.0.0.1:${server.address().port}`;
  const form = (fields) => ({
    method: 'POST',
    redirect: 'manual',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams(fields).toString(),
  });

  async function startSignIn(clientId) {
    const verifier = crypto.randomBytes(32).toString('base64url');
    const challenge = crypto.createHash('sha256').update(verifier).digest('base64url');
    const query = new URLSearchParams({
      response_type: 'code',
      client_id: clientId,
      redirect_uri: CLAUDE_CALLBACK,
      code_challenge: challenge,
      code_challenge_method: 'S256',
      state: 'xyz',
      resource: config.mcpUrl,
    });
    const response = await fetch(`${base}/authorize?${query}`, { redirect: 'manual' });
    const html = await response.text();
    const requestId = /name="request_id" value="([^"]+)"/.exec(html)?.[1];
    return { response, html, requestId, verifier };
  }

  const code = (offset = 0) => totpAt(TOTP_SECRET, Math.floor(now() / 30_000) + offset);

  const consent = (requestId, { password = PASSWORD, totp = code(), action = 'approve' } = {}) =>
    fetch(`${base}/consent`, form({ request_id: requestId, password, totp, action }));

  const client = { client_id: CLIENT_ID, client_secret: CLIENT_SECRET };
  const token = (fields) => fetch(`${base}/token`, form({ client_secret: CLIENT_SECRET, ...fields }));

  async function signIn(offset = 0) {
    const { requestId, verifier } = await startSignIn(client.client_id);
    const approved = await consent(requestId, { totp: code(offset) });
    const authCode = new URL(approved.headers.get('location')).searchParams.get('code');
    const tokens = await (
      await token({
        grant_type: 'authorization_code',
        client_id: client.client_id,
        code: authCode,
        code_verifier: verifier,
        redirect_uri: CLAUDE_CALLBACK,
      })
    ).json();
    return { client, tokens };
  }

  async function rpc(accessToken, method, params = {}) {
    const response = await fetch(`${base}/mcp`, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${accessToken}`,
        'content-type': 'application/json',
        accept: 'application/json, text/event-stream',
      },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
    });
    return { status: response.status, headers: response.headers, body: await response.json() };
  }

  return { config, host, queue, logs, base, client, startSignIn, consent, token, signIn, rpc, code };
}
