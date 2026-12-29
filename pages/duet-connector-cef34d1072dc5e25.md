<!-- openwiki:v1 {"module":"duet-connector","sourcesHash":"9d0b5a32d47b0618e04a79b26a472aee1c13ae034cd86d00335506a0467d9a51","sourceSha":"4123379f5186b1eb3bee9ae1f42a788db6c9c292","sources":["duet-connector/bin/queue.mjs","duet-connector/bin/setup.mjs","duet-connector/deploy/install.sh","duet-connector/src/app.mjs","duet-connector/src/auth.mjs","duet-connector/src/bridge.mjs","duet-connector/src/catalogue.mjs","duet-connector/src/config.mjs","duet-connector/src/host.mjs","duet-connector/src/queue.mjs","duet-connector/src/secrets.mjs","duet-connector/src/server.mjs","duet-connector/src/tools.mjs","duet-connector/src/wake.mjs"]} -->
# duet-connector

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a single-owner connector that exposes the Cosmo host and its work-order queue to Claude through an OAuth-protected MCP endpoint, while accepting dispatches from Cosmo over loopback.

## Interface

- `src/server.mjs` is the entry point: it calls `loadConfig()` from `src/config.mjs`, `createQueue()` from `src/queue.mjs`, `createWake()` from `src/wake.mjs`, `createApp()` from `src/app.mjs`, and `createBridge()` from `src/bridge.mjs`, listening on `config.port` and `config.queuePort` on `127.0.0.1`.
- `src/app.mjs` exports `createApp(config, {host, auth, queue, log})`; it builds the Express app, mounts the SDK auth router and `consentRouter`, serves `GET /health`, and handles `POST /mcp` with a fresh `McpServer` per request. `GET`/`DELETE /mcp` return 405.
- `src/auth.mjs` exports `SCOPE` (`'cosmo'`) and `createAuth(config, {now, log, maxChecks, maxAddresses})`, returning `{provider, consentRouter}` used by `src/app.mjs` and the SDK.
- `src/host.mjs` exports `HostError`, `readToken(tokenPath, label)`, and `createHost({baseUrl, tokenPath, timeoutMs, fetchImpl})` returning `{get, post}`; called by `src/app.mjs`, `src/bridge.mjs`, `src/wake.mjs`, and `bin/queue.mjs`.
- `src/queue.mjs` exports `CLOSED`, `LIMITS`, `QueueError`, and `createQueue({file, now, limits})` returning `add`, `list`, `get`, `events`, `claim`, `report`, `complete`, `answer`, `woke`, `cancel`; called by `src/tools.mjs`, `src/bridge.mjs`, and `src/wake.mjs`.
- `src/tools.mjs` exports `gateState()` and `registerTools(server, {host, queue, soulPath, skillsManifestPath, access, gates})`, registering `cosmo_soul`, `cosmo_status`, `cosmo_tools`, `skills_list`, `skill_read`, `cosmo_read`, conditionally `cosmo_act`, and `work_list`, `work_claim`, `work_report`, `work_complete`.
- `src/catalogue.mjs` exports frozen `CATALOGUE` and `describe(name)`; `src/secrets.mjs` exports `randomToken`, `sha256`, `hashPassword`, `verifyPassword`, `base32Encode`, `base32Decode`, `totpAt`, `verifyTotp`; `src/config.mjs` exports `CLAUDE_CALLBACK`, `ACCESS_MODES`, `loadConfig`; `src/wake.mjs` exports `FIRE_LIMITS` and `createWake`.
- `bin/queue.mjs` maps `add|list|show|answer|cancel` to `POST/GET /dispatch` calls; `bin/setup.mjs` writes the env file and queue token; `deploy/install.sh` takes a domain name and installs the service.

## Contracts

