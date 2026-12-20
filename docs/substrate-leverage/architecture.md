# Substrate Leverage Architecture — Wave 1 Unit B: Seam Contract

This is the seam contract for Omega Prime's leverage of Substrate's
eight resources. It builds only on the Wave 1 census in
[census](census.md) in this directory and its evidence; it makes no
live call, changes no configuration, and wires nothing. Wave 2
implements against this contract; Wave 3 handles the owner switches
listed in section 7.

Two planes are never interchangeable, and their names are never
interchangeable either:

- **Substrate's resources** live on the VPS, are reached only through
  Substrate surfaces, and are always named with the `substrate-`
  prefix defined in section 2.
- **Omega Prime's local plane** — its local Databend and its local
  NATS JetStream on this machine — is always named as the local
  plane (`local-databend`, `local-nats-jetstream`). It is never named
  `substrate-*`, no leverage tool reads or writes it under this
  contract, and nothing in this programme modifies, restores, or
  reconfigures it. The census recorded the local Databend as down at
  census time; that is a baseline fact, not a leverage seam.

## 1. Scope and fixed points

- Reads only. No leverage tool in this contract writes to Substrate,
  restarts a service, or changes configuration on either plane.
- No credential values appear in this contract, in envelopes, or in
  tool results. Configuration is named by environment variable name
  only (section 8).
- The existing host file `omega_prime/tools/substrate_tools.py` and
  the census document are not edited by this programme. The sibling
  programme (omega-prime-stack-optimisation) owns the host's existing
  dark tools in that file; the boundary record for this programme is
  `BOUNDARIES.md` in the programme record outside this repository.
- New roster entries are additive only (section 6).

## 2. Instance naming

Every provenance block (section 3) names exactly one instance from
this table. No other spelling is valid in a leverage result.

| Instance name | Resource | Plane |
| --- | --- | --- |
| `substrate-solana-devnet` | Solana devnet ledgering | Substrate / VPS |
| `substrate-databend` | Substrate Databend, database `substrate_warehouse` | Substrate / VPS |
| `substrate-timescaledb` | TimescaleDB (fabric name `timescaledb-index`) | Substrate / VPS |
| `substrate-greptimedb` | GreptimeDB | Substrate / VPS |
| `substrate-dragonflydb` | DragonflyDB | Substrate / VPS |
| `substrate-anda` | Anda Brain | Substrate / VPS |
| `substrate-hindsight` | Hindsight | Substrate / VPS |
| `substrate-lightrag` | LightRAG | Substrate / VPS |
| `local-databend` | Omega Prime's local Databend | Local plane |
| `local-nats-jetstream` | Omega Prime's local NATS JetStream | Local plane |

Container names, fabric probe names, and warehouse table names are
evidence details, not instance names; a tool translates them to the
table above before returning a result. In particular the census
warning stands: Hindsight's containers do not carry the
`substrate-prod-` prefix, so no implementation may derive instance
identity from a container-name prefix filter.

## 3. The result envelope

Every leverage tool returns exactly one envelope shape. There is no
bare-payload success and no bare-string error from a leverage tool.

```json
{
  "status": "reachable-and-answering",
  "data": null,
  "error": null,
  "degraded": {"active": false, "reason": null, "source_field": null},
  "provenance": {
    "resource": "substrate-hindsight",
    "instance": "substrate-hindsight",
    "surface": "memory_search",
    "timestamp": "2026-12-19T23:02:50Z",
    "freshness": "live",
    "state": "ok"
  }
}
```

Field rules:

- `status` — exactly one of the five census verdicts:
  `reachable-and-answering`, `reachable-but-empty`,
  `unreachable`, `not_configured`, `unknown`. For `unreachable` the
  envelope's `error` field names the cause; the census form
  `unreachable (named cause)` is a presentation of `status` plus
  `error`, not a sixth status string.
