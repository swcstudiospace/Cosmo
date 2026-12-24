import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import test from 'node:test';
import { createAuth } from '../src/auth.mjs';
import { CLAUDE_CALLBACK } from '../src/config.mjs';
import { hashPassword } from '../src/secrets.mjs';
import { PASSWORD, startConnector, testConfig } from './helpers.mjs';

test('an unsigned call is refused and points at the sign-in metadata', async (t) => {
  const c = await startConnector(t);
  const refused = await c.rpc('nonsense', 'tools/list');
  assert.equal(refused.status, 401);
  assert.match(refused.headers.get('www-authenticate'), /resource_metadata="http:\/\/127\.0\.0\.1:8790\/\.well-known\/oauth-protected-resource\/mcp"/);
  const resource = await (await fetch(`${c.base}/.well-known/oauth-protected-resource/mcp`)).json();
  assert.equal(resource.resource, c.config.mcpUrl);
  const server = await (await fetch(`${c.base}/.well-known/oauth-authorization-server`)).json();
  assert.deepEqual(server.code_challenge_methods_supported, ['S256']);
});

test('only the allowed redirect address can register', async (t) => {
  const c = await startConnector(t);
  const bad = await c.register(['https://evil.example.com/callback']);
  assert.equal(bad.status, 400);
  assert.equal((await bad.json()).error, 'invalid_client_metadata');
  assert.equal((await c.register()).status, 201);
});

test('password plus authenticator code signs in, and the token reaches the tools', async (t) => {
  const c = await startConnector(t);
  const { tokens } = await c.signIn();
  assert.ok(tokens.access_token);
  const listed = await c.rpc(tokens.access_token, 'tools/list');
  assert.equal(listed.status, 200);
  assert.ok(listed.body.result.tools.length > 0);
});

test('a wrong password, a reused code and a wrong verifier are all refused', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();

  const first = await c.startSignIn(client.client_id);
  const wrong = await c.consent(first.requestId, { password: 'guess' });
  assert.equal(wrong.status, 200);
  assert.match(await wrong.text(), /was wrong/);

  const used = c.code();
  const approved = await c.consent(first.requestId, { totp: used });
  assert.equal(approved.status, 302);
  const authCode = new URL(approved.headers.get('location')).searchParams.get('code');

  const second = await c.startSignIn(client.client_id);
  const replay = await c.consent(second.requestId, { totp: used });
  assert.equal(replay.status, 200);

  const exchange = {
    grant_type: 'authorization_code',
    client_id: client.client_id,
    code: authCode,
    redirect_uri: CLAUDE_CALLBACK,
  };
  const badVerifier = await c.token({ ...exchange, code_verifier: 'x'.repeat(43) });
  assert.equal(badVerifier.status, 400);
  assert.equal((await c.token({ ...exchange, code_verifier: first.verifier })).status, 400, 'a failed try spends the code');
});

test('a code exchanges once', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();
  const { requestId, verifier } = await c.startSignIn(client.client_id);
  const approved = await c.consent(requestId);
  const exchange = {
    grant_type: 'authorization_code',
    client_id: client.client_id,
    code: new URL(approved.headers.get('location')).searchParams.get('code'),
    code_verifier: verifier,
    redirect_uri: CLAUDE_CALLBACK,
  };
  assert.equal((await c.token(exchange)).status, 200);
  assert.equal((await c.token(exchange)).status, 400);
});

test('a client cannot choose its own id', async (t) => {
  const c = await startConnector(t);
  const response = await fetch(`${c.base}/register`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: '{"redirect_uris":["' + CLAUDE_CALLBACK + '"],"client_id":"__proto__","token_endpoint_auth_method":"none"}',
  });
  assert.equal(response.status, 201);
  assert.match((await response.json()).client_id, /^[0-9a-f-]{36}$/);
});

test('one address being locked out does not lock out another', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();
  const { requestId } = await c.startSignIn(client.client_id);
  const from = (ip, password) =>
    fetch(`${c.base}/consent`, {
      method: 'POST',
      redirect: 'manual',
      headers: { 'content-type': 'application/x-www-form-urlencoded', 'x-forwarded-for': ip },
      body: new URLSearchParams({ request_id: requestId, password, totp: c.code(), action: 'approve' }).toString(),
    });
  for (let i = 0; i < 40; i += 1) await from('203.0.113.7', 'guess');
  assert.equal((await from('203.0.113.7', PASSWORD)).status, 429);
  assert.equal((await from('198.51.100.9', PASSWORD)).status, 302);
});

test('tokens are only issued for the MCP address, and only to Claude', async () => {
  const config = testConfig();
  const { provider } = createAuth(config, { log: () => {} });
  const res = { status: () => res, set: () => res, send: () => res };
  const who = client('owner', 1);
  await assert.rejects(
    provider.authorize(who, { redirectUri: 'https://evil.example.com/cb', codeChallenge: 'c' }, res),
    /redirect_uri not allowed/,
  );
  await assert.rejects(
    provider.authorize(who, { redirectUri: CLAUDE_CALLBACK, codeChallenge: 'c', resource: new URL(config.origin) }, res),
    /wrong resource/,
  );
});

