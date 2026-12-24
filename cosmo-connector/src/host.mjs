// The only door to the Cosmo host: loopback HTTP with the operator token.
import fs from 'node:fs/promises';

const MAX_RESPONSE_BYTES = 2_000_000;

export class HostError extends Error {
  constructor(message, status) {
    super(message);
    this.name = 'HostError';
    this.status = status;
  }
}

// Same rule as the host's own plug: a regular file nobody else can read.
async function readToken(tokenPath) {
  let stat;
  try {
    stat = await fs.lstat(tokenPath);
  } catch {
    throw new HostError('the Cosmo operator token file is missing on the server');
  }
  if (!stat.isFile() || (stat.mode & 0o077) !== 0) {
    throw new HostError('the Cosmo operator token file must be a regular file with mode 600');
  }
  const token = (await fs.readFile(tokenPath, 'utf8')).trim();
  if (!token) throw new HostError('the Cosmo operator token file is empty');
  return token;
}

async function readCapped(response) {
  const chunks = [];
  let size = 0;
  for await (const chunk of response.body ?? []) {
    size += chunk.length;
    if (size > MAX_RESPONSE_BYTES) throw new HostError('the Cosmo host answer was too large', response.status);
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

export function createHost({ baseUrl, tokenPath, timeoutMs = 60_000, fetchImpl = fetch }) {
  async function request(method, pathname, { query, body, auth = true, timeout = timeoutMs } = {}) {
    const url = new URL(pathname, baseUrl);
    for (const [key, value] of Object.entries(query ?? {})) {
      if (value !== undefined && value !== '') url.searchParams.set(key, String(value));
    }
    const headers = { accept: 'application/json' };
    const token = auth ? await readToken(tokenPath) : null;
    if (token) headers.authorization = `Bearer ${token}`;
    if (body !== undefined) headers['content-type'] = 'application/json';
    const redact = (text) => (token ? text.replaceAll(token, '[redacted]') : text);

    let response;
    let text;
    try {
      response = await fetchImpl(url, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        redirect: 'error',
        signal: AbortSignal.timeout(timeout),
      });
      text = await readCapped(response);
    } catch (error) {
      if (error instanceof HostError) throw error;
      const why = error?.name === 'TimeoutError' ? 'did not answer in time' : 'is not reachable';
      throw new HostError(`the Cosmo host ${why} (${url.pathname})`);
    }

    let data;
    try {
      data = JSON.parse(text);
    } catch {
      throw new HostError(`the Cosmo host answered ${response.status} without JSON (${url.pathname})`, response.status);
    }
    if (!response.ok || data?.ok === false) {
      const detail = data?.refused ? `refused: ${data.refused}` : JSON.stringify(data?.error ?? data);
      throw new HostError(redact(`Cosmo host ${response.status}: ${detail.slice(0, 2000)}`), response.status);
    }
    return data;
  }

  return {
    get: (pathname, options) => request('GET', pathname, options),
    post: (pathname, body, options) => request('POST', pathname, { ...options, body }),
  };
}