- `data` — the shaped, redacted, bounded payload when and only when
  `status` is `reachable-and-answering`. It is `null` for every
  other status, and also `null` on the degraded path defined in
  section 4. A genuine empty answer is represented by
  `status: reachable-but-empty` with `data: null`, never by an empty
  list or empty object presented as data.
- `error` — `null` on success (including `reachable-but-empty`);
  otherwise the mapped client-error string from section 5, redacted
  and length-capped the way the existing substrate tools cap errors.
- `degraded` — mandatory on every envelope; see section 4.
- `provenance.resource` and `provenance.instance` — the same value,
  from the naming table in section 2. Both fields are present so a
  consumer that groups by resource and a consumer that audits by
  instance read the same identity.
- `provenance.surface` — the actual surface that answered, in its
  own name: for example `memory_search`, `memory_brief`,
  `docs_lightrag_query`, `warehouse_status`, `warehouse_search`,
  `warehouse_coverage`, or `fabric_status`. Indirect reach must say
  so through the surface: a TimescaleDB health result obtained from
  `fabric_status` names `fabric_status`, never a fictitious direct
  TimescaleDB query surface.
- `provenance.timestamp` — the upstream timestamp when the surface
  supplies one (for example `fabric_status` `checkedAt`, or a
  warehouse sync time); otherwise the time the tool received the
  answer. It is never a cached or invented time.
- `provenance.freshness` — one of `live` (this call answered),
  `mirror` (a warehouse mirror table, with its ingestion time in
  `timestamp`), or `stale` (the upstream itself reports the data as
  stale or the mirror's newest row predates the call by more than
  the surface's own sync cadence). The Solana mirror is the standing
  example: `wh_anchors` newest ingested 2026-12-11 is `mirror` and
  `stale`, and can never be presented as a live chain read.
- `provenance.state` — the upstream state string verbatim where one
  exists (`ok`, `IDLE`, `unknown`, `unavailable`), else `null`.
  Verbatim state is evidence; the envelope `status` is the verdict
  derived from it. The two must not be conflated: fabric `state: ok`
  for a health probe supports `reachable-and-answering` at
  health-level depth only (section 7).

Multi-resource tools (the fabric status tool) return one envelope
per resource, in a list, each with its own provenance and degraded
block. They never collapse eight resources into one status.

## 4. The degraded rule

Source finding (census section 7, evidence `05-memory_search.json`):
Hindsight `memory_search` returned HTTP-level success with
`entries: []`, `degraded: true`, and reason
`recall-timeout: sub-claude-code: budget exceeded`. A caller that
ignores `degraded` reads that as "no memories exist". That reading
is forbidden by this contract.

The rule, exactly:

1. If any upstream field marks the answer degraded — `degraded: true`,
   a `degraded` count above zero in a detail block, or an
   `unavailable` entry inside an otherwise successful payload (the
   census TimescaleDB migration note and the TEI fabric probe are
   this shape) — the tool sets
   `degraded: {active: true, reason: <upstream reason verbatim,
   redacted and capped>, source_field: <the field that carried the
   marker>}`. Absence of a marker sets `active: false` with the
   other two fields `null`. Guessing a reason is forbidden; an
   upstream marker without a reason gives `reason: null` and still
   sets `active: true`.
2. Degraded plus no usable payload means `data: null`. The
   fail-soft empty list is discarded, never forwarded as data.
3. A degraded result must never carry
   `status: reachable-but-empty`. `reachable-but-empty` is reserved
   for a surface that answered fully and genuinely had nothing:
   LightRAG's served query with graph 0 entities / 0 relations and
   no degraded marker is the canonical case.
4. Status on the degraded path: if the same surface independently
   answers a non-degraded path in the same call (for Hindsight,
   `memory_brief` answering while `memory_search` recall is
   degraded), the envelope for the answering path may be
   `reachable-and-answering` for that path's data, with the degraded
   block still `active: true` naming the degraded path in
   `source_field`. If no path in the call answered without the
   marker, `status` is `unknown` — the tool does not know whether
   content exists, and `unknown` is the honest verdict. It is not
   `unreachable`: the surface was reached.
5. Consumers must render `degraded.active: true` as its own visible
   state, distinct from both empty and error. A summary that folds
   a degraded envelope into a count of empty results, or drops the
   degraded block, violates this contract regardless of what the
   underlying tool returned.
6. Derived or placeholder content inside a degraded payload (the
   LightRAG-derived bank entry stating no relevant context was
   found, score 0) is not data. It may be quoted inside
   `degraded.reason` context only; it never populates `data`.

The same rule applies in miniature to partial degradation: the
fabric tool emits the affected resource's envelope with
`degraded.active: true` (for example TimescaleDB while its index
migration table is unreadable) and leaves sibling envelopes
unaffected.

## 5. Mapping onto the existing error taxonomy

The taxonomy is the host's existing one in
`omega_prime/substrate/client.py`: `SubstrateError` with
`SubstrateNotConfiguredError`, `SubstrateUnreachableError`,
`SubstrateUnauthorizedError`, `SubstrateProtocolError`, and
`SubstrateToolError`. This contract reuses it unchanged. No parallel
taxonomy, no new exception class, and no new error-string vocabulary
is introduced; the existing tools' string states (`not_configured`,
`unauthorized`, `protocol_error`, `tool_error`, `unreachable`) are
the same mapping seen from the tool side.