test('a damaged state file stops the start', () => {
  const config = testConfig();
  fs.mkdirSync(config.stateDir, { recursive: true });
  for (const bad of ['null', '[]', '{"clients": 3}', '{']) {
    fs.writeFileSync(path.join(config.stateDir, 'oauth-state.json'), bad);
    assert.throws(() => createAuth(config), /state file|cannot read/, bad);
  }
});

test('five wrong tries lock the address out, even with the right password', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();
  const { requestId } = await c.startSignIn(client.client_id);
  for (let i = 0; i < 5; i += 1) await c.consent(requestId, { password: 'guess' });
  assert.equal((await c.consent(requestId)).status, 429);
});

test('deny sends Claude an access_denied error', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();
  const { requestId } = await c.startSignIn(client.client_id);
  const denied = await c.consent(requestId, { action: 'deny' });
  assert.equal(new URL(denied.headers.get('location')).searchParams.get('error'), 'access_denied');
});

test('refresh tokens rotate, and using one twice ends the session', async (t) => {
  const c = await startConnector(t);
  const { client, tokens } = await c.signIn();
  const refresh = (value) => c.token({ grant_type: 'refresh_token', client_id: client.client_id, refresh_token: value });

  const next = await (await refresh(tokens.refresh_token)).json();
  assert.notEqual(next.refresh_token, tokens.refresh_token);
  assert.equal((await c.rpc(next.access_token, 'tools/list')).status, 200);

  assert.equal((await refresh(tokens.refresh_token)).status, 400);
  assert.equal((await c.rpc(next.access_token, 'tools/list')).status, 401);
  assert.equal((await refresh(next.refresh_token)).status, 400);
});

test('access tokens expire', async (t) => {
  let time = Date.now();
  const c = await startConnector(t, { clock: () => time });
  const { tokens } = await c.signIn();
  time += 2 * 3600 * 1000;
  assert.equal((await c.rpc(tokens.access_token, 'tools/list')).status, 401);
});

const client = (id, issued) => ({ client_id: id, client_id_issued_at: issued, redirect_uris: [CLAUDE_CALLBACK] });

test('registrations survive a restart and odd ids match nothing', () => {
  const config = testConfig();
  createAuth(config, { log: () => {} }).provider.clientsStore.registerClient(client('owner', 1));
  const { provider } = createAuth(config, { log: () => {} });
  assert.ok(provider.clientsStore.getClient('owner'));
  assert.equal(provider.clientsStore.getClient('__proto__'), undefined);
});

test('flooding registration cannot sign the owner out, and a new password does', async (t) => {
  const c = await startConnector(t);
  const { client: owner, tokens } = await c.signIn();
  const auth = createAuth(c.config, { log: () => {} });
  for (let i = 0; i < 40; i += 1) auth.provider.clientsStore.registerClient(client(`flood-${i}`, 9_999_999_999 + i));
  assert.ok(auth.provider.clientsStore.getClient(owner.client_id), 'the signed-in client stays');
  assert.equal(auth.provider.clientsStore.getClient('flood-0'), undefined, 'idle clients are dropped');

  const changed = createAuth({ ...c.config, passwordHash: hashPassword('a different password') }, { log: () => {} });
  await assert.rejects(changed.provider.verifyAccessToken(tokens.access_token), /sign-in required/);
  await createAuth(c.config, { log: () => {} }).provider.verifyAccessToken(tokens.access_token);
});

test('guessing the authenticator code from many addresses is capped', async (t) => {
  const c = await startConnector(t);
  const client = await (await c.register()).json();
  const { requestId } = await c.startSignIn(client.client_id);
  const from = (ip, totp) =>
    fetch(`${c.base}/consent`, {
      method: 'POST',
      redirect: 'manual',
      headers: { 'content-type': 'application/x-www-form-urlencoded', 'x-forwarded-for': ip },
      body: new URLSearchParams({ request_id: requestId, password: PASSWORD, totp, action: 'approve' }).toString(),
    });
  for (let i = 0; i < 10; i += 1) assert.equal((await from(`203.0.113.${i}`, 'nope')).status, 200);
  assert.equal((await from('198.51.100.9', c.code())).status, 429);
});

const withHost = (base, host) =>
  new Promise((resolve, reject) => {
    http.get(`${base}/health`, { headers: { host } }, (res) => resolve((res.resume(), res.statusCode))).on('error', reject);
  });

test('requests under another name are turned away', async (t) => {
  const c = await startConnector(t);
  assert.equal(await withHost(c.base, 'rebind.attacker.example'), 421);
  assert.equal(await withHost(c.base, '127.0.0.1.attacker.example'), 421);
  assert.equal(await withHost(c.base, 'localhost:8790'), 200);
});

test('a runaway caller is slowed down', async (t) => {
  const c = await startConnector(t);
  const { tokens } = await c.signIn();
  for (let i = 0; i < 120; i += 1) assert.equal((await c.rpc(tokens.access_token, 'tools/list')).status, 200);
  assert.equal((await c.rpc(tokens.access_token, 'tools/list')).status, 429);
});
