# Substrate Leverage Census — Wave 1

Census of Substrate's eight resources, taken 2026-12-19T23:01–23:06Z
(2026-12-20 10:01–10:06 AEDT) through existing read surfaces only. No
writes, no restarts, no configuration changes were made anywhere. Every
verdict rests on two independent reads, or one read plus a cross-check
against Substrate's own records (`fabric_status`, `warehouse_status`,
`warehouse_coverage`).

Two Databends appear in this document and are never interchangeable:

- **Substrate Databend** — the VPS production warehouse
  (`substrate-prod-databend` container, database `substrate_warehouse`,
  Databend Query v1.2.881).
- **Omega Prime's local Databend** — the local data plane on this machine
  (v1.2.969-nightly under `~/workspace/harness/databend/`). It is a
  baseline record only in this census; nothing in the leverage programme
  writes to, reconfigures, or migrates it.

Verdict taxonomy (exact): `reachable-and-answering`,
`reachable-but-empty`, `unreachable (named cause)`,
`not_configured (no existing surface)`, `unknown`.

## Summary

| # | Resource | Verdict | Omega Prime reach today |
| --- | --- | --- | --- |
| 1 | Solana devnet ledgering | not_configured (no existing surface) | (c) neither |
| 2 | Substrate Databend (VPS) | reachable-and-answering | (a) connector only |
| 3 | TimescaleDB | reachable-and-answering | (a) connector only (indirect) |
| 4 | GreptimeDB | reachable-and-answering | (a) connector only (indirect) |
| 5 | DragonflyDB | reachable-and-answering | (a) connector only (indirect) |
| 6 | Anda Brain | reachable-and-answering | (a) connector only (indirect) |
| 7 | Hindsight | reachable-and-answering (degraded recall path) | (a) connector, (b) host client + memory layer |
| 8 | LightRAG | reachable-but-empty | (a) connector only |

Reach key: (a) the `custom.substrate` connector directly, (b) the Omega
Prime host's existing substrate client/tools, (c) neither.

## The existing surfaces

### Connector roster (the live contract)

`list-tools` against production substrate-mcp returned **97 tools**
(evidence `01-substrate-list-tools.json`). No tool in the roster is named
for solana, ledger, anchor, databend, bendsql, timescale, greptime,
dragonfly, or anda. Those resources are reached through aggregate
surfaces:

- `warehouse_status`, `warehouse_search`, `warehouse_coverage` —
  Substrate Databend.
- `fabric_status`, `fabric_optimize`, `fabric_compliance` — the fabric
  health plane reporting dragonfly, timescaledb-index, greptime,
  lightrag, hindsight, anda, and databend probe states.
- `memory_brief`, `memory_search`, `memory_recall`, `memory_pending`,
  `memory_verify`, `memory_provenance`, `session_context` — Hindsight
  (with a LightRAG-derived bank inside `memory_search` results).
- `docs_lightrag_query`, `docs_rag_state`, `corpus_status`,
  `corpus_graphs`, `corpus_similar`, `corpus_history`, `corpus_rollups`,
  `docs_search`, `docs_ingest`, `corpus_ingest` — LightRAG and the docs
  corpus.
- `events_query`, `events_verify`, `checkpoint_verify`,
  `session_checkpoint` — the substrate event ledger (hash-chained;
  not the Solana ledger).

### Omega Prime host client layer (on `origin/main`)

`omega_prime/substrate/client.py` defines `SubstrateClient` with the
error taxonomy `SubstrateError` → `SubstrateNotConfiguredError`,
`SubstrateUnauthorizedError`, `SubstrateUnreachableError`,
`SubstrateProtocolError`, `SubstrateToolError`. Its method surface is
exactly: `health` (GET /healthz), `brief` (POST /brief, fail-open),
`emit` (POST /events, fail-open), `memory_write` (fail-closed),
`memory_search`, `docs_search`, `graph_claim`, `graph_release`,
`graph_complete`, `graph_heartbeat`. There is no method for any
warehouse, fabric, LightRAG, ledger, or store-specific surface.