| Envelope outcome | Client layer | Tool result |
| --- | --- | --- |
| `not_configured` | `SubstrateNotConfiguredError` raised before any network request (no gateway URL configured, or the configured URL is the unsafe / not-allowed case resolving to the not-configured message in the client) | Envelope with `status: not_configured`, `data: null`, `error` carrying the existing `not_configured: ...` string |
| `unreachable` | `SubstrateUnreachableError` (transport failure in the client's MCP round trip) | Envelope with `status: unreachable`, `data: null`, `error` naming the cause; no retry (section 6) |
| `unknown` — authentication | `SubstrateUnauthorizedError` (HTTP 401 / 403) | Envelope with `status: unknown`, `data: null`, `error` carrying the existing `unauthorized: ...` string. There is deliberately no `unauthorized` census verdict; an auth failure proves nothing about the resource, so it must not be reported as a resource verdict |
| `unknown` — protocol | `SubstrateProtocolError` (non-2xx other than 401 / 403, malformed JSON, malformed SSE, unsupported content type, response not matching the request, malformed result shape such as `memory_search` entries of the wrong type) | Envelope with `status: unknown`, `data: null`, `error` carrying the existing `protocol_error: ...` string |
| `unknown` — tool execution | `SubstrateToolError` (JSON-RPC error object, or a result with `isError: true`; the LightRAG wrong-argument call failing with MCP error -32602 is this shape) | Envelope with `status: unknown`, `data: null`, `error` carrying the existing `tool_error: ...` string, including the upstream validation message when the surface supplies one |
| `unknown` — degraded, nothing answered | No exception: the call succeeded at transport level and the payload carries the degraded marker | Envelope per section 4 rule 4: `status: unknown`, `data: null`, `degraded.active: true`. This is a payload verdict, not an error, so `error` stays `null` |
| `reachable-and-answering` | No exception; payload parses and passes shape checks | Envelope with the shaped payload in `data` |
| `reachable-but-empty` | No exception; payload parses, no degraded marker, and the surface's own semantics say nothing was found (LightRAG served with 0 entities / 0 relations; a warehouse search with `state: ok` and zero hits) | Envelope with `status: reachable-but-empty`, `data: null` |
| `unknown` — no surface exists | No client method exists to call (Solana today) | Envelope with `status: not_configured` when the absence is structural and known in advance (no surface configured — the census verdict for Solana), produced without inventing a client call. Once a surface is specified in Wave 3, the same resource moves to the ordinary rows above |

Two inherited client behaviours are part of the contract, not
options: the client's fail-open methods (`brief`, `emit`) keep their
fail-open semantics for their existing callers, but a leverage tool
must not use a fail-open path as evidence for a verdict — an empty
fail-open return is indistinguishable from an outage, so leverage
memory reads use the fail-closed `memory_search` path. Fail-closed
memory writes are out of scope: this contract is reads only.

Validation failures in the tool itself (an empty query, a wrong
argument type) follow the existing tools' pattern: an envelope with
`status: unknown`, `data: null`, and `error` naming the argument —
never an exception escaping dispatch, and never a call to Substrate.

## 6. Timeout and bounds policy

Failure shapes observed in the census drive this policy: the
Hindsight recall path exceeded its upstream sub-agent budget
(`recall-timeout`); the TEI fabric probe timed out and was reported
`unavailable`; warehouse and fabric reads answered in roughly
100–300 ms when healthy.

Named bounds (constants in the new module, section 7; Wave 2 sets
the values in code and tests them):

- `LEVERAGE_TRANSPORT_TIMEOUT` — the per-call transport bound,
  inherited from the client's existing default timeout (5.0 seconds
  in `SubstrateClient`) unless a tool's constructor injects a
  different client. A leverage tool never silently widens it.
