# Operations

## The gates

Three gates are served on the kept tool surface and are the estate's
standing quality checks:

- `qua_gates_run` — the full gate suite: the host's `mix test` and the
  Rust crates' cargo tests (executor, kernel, trading), reported per leg
  with exit codes and named failures. A red leg is a finding, not a
  rounding error: it is fixed by the lane that owns the code or recorded
  as standing, never silently carried.
- `qua_secret_scan` — a secret-shape scan over the host's source roots.
- `qua_supply_chain_check` — lockfile discipline: `mix.lock` and
  `Cargo.lock` present, nothing unpinned.

Locally, the same posture is `mix precommit` (compile with warnings as
errors, unused-dependency check, format, test). CI runs the repository's
workflows: the host suite, the Bazel build, kernel conformance, the
session-provider suite, and Muse Code Review. Per
CONTRIBUTING.md, the merge bar is a genuine 5/5
confidence score with all-green CI, or a recorded owner ruling — and a
branch push, a PR, a merge and a deployment are four different outcomes,
each reported only when it has actually happened through its gate.

## Receipts and telemetry

Every tool invocation writes invocation telemetry before it returns, and
every state-changing act of consequence writes a ledger receipt (see
[The dataplane](dataplane.md)). `lead_receipt_check` reads the ledger back;
the desk reads (`lead_roster_status`, `lead_doctor`, `lead_brief`) report
the host's own state from the same record. When a number matters, it comes
from the ledger or from a live probe — never from memory of an earlier
reading.

## Health and recovery

- `GET /health` is the host's truth about itself: status plus whether the
  native layer loaded. The watchdog (see [Deployment](deployment.md))
  restarts the service after three consecutive failed probes.
- A release that fails its health gate rolls back automatically
  (`deploy/release.sh`). The previous release remains on disk under
  `/data/opt/cosmo-host/releases/`.
- The Session Provider's restore procedure is
  `session-provider/deploy/RESTORE.md`; after any bridge fall, the running
  unit is checked against the source unit in that directory and reinstalled
  from it if wiped.
- The reconciler's report is the standing check on the continuum's three
  views of the truth (ledger, flow, snapshots): divergence appears as a
  held graph with the discrepancy named, and is worked as a finding until
  the views agree again.

## Operator routes

Every route below needs the operator bearer token (`mix cosmo.operator_token`),
except `GET /health`, `GET /ready` and the signed `/hooks/*`. Session ids look
like `agt-<16 hex>`. A refusal is `{"ok": false, "error": …}`; 503 means nothing
was decided, so try again. While some journals cannot be read, the listings
answer 503 and still carry what they could list.

| Route | What it does |
| --- | --- |
| `GET /health` | host status and whether the native layer loaded (public) |
| `GET /ready` | one word per dependency, the agent engine, journal and turn core included; 503 if any is `down` (public) |
| `GET /metrics` | Prometheus metrics, including `cosmo_agent_sessions_attention` by kind |

### Sessions

| Route | What it does |
| --- | --- |
| `GET /agent/sessions` | list sessions; `?link=github:owner/repo#12` (or `plane:KEY-1`, `board:42`) filters by work link |
| `POST /agent/sessions` | open a session (`title`, `provider`, `links`, all optional). With exactly one link, returns the session already serving that work, revived, else opens a new one; `seed` is the first input of a new one |
| `POST /agent/sessions/:id/links` | link a session to more work |
| `GET /agent/sessions/:id` | state, why it is stalled or held, pending approvals and questions, links |
| `GET /agent/sessions/:id/transcript` | the transcript, with secrets masked. Reading does not resume a stopped session |
| `GET /agent/sessions/:id/trace` | recent spans |
| `POST /agent/sessions/:id/input` | queue `content` (`lane`: `steering`, `aside`, `follow_up` (default), `continuation`). A repeat with the same `Idempotency-Key` header is recorded once |
| `DELETE /agent/sessions/:id/inputs/:input_id` | withdraw a queued input; if the running turn holds it, the turn is cancelled |
| `POST /agent/sessions/:id/approvals/:call_id` | answer an approval (`approved`: true or false) |
| `POST /agent/sessions/:id/questions/:qid` | answer a question (`answer`) |
| `POST /agent/sessions/:id/mode` | `execute` or the read-only `plan` (`mode`) |
| `POST /agent/sessions/:id/provider` | move to `muse` or `grokbot` (`provider`); a parked turn asks it at once |
| `POST /agent/sessions/:id/cancel` | end the running turn; queued inputs stay |
| `POST /agent/sessions/:id/retry` | take up a failed or refused turn, or queued inputs that did not start |
| `POST /agent/sessions/:id/halt` | end the turn and start nothing until resumed, across restarts (`drop_queued`: true withdraws the queue) |
| `POST /agent/sessions/:id/resume` | lift a halt |

A link names a `system` (`github`, `plane`, `board`) and either a `key` or the
`repo` with a `pr`, `issue` or `branch` (GitHub), or the `issue` (Plane).

### When sessions are stuck