- `src/config.mjs` rejects a non-HTTPS `PUBLIC_URL` (except loopback with `ALLOW_HTTP_FOR_TESTING=1`), a non-loopback `COSMO_URL`, an `access` outside `read|work`, malformed `OWNER_PASSWORD_HASH`/`TOTP_SECRET`, a short `OAUTH_CLIENT_SECRET`, and out-of-range integer settings, by throwing.
- `src/host.mjs`: `readToken` opens with `O_NOFOLLOW`, requires a regular file with no group/other permission bits, and rejects empty files; `createHost` refuses URLs whose origin differs from `baseUrl`, caps response bodies at 2,000,000 bytes, and strips the token from error text before truncating it.
- `src/auth.mjs` stores only `sha256` hashes of access/refresh tokens, deletes expired records on `save()`, writes via a `0o600` temp file with `fsync` and rename plus directory `fsync`, and throws if the state file fails shape checks. A changed password hash returns fresh tables while preserving `lastTotpStep`. Reusing a spent refresh token revokes its whole `family`. `verifyTotp` accepts steps `current-1..current+1` only when `step > lastStep`. The consent flow requires a valid HMAC-sealed `request_id`, enforces per-address and global failure limits, and caps concurrent password checks. Authorization rejects redirect URIs outside `config.redirectUris` and resources other than `config.mcpUrl`.
- `src/queue.mjs` mutates a `structuredClone` of orders, reapplies lease expiry, prunes closed orders beyond `closedKept`, serialises, and writes via `.next` file with `fsync` and rename before swapping in-memory state. `add` requires a non-empty prompt within `promptBytes` and an `idempotency_key` of 1-200 chars, returns the existing order for a repeated key, and rejects when open orders reach `open`. `claim` rejects non-`queued` orders and when leased orders reach `active`. `held` compares claims with `timingSafeEqual` and rejects closed orders. `answer` requires status `waiting_hitl` and resets `attempts`, `wakes`, and claim/lease. `LIMITS` fixes `open:20`, `active:3`, `leaseMs` of 2 hours, `attempts:3`, `events:500`, `closedKept:200`.
- `src/app.mjs` rejects hosts other than the configured origin host or a loopback literal with 421, and applies one shared 120-per-minute window on `POST /mcp` returning 429. Its error handler maps 4xx statuses through and otherwise returns `server_error` without the underlying message.
- `src/bridge.mjs` applies the same loopback host check, compares SHA-256 digests of the bearer token with `timingSafeEqual` returning 401, returns 503 when the token cannot be read, and rejects any `tool` other than `session.dispatch` with 400. `QueueError` instances map to their `status`; other 4xx become `invalid_request`, the rest 500.
- `src/tools.mjs`: `describe` returns `act` for unlisted host tools. `cosmo_read` rejects non-`read` kinds; `cosmo_act` (only registered when `access === 'work'`) rejects `approval` and `read` kinds. Both reject an `approved` argument. `qua_gates_run` is serialised through the shared `gates.running` flag. `work_claim` reads the soul file before claiming.
- `src/wake.mjs`: `sweep` is a no-op without a URL, chains calls onto one promise, skips orders with `wakes >= tries` (3) or woken within `retryMs` (15 min), caps fires at 30 per rolling hour, and records `woke` before firing.

## Connections

All state is local files: `oauth-state.json` and `queue.json` under `config.stateDir`, token files defaulting under `~/.omega-host/`, `SOUL.md`, and the skills manifest from the release directory. Runtime dependencies shown are `express`, `zod`, and `@​modelcontextprotocol/sdk` (`McpServer`, `StreamableHTTPServerTransport`, `mcpAuthRouter`, `requireBearerAuth`, OAuth error classes). The host is reached only at the loopback `cosmoUrl` with the connector token; `src/wake.mjs` POSTs to `config.fireUrl` with the trigger token. `deploy/install.sh` requires root via `sudo`, Node 22+, `npm`, `nginx`, `certbot`, a DNS A record, and an existing connector token, and drives `bin/setup.mjs`, `systemd`, and `nginx`.

## Review notes

- Check any change to `CATALOGUE` kinds or the `describe` default, since that decides what `cosmo_read`/`cosmo_act` will run.
- Check token-file paths, mode checks in `readToken`, and the host-header and loopback checks in `src/app.mjs` and `src/bridge.mjs` together; weakening one widens the reachable surface.
- Check queue persistence ordering in `change`/`store` and the `save()` pruning in `src/auth.mjs`; in-memory state must not advance before the write succeeds.
- Check claim, lease, and `attempts` handling across `claim`, `report`, `answer`, and `reapLeases`, and that `summary` still strips `claim`, `prompt`, `events`, and `idempotency_key`.
- Check that error responses in `src/app.mjs`, `src/bridge.mjs`, and `src/host.mjs` still avoid echoing parser errors, internal messages, or token material.
- Check `deploy/install.sh` and `bin/setup.mjs` write modes (`0o700` directories, `0o600` files, `wx` flag) and that existing env and queue-token files are preserved on re-run.

<!-- openwiki:generated -->

## Files

- `duet-connector/bin/queue.mjs`
- `duet-connector/bin/setup.mjs`
- `duet-connector/deploy/install.sh`
- `duet-connector/src/app.mjs`
- `duet-connector/src/auth.mjs`
- `duet-connector/src/bridge.mjs`
- `duet-connector/src/catalogue.mjs`
- `duet-connector/src/config.mjs`
- `duet-connector/src/host.mjs`
- `duet-connector/src/queue.mjs`
- `duet-connector/src/secrets.mjs`
- `duet-connector/src/server.mjs`
- `duet-connector/src/tools.mjs`
- `duet-connector/src/wake.mjs`