- `LEVERAGE_MEMORY_RECALL_BUDGET` — the upstream recall budget is
  Substrate's, not Omega Prime's. The memory tool makes one call,
  accepts the upstream budget as binding, and surfaces its expiry
  through the degraded rule. It never re-issues a timed-out recall
  with a larger budget of its own invention.
- `LEVERAGE_FABRIC_PROBE_TIMEOUT` — a fabric probe that times out
  upstream arrives as `state: unavailable` with a timeout source
  (the TEI shape). The fabric tool maps that resource's envelope to
  `status: unknown`, `degraded.active: true`,
  `source_field: state`, and does not re-probe.
- `LEVERAGE_RESULT_CAP` and `LEVERAGE_ERROR_CAP` — payload and error
  bounds following the existing substrate tools' precedent (content
  and label caps, a 500-character error cap). Oversize payloads are
  truncated at shaping time with the truncation visible in `data`,
  never silently.

Standing rules for every seam:

- **One attempt, no silent retries.** No leverage tool retries a
  failed, timed-out, or degraded call on its own. The single
  exception already inside the client — re-establishing an MCP
  session once after a 404 on a stale session id — is client
  behaviour, not a tool retry, and stays inside the client.
- **No local caching of Substrate data.** A leverage tool holds no
  result between calls: no memoisation, no on-disk cache, no
  reuse of a prior envelope as a current answer. Every envelope's
  provenance timestamp is the time of its own call. (Omega Prime's
  local plane is a different system owned by a different programme;
  writing Substrate results into it is not caching under this
  contract and is out of scope.)
- **No background polling.** Freshness is established by asking, at
  the moment a caller asks. No leverage tool schedules its own
  refresh.
- **Bounds are reported, not hidden.** A call that hits a bound
  produces the envelope for that bound (sections 4 and 5); it never
  produces a partial payload dressed as complete data.

Per-seam summary:

| Seam | Bound that binds first | On expiry |
| --- | --- | --- |
| Hindsight memory | Upstream recall budget, inside `LEVERAGE_TRANSPORT_TIMEOUT` | Degraded rule, section 4 |
| LightRAG corpus | `LEVERAGE_TRANSPORT_TIMEOUT` | `unreachable` if transport failed; `unknown` (`tool_error`) if the surface errored |
| Warehouse (Substrate Databend) | `LEVERAGE_TRANSPORT_TIMEOUT` | As above; a mirror read additionally reports `freshness: mirror` |
| Fabric status | Upstream probe timeout per resource | That resource only: `unknown` + degraded; siblings unaffected |

## 7. Module placement