`omega_prime/tools/substrate_tools.py` registers five tools over an
injected client: `substrate_docs_search` (backed by substrate-mcp
`docs_search`, described in its own docstring as RAGflow-backed
retrieval) and `substrate_graph_claim` / `substrate_graph_release` /
`substrate_graph_complete` / `substrate_graph_heartbeat` (the three
mutating graph tools require approval). Failures surface as
`{"error": "<state>: …"}` with state one of `not_configured`,
`unauthorized`, `protocol_error`, `tool_error`, `unreachable`.

Supporting pieces: `omega_prime/substrate/session.py`
(`SubstrateSession`: brief-on-open plus an emitted event trail, all
fail-open) and `omega_prime/substrate/probes.py` (manual read-only
probes of substrate-mcp `/healthz` + `/brief` and of the Hindsight
service `/health` + `/version`, configured by env var names
`SUBSTRATE_URL`, `SUBSTRATE_TOKEN` / `SUBSTRATE_TOKEN_GROK_BOT`,
`HINDSIGHT_URL`, `HINDSIGHT_API_KEY` / `HINDSIGHT_API_TOKEN` — names
only; no values are recorded here). The memory layer
(`omega_prime/memory/backends.py`) accepts `local`, `substrate`, and
`hindsight` backends and builds a direct Hindsight client from
`HINDSIGHT_URL` when one is configured.