| Route | What it does |
| --- | --- |
| `GET /agent/attention` | everything waiting on a person: approvals, questions, failed providers, `needs_user`, held, given-up and unreadable sessions |
| `GET /agent/approvals` | the pending approvals; only a session's first is answerable |
| `POST /agent/sessions/:id/revive` | restart a given-up, held or interrupted session (`abandon_turn`: true ends the unfinished turn instead of replaying it) |
| `POST /agent/sessions/revive` | revive in the background: `{"ids": […]}` or `{"state": "held"}` / `{"state": "gave_up"}` |
| `POST /agent/sessions/:id/repair` | repair a corrupt journal. A copy is kept, the entries after the damage are dropped (or restored from the ledger copy) and the session is left given up, so nothing runs until you revive it |

Set `COSMO_ALERT_WEBHOOK_URL` to be told: the host posts
`{session_id, kind, reason}` when a session is given up, or is still held or
waiting for an approval or an answer after five minutes.

### Schedules and goals

| Route | What it does |
| --- | --- |
| `GET /agent/schedules` (`?session_id=`) | list schedules |
| `POST /agent/schedules` | `session_id`, `prompt` and `every_seconds` (60 or more) or `at` (ISO 8601 UTC) |
| `POST /agent/schedules/:id/pause`, `…/resume`, `DELETE /agent/schedules/:id` | pause, resume, remove |
| `PUT`, `GET`, `DELETE /agent/sessions/:id/goal` | set (`goal`, `max_turns` 1–100), read or clear a standing goal |

Schedules and goals survive restarts and failed turns.

### Work orders, board and the rest

| Route | What it does |
| --- | --- |
| `GET /dispatches`, `POST /dispatches/:id/cancel` | the work orders in flight; cancel one (`reason`). One that is silent too long (queued or waiting on a person 24 h, claimed 2 h, running 6 h) is closed as failed when it would block a new one |
| `POST /dispatch-wait`, `GET /dispatch-wait` | send a prompt and wait on it; read the wait |
| `POST /board/tasks/:id/replies` | reply on a board task; `delivered_to` names the linked session that receives it |
| `GET /tools`, `POST /tools/run`, `GET /skills`, `GET /skills/*name` | the kept tools and skills |
| `POST /workpool/{open,claim,block,release,complete}` | Swarm workpools |
| `POST /harness/op`, `POST /harness/gate-answer`, `GET /harness/{graphs,node,receipts,health}` | continuum operations and gate answers |
| `POST /continuum/{seed-receipt,drive,reconcile}`, `GET /continuum/{node,board}` | evidence receipts, scenarios, reconciliation, the held board |
| `GET /connections`, `POST /connections/{probe,kill}` | connection status, live probes, supervision kill test |
| `/console`, `/console/agents`, `/console/approvals`, … | the same in the browser (HTTP Basic) |

## Restarts

A stop drains first: nothing new starts and running tool calls are waited for, up
to `COSMO_DRAIN_MS`. What is still running is recovered as interrupted, not
failed. Background jobs lost to a restart are reported to their session. Model
requests beyond three per provider wait in line. Sessions that were not resumed
automatically show up in `/agent/attention`.

### Nomad

The Nomad deployment runs beside the host unit. Its agent is
`cosmo-nomad.service` at `http://127.0.0.1:5646` (RPC and serf on 5647/5648,
config in `/etc/cosmo-nomad.d`, data in `/var/lib/cosmo-nomad`); Wanda's agent
on 4646–4648 is untouched. The jobs are `cosmo-databend`, `cosmo-iceberg`,
`cosmo-nats` (the cluster NATS JetStream job, client port `4222`, monitor
`8222`) and `cosmo-host` (the Kata Ubuntu VM). Cosmo's event flow remains
Gnat/JetStream (`Continuum.Flow`), and the existing
`omega-plane-nats.service` on `127.0.0.1:4422` is untouched. Inside the VM
the host listens on `127.0.0.1:4000` and is reached over Tailscale;
health checks are `GET /health` (`"status":"ok"` and `"native":"loaded"`) and
`GET /ready` (one entry per dependency, 503 if any is `down`), as for the
host unit. See the [Nomad runbook](runbook-nomad.md) for install, cutover and
rollback.

Tool output streams live on `CosmoHost.Agent.ToolStream` over the PubSub
topics `tool_stream:<session_id>:<call_id>` (and `tool_stream:<session_id>`
for all of a session's calls). Chunks are redacted before they are
broadcast or stored, bounded to 16 KiB each and 4 MiB per call, with the
last 256 chunks kept as a bounded replay buffer; the session's tool-stream
SSE/replay route serves live chunks and replays the buffer after a
reconnect. Streaming is off unless `COSMO_TOOL_STREAM=on`.

## Board writes

`COSMO_BOARD_CANONICAL=host` makes the host's board writable; mirror imports
then refuse (`host_is_canonical`). Switching is an operator cutover decision.
Clients retry a creating board write with the same `Idempotency-Key` header;
the write lock is per node.

## Configuration discipline

Secrets live in the host environment or in mode-0600 files beside it —
never in the repository, never in a receipt, never in an example. The
connector allowlist (`COSMO_CONNECTOR_ALLOW`) is configuration, reviewed
like code: widening the served surface is a decision, recorded where it is
made.