- New code: one new module, `omega_prime/tools/substrate_leverage.py`.
  It registers the Wave 2 leverage tools, builds envelopes per
  sections 3–5, and calls Substrate only through
  `omega_prime/substrate/client.py` — using the existing
  `SubstrateClient` methods where they exist (`memory_search`,
  `brief`, `docs_search`, `health`) and extending that client in
  the same file and style where a Wave 2 surface has no method yet
  (warehouse and fabric reads). Extensions reuse the client's
  `_call_tool` round trip and its taxonomy; they add methods, they
  do not fork transport, headers, session handling, or error
  classes.
- File-disjointness: this programme does not edit
  `omega_prime/tools/substrate_tools.py`. If a Wave 2 surface turns
  out to duplicate a tool the sibling programme wires in that file,
  this programme consumes the sibling's tool and reduces its own
  unit to the envelope contract on top, or drops it and records
  why — per the boundary agreement.
- Roster: entries in
  `omega_prime/contracts/tool-rosters/omega-prime.yaml` for the
  leverage tools are additive only. No existing entry is edited,
  renamed, or removed by this programme; whoever lands second
  rebases on the first's merge.
- Tests: under `omega_prime/tests/`, in new test files for the new
  module (the existing `test_substrate.py`,
  `test_substrate_probes.py`, and `test_substrate_session.py` files
  are not edited). Minimum coverage Wave 2 must land with the tools:
  each verdict in section 5 produced from its mapped client outcome;
  the degraded-empty case of section 4 asserted as never
  `reachable-but-empty`; provenance naming asserted against the
  section 2 table, including that no Substrate result ever carries
  a local-plane name; and the no-retry / no-cache behaviour asserted
  by call count on a fake client.
- Docs: this file and the census live under
  `docs/substrate-leverage/` and are linked from `docs/SUMMARY.md`
  exactly once each.

