#!/usr/bin/env node
// Make the owner's sign-in secrets and the queue token. Run it yourself: the password and the
// authenticator secret are printed once, to your terminal, and nowhere else.
//   node bin/setup.mjs https://cosmo.example.com [env-file]
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { base32Encode, hashPassword, randomToken } from '../src/secrets.mjs';

const [publicUrl, target = path.join(os.homedir(), '.omega-host', 'duet-connector.env')] = process.argv.slice(2);
let url;
try {
  url = new URL(publicUrl);
} catch {
  url = null;
}
if (!url || url.protocol !== 'https:' || url.pathname !== '/') {
  console.error('usage: node bin/setup.mjs https://cosmo.example.com [env-file]');
  process.exit(2);
}

const password = randomToken(24);
const totpSecret = base32Encode(crypto.randomBytes(20));
const clientId = `cosmo-${randomToken(12)}`;
const clientSecret = randomToken(32);
const lines = [
  `PUBLIC_URL=${url.origin}`,
  `OWNER_PASSWORD_HASH=${hashPassword(password)}`,
  `TOTP_SECRET=${totpSecret}`,
  `OAUTH_CLIENT_ID=${clientId}`,
  `OAUTH_CLIENT_SECRET=${clientSecret}`,
  '# work: offer the host tools that change things too. read: only the ones that read.',
  '# The host still decides what exists for this connector (COSMO_CONNECTOR_ALLOW).',
  'COSMO_CONNECTOR_ACCESS=work',
  '',
].join('\n');

fs.mkdirSync(path.dirname(target), { recursive: true, mode: 0o700 });
try {
  fs.writeFileSync(target, lines, { mode: 0o600, flag: 'wx' });
} catch (error) {
  if (error.code !== 'EEXIST') throw error;
  console.error(`${target} already exists. Delete it first if you want new secrets.`);
  process.exit(1);
}

// Cosmo's side of the queue reads this file; keep one that is already there.
const queueToken = path.join(os.homedir(), '.omega-host', 'duet-queue-token');
fs.mkdirSync(path.dirname(queueToken), { recursive: true, mode: 0o700 });
try {
  fs.writeFileSync(queueToken, `${randomToken(32)}\n`, { mode: 0o600, flag: 'wx' });
} catch (error) {
  if (error.code !== 'EEXIST') throw error;
}

const label = encodeURIComponent(`Cosmo connector:${url.host}`);
console.log(`Wrote ${target}

Save these now. They are not shown again.

  OAuth client ID:       ${clientId}
  OAuth client secret:   ${clientSecret}
  Owner password:        ${password}
  Authenticator secret:  ${totpSecret}
  Authenticator link:    otpauth://totp/${label}?secret=${totpSecret}&issuer=Cosmo
`);
