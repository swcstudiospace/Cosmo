# The Session Provider

`session-provider/` is the estate's Session Provider: the component that
lets Cosmo originate work into Muse sessions. Muse is the provider of the
session itself (Provider-in-Reverse) — the provider component is the seam,
not the worker: it holds work orders store-and-forward until a session
claims them, and carries results back. Execution happens in the Muse
session, on Muse's tokens; the bridge does not do the work.

## Shape

The component is a Python package, `muse_session_provider`
(`session-provider/src/`), with its own test suite
(`session-provider/tests/`) and CI workflow. Its contracts are the
specification of record:

- `contracts/SEAT-CONTRACT.md` — the seat contract: what a session taking
  work through the seam may expect and must honour;
- `contracts/CONFORMANCE.md` — the conformance statement;
- `contracts/provider-manifest.json` — the machine-readable manifest:
  capabilities, events, blocked surfaces, health, ownership;
- `contracts/assembled-logic/` — the assembled seat logic, a pinned
  vendored copy (its provenance file says from where; the live prompt
  sources are the host's carried skills, not this copy).

The provider speaks in typed refusals: a request it cannot serve is refused
with a named class rather than failing loosely, and surfaces the manifest
marks blocked stay blocked.

## Data

The provider's bridge state lives in the `kanbanos_bridge` database (the
`KBRIDGE_DB_NAME` environment variable overrides the name) — the same
Databend database that holds Cosmo's ledger family, which is what makes the
host's dispatch records and the provider's queue two views of one record.
Origination events travel the `KANBANOS_BRIDGE` JetStream stream's `kb.>`
subject space (see [The dataplane](dataplane.md)).

## Deployment

`session-provider/deploy/` carries the component's own deployment:
`harness-kanbanos-bridge.service` (its systemd unit),
`install-and-start.sh`, `bridge.env.example`, and `RESTORE.md` — the
restore procedure, which is the document to follow after any bridge fall:
the unit file on the running machine is checked against the source unit in
this directory, and reinstalled from it if it has been wiped.

## The host side

From the host, the seam is two things: `CosmoHost.SessionProvider` (the
client binding) and the `dispatch` tool on the kept surface (see
[Tools and skills](tools-and-skills.md)) — in-flight bound 3,
idempotency-deduplicated, store-and-forward. A dispatched work order is a
record before it is a delivery: if no session ever claims it, the record
still says exactly that.

## Grok Bot Session Provider (alongside Muse)

A second Session Provider — `grokbot_session_provider`
(`session-provider/src/grokbot_session_provider/`) — sits alongside Muse so
work orders can route to either provider without changing Muse. Unnamed work
orders continue to route to Muse by default.

### Choosing a provider per work order

- **Agent sessions (`POST /agent/sessions`)**: pass `"provider": "grokbot"`
  (or omit / pass `"muse"` for Muse).
- **Dispatch-wait (`POST /dispatch-wait`)**: pass `"provider": "grokbot"`
  (or omit / pass `"muse"` for Muse).
- **Host Elixir seam (`CosmoHost.SessionProvider`)**: pass
  `provider: :grokbot` to `submit/2`, `fetch/2`, `fetch_events/2`, or
  `hello/2`. Omitting `:provider` routes to Muse.

### Host configuration (mode-0600 files & env)

The Grok Bot provider binds loopback only (`127.0.0.1:18744` by default) and
refuses group/other-readable secret files (must be `chmod 0600`). Never
commit or log secret values.

Default directory: `~/.omega-host/grokbot-provider/` (override with
`GROKBOT_PROVIDER_RUN_DIR`):

| File / Env | Purpose |
| --- | --- |
| `bridge-token` (`GROKBOT_BRIDGE_TOKEN_PATH`) | Bearer token for Cosmo host -> provider calls |
| `return-token` (`GROKBOT_RETURN_TOKEN_PATH`) | Bearer token for Grok Bot SSH return calls |
| `webhook-url` (`GROKBOT_WEBHOOK_URL_PATH` / `GROKBOT_WEBHOOK_URL`) | Outbound `https://` Grok Bot webhook URL |
| `webhook-secret` (`GROKBOT_WEBHOOK_SECRET_PATH` / `GROKBOT_WEBHOOK_SECRET`) | Shared HMAC-SHA256 signing secret |
| `GROKBOT_BRIDGE_URL` (host env) | Loopback URL Cosmo polls (default `http://127.0.0.1:18744`) |
| `GROKBOT_PROVIDER_PORT` (provider env) | Loopback listen port (default `18744`) |

If `webhook-url` or `webhook-secret` is missing, empty, or has loose
permissions, `POST /dispatch` fails immediately with HTTP `422` and
`error_code: "WEBHOOK_UNCONFIGURED"` (`transient: false`) so the host records
a clear, non-transient failure instead of retrying indefinitely.

Start the service locally on the host:

```sh
PYTHONPATH=session-provider/src python3 -m grokbot_session_provider.server
```

### Outbound webhook payload and signature

Each accepted work order is delivered as an `HTTPS POST` with:

- Header `X-Cosmo-Signature-256: sha256=<hex>` — HMAC-SHA256 computed over
  the exact raw UTF-8 JSON request body bytes using `webhook-secret`.
- Header `X-Cosmo-Delivery-Id: <dispatch_id>`
- Header `X-Cosmo-Timestamp: <unix_seconds>`

Payload shape:

```json
{
  "arguments": {
    "prompt": "Summarise kernel/",
    "reason": "Cosmo agent turn",
    "tier": "ember",
    "title": "cosmo agent agt-... turn 1"
  },
  "caller": {"harness": "omega-host-phoenix"},
  "contract_version": "1.0.0",
  "correlation_id": "corr-omega-host-...",
  "created_at": "2026-12-29T04:00:00Z",
  "dispatch_id": "gb-dsp-...",
  "idempotency_key": "idem-omega-host-...",
  "plugin_id": "grokbot-session-provider",
  "provider": "grokbot",
  "tool": "session.dispatch"
}
```

Duplicate `idempotency_key` submissions return HTTP `200` with
`duplicate: true` and never re-fire the webhook. Transient outbound failures
(network errors, HTTP `429`, HTTP `5xx`) retry with exponential backoff.

### Loopback return path (over SSH)

Grok Bot posts updates back over SSH to the host's loopback provider using
`session-provider/tools/grokbot_return.py` (which reads `return-token` locally
on the host, never from CLI arguments):

```sh
# Progress update (transitions queued -> running)
python3 session-provider/tools/grokbot_return.py progress <dispatch_id> --text "Inspecting kernel/"

# Final result (transitions -> completed; supports --stdin for large bodies)
printf '%s' "Summary..." | python3 session-provider/tools/grokbot_return.py complete <dispatch_id> --stdin

# Failure (add --transient if retryable by Cosmo)
python3 session-provider/tools/grokbot_return.py fail <dispatch_id> --code EXECUTION_FAILED --detail "reason"

# Operator question (transitions -> waiting_hitl)
python3 session-provider/tools/grokbot_return.py question <dispatch_id> --question "Proceed?" --choice yes --choice no
```

Equivalent loopback HTTP routes (authenticated with `Authorization: Bearer <return-token>`):
`POST /dispatch/<id>/progress`, `POST /dispatch/<id>/complete`,
`POST /dispatch/<id>/fail`, `POST /dispatch/<id>/question`.