Configuration state today: the client requires an explicit
`SUBSTRATE_URL` (HTTPS, or the literal `local` opt-in for
`http://127.0.0.1:7410`); unset means `not_configured` with zero network
requests. In this environment `SUBSTRATE_URL` is unset, so the host's
substrate gateway is **not configured** (the connector doc records the
same: `setup_check`'s only FAIL is the substrate gateway). Code reach
therefore exists for the surfaces above, but live host reach is zero
until a gateway binding or URL is configured — and Substrate's services
are loopback-only on the VPS, so a host URL alone does not close that
gap. Tests live under `omega_prime/tests/` (`test_substrate.py`,
`test_substrate_probes.py`, `test_substrate_session.py`, plus substrate
coverage in `test_desk_wiring.py`, `test_growth.py`,
`test_mcp_server.py`).

Repo-wide baseline on `origin/main` (tracked files, `git grep -i`
counts, evidence `08b-repo-baseline-origin-main.txt`): `substrate`
2192, `SUBSTRATE_URL` 147, `hindsight` 906, `anda` 1131, `greptime`
187, `timescale` 61, `dragonfly` 35, `databend` 13, `solana` 6,
`lightrag` 0. In host code (`omega_prime/**/*.py`) there are **zero**
`databend` and zero `solana` occurrences; the greptime/timescale/
dragonfly hits in code are readiness placeholders and probe key names,
not store clients.

## 1. Solana devnet ledgering

- **Live state:** No live read was possible. The warehouse mirror table
  `wh_anchors` holds 83 rows, newest ingested 2026-12-11 — a stale
  mirror, not a live chain read. `fabric_status` reports the ledger
  archive plane as `state: unknown`, `lastVerifiedPeriod: null`.
- **Existing surface:** None. No roster tool names solana, ledger, or
  anchor; `warehouse_search` for "solana anchor" returned `state: ok`
  with zero hits. The substrate event ledger (`events_query`,
  `events_verify`, hash/prev chains) is a different ledger and is not a
  Solana surface.
- **Today's reach:** (c) neither. The connector has no such tool; the
  host client has no such method and the host codebase has zero solana
  references in code.
- **Verdict:** not_configured (no existing surface)
- **Evidence:** `01-substrate-list-tools.json`,
  `10-warehouse_status.json` (`wh_anchors`),
  `11-fabric_status.json` (archive: unknown), `15-warehouse_search.json`,
  `08b-repo-baseline-origin-main.txt`.
- **Failure shape:** No call exists to fail; the absence is structural,
  not an error response.
- **Gap to optimal leverage:** Everything. A read surface must exist
  first (a substrate-mcp tool or a devnet RPC read path) before Omega
  Prime can verify anchor state; today the freshest anchor evidence is
  a 2026-12-11 warehouse mirror.

## 2. Substrate Databend (VPS production warehouse)

- **Live state:** Answering with data. `warehouse_status`: `state: ok`,
  `configured: true`, database `substrate_warehouse`, Databend Query
  v1.2.881, latency 193 ms, 23 tables, 20,691 total rows; sync current
  (`wh_sync_runs` newest 2026-12-19T23:02Z). Caveats inside the same
  payload: `docsStale: 141`, `docsProvenanceMissing: 224`, and
  `wh_sync_dlq` holds 673 rows.
- **Existing surface:** `warehouse_status`, `warehouse_search`,
  `warehouse_coverage` on the connector; `fabric_status` independently
  probes `databend` (`state: ok`, latency 109 ms).
- **Today's reach:** (a) connector only. The host has no Databend code
  at all (zero `databend` occurrences in `omega_prime/**/*.py`; the 13
  repo-wide hits are docs/planning text) and no warehouse method on
  `SubstrateClient`.
- **Verdict:** reachable-and-answering
- **Evidence:** `10-warehouse_status.json`, `17-warehouse_coverage.json`
  (independent second read, same state), `11-fabric_status.json`,
  `09-vps-inventory.txt` (`substrate-prod-databend` Up 19 hours,
  healthy).
- **Failure shape:** No failure observed; both warehouse reads returned
  `state: ok` in under a second of server latency.
- **Gap to optimal leverage:** Omega Prime can only see the warehouse
  through Muse's connector session. The host has no warehouse client
  method, no BendSQL path to the VPS warehouse, and no scheduled
  freshness check — the 141 stale docs and 673-row sync DLQ are
  visible only when someone asks.

## 3. TimescaleDB

- **Live state:** `fabric_status` reports `timescaledb-index`
  `state: ok` (source `health().index`, loopback). The container
  `substrate-prod-pg` (image `timescale/timescaledb:latest-pg16`) is Up
  11 hours — notably younger than the 19 hours of every other
  substrate-prod container. One counter-signal: `migration_health`
  returns `healthy: true` with zero drift but lists
  `unavailable: ["index: schema_migrations could not be read"]`, so the
  index store's migration table could not be read at census time.
- **Existing surface:** No dedicated tool. Reach is indirect via
  `fabric_status` health and via the index-backed memory/docs reads
  (`memory_search`, `docs_search`) that ride on it.
- **Today's reach:** (a) connector only, and only indirectly. The host
  mentions a timescale index store only as a readiness placeholder
  (`SystemsContext.timescale is None`); no client exists.
- **Verdict:** reachable-and-answering
- **Evidence:** `11-fabric_status.json`, `09-vps-inventory.txt`,
  `13-migration_health.json`, `08b-repo-baseline-origin-main.txt`.
- **Failure shape:** Health reads answer `ok`; the migration read
  degrades to an `unavailable` note inside an otherwise healthy payload
  rather than an error.
- **Gap to optimal leverage:** No direct query surface, no per-table
  freshness or row evidence, and no host-side client. Leverage today is
  a single health bit plus whatever the memory/docs tools return.

## 4. GreptimeDB

- **Live state:** `fabric_status` reports `greptime` `state: ok`
  (source `health().greptime`, loopback). Container
  `substrate-prod-greptime` (`greptime/greptimedb:v1.1.4`) is Up 19
  hours, loopback ports 24000/24001.
- **Existing surface:** No dedicated tool. Indirect via `fabric_status`
  health and via `events_query` (the event ledger Greptime backs;
  returned current events with hash/prev chains at census time).
- **Today's reach:** (a) connector only, indirectly. Host code contains
  no Greptime client; the name appears in skills/runner documentation
  and a probe key list, not in a query path.
- **Verdict:** reachable-and-answering
- **Evidence:** `11-fabric_status.json`, `09-vps-inventory.txt`,
  `16-events_query.json`, `08b-repo-baseline-origin-main.txt`.
- **Failure shape:** No failure observed on either read.
- **Gap to optimal leverage:** No metrics/event query surface of its
  own — no way to ask Greptime a question except through the event
  tools' fixed shapes, and no host client.

## 5. DragonflyDB

- **Live state:** `fabric_status` reports `dragonfly` `state: ok`
  (source `health().dragonflyReadiness`, loopback). Container
  `substrate-prod-dragonfly` is Up 19 hours (healthy), loopback
  127.0.0.1:26379→6379. The warehouse mirror `wh_cache_snapshot` holds
  995 rows, newest ingested 2026-12-19T23:01Z — the cache plane is
  actively used.
- **Existing surface:** No dedicated tool. Indirect via `fabric_status`
  health only; there is no cache read/write tool in the roster.
- **Today's reach:** (a) connector only, health-bit only. No host code
  references a Dragonfly client.
- **Verdict:** reachable-and-answering
- **Evidence:** `11-fabric_status.json`, `09-vps-inventory.txt`,
  `10-warehouse_status.json` (`wh_cache_snapshot`).
- **Failure shape:** No failure observed; equally, no functional read
  exists that could fail — the surface is a readiness probe.
- **Gap to optimal leverage:** Total beyond health: no key-level or
  queue-level read surface exists, so any Omega Prime use of the cache
  plane would need a new substrate surface, not a new client alone.

## 6. Anda Brain

- **Live state:** `fabric_status` probes `anda` `state: ok`: version
  0.14.2, lifecycle `ready`, latency 300 ms, operations success 131 /
  empty 1646 / error 0. `anda-llm-bridge.service` on the VPS is
  `active` (running 19 hours). The warehouse carries live Anda state:
  `wh_anda_recall_runs` 3,103 rows (newest 2026-12-19T23:01Z),
  `wh_anda_fsm_transitions` 2,260, `wh_anda_formation_queue` 140,
  `wh_anda_decisions` 6; `wh_anda_relations` and `wh_anda_settlements`
  are empty (0 rows).
- **Existing surface:** No anda-named tool. Indirect via the
  `fabric_status` probe and the warehouse `wh_anda_*` tables; Anda's
  effects also surface inside `memory_search`/`memory_brief` behaviour.
- **Today's reach:** (a) connector only, indirectly. The host codebase
  contains extensive Anda material in prompts/skills (1,131 repo-wide
  hits) but no Anda client method on `SubstrateClient` and no
  anda-named host tool.
- **Verdict:** reachable-and-answering
- **Evidence:** `11-fabric_status.json`, `09-vps-inventory.txt`
  (service active), `10-warehouse_status.json` (`wh_anda_*` tables).
- **Failure shape:** No failure observed; the probe reports zero errors
  across its operation counters. The high empty count (1,646) is Anda's
  own reporting, not a transport failure.
- **Gap to optimal leverage:** No direct decision/recall read tool:
  Omega Prime cannot ask Anda what it decided or recalled except by
  reading warehouse mirrors after the fact.

## 7. Hindsight

- **Live state:** The service is up and answering some paths, with one
  degraded path. `fabric_status` reports `hindsight` `state: ok`;
  three containers run outside the `substrate-prod-*` prefix —
  `hindsight-api`, `hindsight-worker`, `hindsight-control-plane`, all
  Up 19 hours. `memory_brief` for `swcstudiospace/agent-substrate`
  returned current content (latest commits, open graphs,
  `drift-ledger: current`). `docs_search` returned a chunk sourced from
  the `hindsight:sub-claude-code` bank. But `memory_search` for
  "Omega Prime" returned `entries: []`, `degraded: true`, reason
  `recall-timeout: sub-claude-code: budget exceeded`, with only a
  derived LightRAG bank entry stating no relevant context was found.
  `memory_brief` also reports `drift-views / drift-reconciled /
  drift-lag: unknown — live signals unavailable`.
- **Existing surface:** The richest of the eight: `memory_brief`,
  `memory_search`, `memory_recall`, `memory_pending`, `memory_verify`,
  `memory_provenance`, `session_context`, `session_snapshot` on the
  connector; `warehouse_status` carries `wh_hindsight_bank_stats`
  (1 row, newest 2026-12-13 — stale).
- **Today's reach:** (a) connector, and (b) host: `SubstrateClient`
  has `memory_search` and `brief`, `probes.py` can probe Hindsight
  directly via `HINDSIGHT_URL`, and the memory layer supports a direct
  `hindsight` backend. All host paths are configuration-gated
  (`SUBSTRATE_URL` / `HINDSIGHT_URL` unset in this environment), so
  live host reach is currently zero despite the code existing.
- **Verdict:** reachable-and-answering (degraded recall path)
- **Evidence:** `03-memory_brief.json`, `05-memory_search.json`,
  `14-docs_search.json`, `11-fabric_status.json`,
  `09-vps-inventory.txt`, `10-warehouse_status.json`.
- **Failure shape:** Fail-soft, not fail-loud: the degraded recall
  returns HTTP-level success with an empty entry list, a `degraded`
  flag, and a timeout reason string. A caller that does not inspect
  `degraded` reads it as "no memories exist".
- **Gap to optimal leverage:** The semantic recall path times out
  against its sub-agent budget while the brief path works; bank stats
  in the warehouse are a week stale; and the host's built client is
  unconfigured, so Omega Prime itself recalls nothing today.

## 8. LightRAG

- **Live state:** The backend serves queries but returned no content
  for the census query. `docs_lightrag_query` with question
  "Omega Prime" answered `backend: lightrag`, `state: IDLE`,
  `lastReason: lightrag_query:served`, consecutiveFailures 0 — with a
  single chunk "No relevant context found for the query.", score 0,
  and graph entities 0 / relations 0. `docs_rag_state` independently
  confirms `IDLE` with the same state hash. `fabric_status` reports
  `lightrag` `state: ok`; container `substrate-prod-lightrag`
  (LightRAG v1.5.7) is Up 19 hours. Separately, `corpus_status` shows
  the docs corpus holds 514 active documents — corpus presence is not
  LightRAG graph presence, and the two must not be conflated.
- **Existing surface:** `docs_lightrag_query`, `docs_rag_state`, plus
  the LightRAG-derived bank inside `memory_search` results.
- **Today's reach:** (a) connector only. The host codebase has zero
  `lightrag` references anywhere in tracked files; `substrate_docs_search`
  is backed by substrate `docs_search`, not by LightRAG.
- **Verdict:** reachable-but-empty
- **Evidence:** `06b-docs_lightrag_query.json`,
  `12-docs_rag_state.json`, `11-fabric_status.json`,
  `09-vps-inventory.txt`, `04-corpus_status.json`,
  `05-memory_search.json` (derived LightRAG bank, no context found).
- **Failure shape:** Two shapes observed. (1) Wrong argument name
  (`query` instead of `question`) fails fast with MCP error -32602
  naming the missing field — a clean validation error. (2) A served
  query with no graph content returns success with a zero-score
  placeholder chunk rather than an empty result or an error.
- **Gap to optimal leverage:** The graph appears empty for the estate's
  own central topic while a 514-document corpus exists beside it;
  whether ingestion into the LightRAG graph has ever run cannot be
  established from any existing read surface (`unknown` sub-point).
  Omega Prime has no host-side path to it at all.

## Local plane baseline (Omega Prime's own, read-only)

Recorded verbatim, touched in no way (evidence
`07-local-plane-baseline.txt`):

- `systemctl is-active harness-databend-meta.service` → `inactive`;
  `systemctl is-active harness-databend-query.service` → `inactive`;
  both units report "could not be found" — no harness unit files exist
  under `/etc/systemd/system/` on this machine right now. Neither
  Databend health endpoint answers (meta 127.0.0.1:28002, query
  127.0.0.1:8080 / 8000: connection refused, empty replies). The
  binaries, configs, data, and restore script under
  `~/workspace/harness/databend/` are intact. **This contradicts the
  recorded state of 2026-12-19 (units enabled and active, BendSQL
  round-trip verified): Omega Prime's local Databend is currently
  down**, consistent with a VM replacement wiping the system layer;
  the documented one-step restore exists but was not run — restoring
  it is outside this census's read-only mandate.
- Local NATS JetStream **is** answering: a `nats-server` process
  (harness config) listens on 127.0.0.1:4222 and 8222; the INFO
  handshake reports server `harness-nats`, version 2.10.22,
  `jetstream: true`, `auth_required: true` (an unauthenticated probe
  receives `-ERR 'Authentication Timeout'`, as expected). The
  monitoring endpoint reports 4 streams, 9 consumers, 52 messages.
  `systemctl is-active harness-nats.service` in the system scope
  returns `inactive` — the process runs under a user unit whose bus
  is not reachable from this shell, so the systemd reading and the
  process evidence disagree; the process evidence wins.

## Contradictions with the recorded record

1. **Local Databend down** (above): recorded as deployed and active on
   2026-12-19; at census time the units are absent and nothing
   answers. Recorded nowhere else yet.
2. **Substrate roster is 97 tools**, not the 92 the connector doc
   records (the steering trio and later additions account for the
   growth; the doc's own later section records 94 → 97 for the
   steering enablement, so the headline number is stale, not wrong
   about any tool).
3. **Hindsight containers do not carry the `substrate-prod-` prefix**
   (`hindsight-api`, `hindsight-worker`, `hindsight-control-plane`).
   Any inventory filtered to `substrate-prod-*` alone silently misses
   Hindsight — and also `substrate-prod-tei`, whose fabric probe
   reported `unavailable` (probe timeout) at census time; TEI is not
   one of the eight resources but feeds the embedding path several of
   them use.
4. **`substrate-prod-pg` (TimescaleDB) is 8 hours younger** than the
   rest of the substrate-prod set (11 h vs 19 h), and the index
   migration table was unreadable during the census — the container
   restarted or was recreated more recently than its peers, during
   the estate pause, without any lane resuming.

## Evidence index

All raw outputs are in the programme evidence directory
(`evidence/` beside this programme's worktrees; filenames below).

| File | What it is |
| --- | --- |
| `01-substrate-list-tools.json` | Live 97-tool roster |
| `02-planning_status.json` | planning_status {} (mixed per-checkout states) |
| `03-memory_brief.json` | memory_brief for swcstudiospace/agent-substrate |
| `04-corpus_status.json` | corpus_status {} — 514 active docs |
| `05-memory_search.json` | memory_search "Omega Prime" — degraded recall |
| `06-docs_lightrag_query.json` | First attempt — -32602 validation error (wrong arg name) |
| `06b-docs_lightrag_query.json` | docs_lightrag_query, correct `question` arg |
| `07-local-plane-baseline.txt` | Local Databend + local NATS baseline, verbatim |
| `08-repo-baseline-grep.txt` | First repo grep pass over the (dirty, behind) main clone |
| `08b-repo-baseline-origin-main.txt` | Authoritative repo baseline on origin/main |
| `09-vps-inventory.txt` | VPS docker ps (substrate set) + anda-llm-bridge.service |
| `10-warehouse_status.json` | Substrate Databend warehouse status |
| `11-fabric_status.json` | Fabric health for all eight resources |
| `12-docs_rag_state.json` | LightRAG state |
| `13-migration_health.json` | Migration health incl. index unavailable note |
| `14-docs_search.json` | docs_search — Hindsight-bank chunk served |
| `15-warehouse_search.json` | warehouse_search "solana anchor" — zero hits |
| `16-events_query.json` | Event ledger sample (hash-chained) |
| `17-warehouse_coverage.json` | Second warehouse read (cross-check) |
| `18-leverage-qua_gates_run.json` | Leverage pass receipt |
| `19-leverage-lead_doctor.json` | Leverage pass receipt |