Proposed Wave 2 tool names (registered by the new module, subject
to the roster's additive rule):

| Tool | Surface(s) | Instance(s) |
| --- | --- | --- |
| `substrate_leverage_memory` | `memory_search`, `memory_brief` | `substrate-hindsight` |
| `substrate_leverage_corpus` | `docs_lightrag_query`, `docs_rag_state` | `substrate-lightrag` |
| `substrate_leverage_warehouse` | `warehouse_status`, `warehouse_search`, `warehouse_coverage` | `substrate-databend` |
| `substrate_leverage_fabric_status` | `fabric_status` | One envelope per resource reported |

## 8. Config gating — operator note

This section documents existing behaviour; it changes nothing.

Host live reach is configuration-gated off today. The client
requires an explicit substrate gateway URL: the environment variable
`SUBSTRATE_URL` (an HTTPS URL, or the literal `local` opt-in for the
loopback endpoint named in the client), with authentication resolved
through the client's existing token / broker configuration
(environment variable names `SUBSTRATE_TOKEN` and
`SUBSTRATE_TOKEN_GROK_BOT`). Direct Hindsight probing additionally
names `HINDSIGHT_URL` and `HINDSIGHT_API_KEY` / `HINDSIGHT_API_TOKEN`.
No values are recorded here or anywhere in this programme's docs.

With `SUBSTRATE_URL` unset — the state of this environment at census
time — the client raises `SubstrateNotConfiguredError` before any
network request, and every leverage tool therefore returns
`status: not_configured` envelopes. That is correct behaviour, not a
fault.

An operator who wants host tools to reach Substrate must:

1. Set `SUBSTRATE_URL` (and the token configuration above) for the
   host process, or complete the saved gateway binding the client
   already honours — the client also checks seat policy for the
   configured host.
2. Provide a network path from the host to the gateway. Substrate's
   services are loopback-only on the VPS, so a URL alone does not
   close the gap; the connector's Tailscale SSH route is how the
   `custom.substrate` connector reaches it today, and a host route
   needs an equivalent operator-provided path.
3. Expect `not_configured` envelopes until both steps are done, and
   verify with the client's existing `health` surface before
   treating any verdict as live.

Until then, the connector remains the only live reach, exactly as
the census recorded. Enabling host reach is an operator action
outside this programme's waves; Wave 2 code must behave correctly
in both states.

## 9. Wire / spec / decision table — final

WIRE means Wave 2 builds it under this contract. SPEC means the
contract is written but activation is an owner switch in Wave 3; no
Wave 2 code depends on it. DECISION means a deliberate recorded
non-action; building it anyway requires a new owner ruling.

| Resource (instance) | Disposition | Depth / surface | Notes |
| --- | --- | --- | --- |
| Hindsight (`substrate-hindsight`) | WIRE in Wave 2 | Memory tool: `memory_search` + `memory_brief` through the (extended) host client | Degraded rule (section 4) is part of this wire, not a follow-up |
| LightRAG (`substrate-lightrag`) | WIRE in Wave 2 | Corpus tool: `docs_lightrag_query`, `docs_rag_state` | `reachable-but-empty` is a first-class, expected result today; corpus document counts are not graph presence and must not be merged into this tool's data |
| Substrate Databend (`substrate-databend`) | WIRE in Wave 2 | Warehouse tool: `warehouse_status`, `warehouse_search`, `warehouse_coverage` | This is the VPS warehouse, database `substrate_warehouse`. It is not the local Databend; no BendSQL path to the local plane is built or implied |
| TimescaleDB (`substrate-timescaledb`) | WIRE in Wave 2 at health-level depth; SPEC in Wave 3 for direct query | Health via the fabric status tool (`fabric_status`); direct query surface is a Wave 3 owner switch | Health-level `reachable-and-answering` must always name `fabric_status` as the surface |
| GreptimeDB (`substrate-greptimedb`) | WIRE in Wave 2 at health-level depth; SPEC in Wave 3 for direct query | Health via the fabric status tool; event-shaped reads stay with the existing event surfaces; direct query surface is a Wave 3 owner switch | As TimescaleDB |
| DragonflyDB (`substrate-dragonflydb`) | WIRE in Wave 2 at health-level depth; DECISION: deliberate non-access (raw) | Health via the fabric status tool only | No key-level, queue-level, or raw cache access is built, specified, or implied. The warehouse mirror `wh_cache_snapshot` may be read through the warehouse tool as warehouse data; that is not DragonflyDB access |
| Anda Brain (`substrate-anda`) | WIRE in Wave 2 at health-level depth; DECISION: awareness-only | Health and lifecycle state via the fabric status tool; Anda rows may appear through the warehouse tool as warehouse data | No inference calls, no decision/recall invocation, no Anda-driven reasoning. Muse remains Omega Prime's provider; Anda state is observed, never consulted as a provider |
| Solana devnet ledgering (`substrate-solana-devnet`) | SPEC in Wave 3 as an owner switch | No surface exists today | Activation requires, in order: a Substrate read surface to exist, then allowlist admission for any new host tool. Until both happen, tools return the structural `not_configured` envelope of section 5 and the stale `wh_anchors` mirror is the only evidence, labelled `mirror` / `stale` |
| Any new leverage tool | SPEC in Wave 3 as an owner switch | Allowlist admission | Roster entries are additive (section 7), but admission of a leverage tool to the connector allowlist is a separate owner switch; being in the roster is not being admitted |

## 10. What this contract does not do

- It does not wire any tool, set any configuration, or call any
  surface; Wave 2 does the wiring under this contract.
- It does not restore, start, or reconfigure Omega Prime's local
  Databend or local NATS JetStream, and it assigns them no leverage
  role.
- It does not create a direct query surface for TimescaleDB or
  GreptimeDB, a raw DragonflyDB surface, an Anda inference path, or
  a Solana read path; sections 9's SPEC and DECISION rows govern
  those.
- It does not change the merge standard, the connector allowlist, or
  any VPS service.
