import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import test from 'node:test';
import { loadConfig } from '../src/config.mjs';
import { createHost } from '../src/host.mjs';
import { base32Encode, hashPassword, totpAt, verifyPassword, verifyTotp } from '../src/secrets.mjs';
import { tempDir } from './helpers.mjs';

async function fixture(t, handler, mode = 0o600) {
  const tokenPath = path.join(tempDir(), 'operator-token');
  fs.writeFileSync(tokenPath, 'op-token-123\n', { mode });
  fs.chmodSync(tokenPath, mode);
  const seen = [];
  const server = http.createServer((req, res) => {
    seen.push({ url: req.url, authorization: req.headers.authorization });
    handler(req, res);
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  return { seen, host: createHost({ baseUrl: `http://127.0.0.1:${server.address().port}`, tokenPath }) };
}

const json = (res, status, body) => {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
};

test('the token goes to the host, and not on the public health check', async (t) => {
  const { host, seen } = await fixture(t, (_req, res) => json(res, 200, { ok: true }));
  await host.get('/harness/node', { query: { node_id: 'g/n' } });
  await host.get('/health', { auth: false });
  assert.deepEqual(seen, [
    { url: '/harness/node?node_id=g%2Fn', authorization: 'Bearer op-token-123' },
    { url: '/health', authorization: undefined },
  ]);
});

test('a refusal is passed on with the token removed', async (t) => {
  const { host } = await fixture(t, (_req, res) => json(res, 422, { ok: false, refused: 'bad move op-token-123' }));
  await assert.rejects(host.post('/harness/op', {}), (error) => {
    assert.match(error.message, /refused: bad move \[redacted\]/);
    return true;
  });
});

test('redirects are not followed', async (t) => {
  const { host, seen } = await fixture(t, (_req, res) => {
    res.writeHead(302, { location: 'http://example.com/' });
    res.end();
  });
  await assert.rejects(host.get('/tools'), /not reachable/);
  assert.equal(seen.length, 1);
});

test('a token file others can read is refused', async (t) => {
  const { host, seen } = await fixture(t, (_req, res) => json(res, 200, {}), 0o644);
  await assert.rejects(host.get('/tools'), /mode 600/);
  assert.equal(seen.length, 0);
});

test('settings refuse a remote host, plain http and unknown access', () => {
  const base = {
    PUBLIC_URL: 'https://cosmo.example.com',
    OWNER_PASSWORD_HASH: hashPassword('pw'),
    TOTP_SECRET: base32Encode(Buffer.alloc(20, 1)),
    OAUTH_CLIENT_ID: 'cosmo-test',
    OAUTH_CLIENT_SECRET: 's'.repeat(40),
  };
  assert.throws(() => loadConfig({ ...base, OAUTH_CLIENT_SECRET: 'short' }), /32 characters/);
  assert.throws(() => loadConfig({ ...base, TOTP_SECRET: 'not base32!' }), /base32/);
  assert.throws(() => loadConfig({ ...base, OWNER_PASSWORD_HASH: 'plaintext' }), /setup/);
  assert.equal(loadConfig(base).access, 'read');
  assert.throws(() => loadConfig({ ...base, COSMO_URL: 'http://10.0.0.5:4000' }), /loopback/);
  assert.throws(() => loadConfig({ ...base, PUBLIC_URL: 'http://cosmo.example.com' }), /https/);
  assert.throws(() => loadConfig({ ...base, COSMO_CONNECTOR_ACCESS: 'all' }), /one of/);
  assert.throws(() => loadConfig({ ...base, TOTP_SECRET: '' }), /TOTP_SECRET/);
  assert.throws(() => loadConfig({ ...base, PUBLIC_URL: 'http://127.0.0.1:1' }), /https/);
  for (const [name, value] of [['ACCESS_TOKEN_TTL_SECONDS', 'soon'], ['ACCESS_TOKEN_TTL_SECONDS', 'Infinity'], ['REFRESH_TOKEN_TTL_SECONDS', '-1'], ['PORT', '0']]) {
    assert.throws(() => loadConfig({ ...base, [name]: value }), new RegExp(name), `${name}=${value}`);
  }
});

test('password hashes and authenticator codes', async () => {
  const stored = hashPassword('pw');
  assert.ok(await verifyPassword('pw', stored));
  assert.ok(!(await verifyPassword('pW', stored)));
  // RFC 6238 test vector: the SHA-1 secret at T = 59 s.
  const secret = base32Encode(Buffer.from('12345678901234567890'));
  assert.equal(totpAt(secret, 1), '287082');
  assert.equal(verifyTotp(secret, '287082', 0, 59_000), 1);
  assert.equal(verifyTotp(secret, '287082', 1, 59_000), null);
});

test('a symlinked token file is refused', async (t) => {
  const { seen } = await fixture(t, (_req, res) => json(res, 200, {}));
  const dir = tempDir();
  fs.writeFileSync(path.join(dir, 'real'), 'x', { mode: 0o600 });
  fs.symlinkSync(path.join(dir, 'real'), path.join(dir, 'link'));
  const host = createHost({ baseUrl: 'http://127.0.0.1:9', tokenPath: path.join(dir, 'link') });
  await assert.rejects(host.get('/tools'), /regular file/);
  assert.equal(seen.length, 0);
});

test('a path cannot point the client at another host', async (t) => {
  const { host, seen } = await fixture(t, (_req, res) => json(res, 200, {}));
  await assert.rejects(host.get('//example.com/x'), /refusing to leave/);
  assert.equal(seen.length, 0);
});

test('an answer over the size cap is refused and the connection is dropped', async (t) => {
  let closed;
  const dropped = new Promise((resolve) => (closed = resolve));
  const { host } = await fixture(t, (_req, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    const chunk = Buffer.alloc(64 * 1024, 'x');
    const pump = () => {
      while (!res.destroyed && res.write(chunk));
    };
    res.on('drain', pump);
    res.on('close', closed);
    pump();
  });
  await assert.rejects(host.get('/skills'), /too large/);
  await dropped;
});

test('the password hash survives being sourced by a shell', () => {
  const stored = hashPassword('pw');
  const read = execFileSync('sh', ['-c', `HASH=${stored}; printf %s "$HASH"`], { encoding: 'utf8' });
  assert.equal(read, stored);
});

test('a token that straddles the cut is still removed', async (t) => {
  const { host } = await fixture(t, (_req, res) => json(res, 422, { ok: false, refused: `${'x'.repeat(1985)}op-token-123` }));
  await assert.rejects(host.post('/harness/op', {}), (error) => {
    assert.ok(!error.message.includes('op-tok'), error.message.slice(-60));
    return true;
  });
});
