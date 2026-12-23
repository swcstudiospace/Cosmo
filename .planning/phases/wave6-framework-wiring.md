# Wave 6 — Python framework introduction + bot wiring

**Status: EXECUTED 2026-12-23 — awaiting main-seat verification before the tick.**
Branch `rust-core/port-wave6`, stacked on PR #186 (`rust-core/port-wave5` @ `356eb87d`). **PR #187** (draft, NOT merged — Duet wait), commit `f9b71725` (records follow-up may advance the head).
Scope read from `port-matrix.md`'s Order column and the framework decision:
(1) FastAPI adoption per surface, (2) the W3–W5 machinery wired into the
production loop path including the PA-9 host-side remainders W5 deferred here,
(3) the matrix rows ordered to W6. The H-2 yolo decision is with the owner;
nothing in this wave depends on it and `ApprovalGate` ships in its gated-off
state, exactly as W5 left it.

## 1. FastAPI adoption (framework-decision.md)

FastAPI 0.143.3 / pydantic 2.13.5 were already in the repo venv; `fastapi>=0.143`
is now a declared dependency in `pyproject.toml`. Adoption is per-surface and
incremental — FastAPI is Starlette underneath, so the claim is behavioural
identity, proven by the incumbents' own suites passing unchanged plus new
parity tests.

### Dashboard — MIGRATED (`omega_prime/dashboard/app.py`)

`create_app(...) -> Starlette` now builds a `FastAPI` app (a Starlette
subclass; the signature is unchanged). The route table keeps the incumbent's
exact order. Three JSON routes carry pydantic models: `GET /healthz`
(`HealthResponse`), `GET /api/session` (`SessionResponse` — the sec-fetch
guard and `Cache-Control: no-store` behaviour are byte-identical), and
`GET /api/snapshot` is registered as an API route but deliberately **not**
modelled: its payload is a free-form document owned by the poller's model
(`dashboard/model.py`), and pydantic fixes shapes that are contracts — it
does not freeze someone else's. The file, SSE and WebSocket routes stay plain
Starlette routes; `_DashboardGuards` (GET-only, exact loopback Host, security
headers) is unchanged and still wraps everything. `/openapi.json` is served
(behind the same guards); the docs UIs stay off — this is a local read-only
surface, not a public API.

Parity evidence: the full dashboard suite passes unchanged (135 passed,
1 skipped across the eight dashboard test files) and
`test_dashboard_fastapi_parity.py` (5 tests) pins the surface as it was —
health/session/snapshot bodies, guard behaviour (405 on POST, 403 on a bad
Host, security headers), the OpenAPI schema's presence, docs UI off.

### Approvals API — MIGRATED (`omega_prime/grokbot/approvals_api.py`)

`approval_routes(...)` now returns a single `Mount("/admin", app=…)` of a
FastAPI app holding the three routes; the consumer (`remote.py`) extends its
route list with it exactly where the plain `/admin/...` routes sat. Request
validation is owned by the pydantic `GrantRequest` model (`extra="forbid"`,
tool non-empty, ttl finite). The body is still read manually (4096-byte cap →
413, content-type check, JSON-object check, NaN/Infinity rejection via
`parse_constant` — all unchanged), and `ValidationError`s are translated back
into this API's long-standing error vocabulary in the old precedence (unknown
keys → tool → ttl): FastAPI's default 422 detail body is **not** the contract
and is never emitted. The corners pydantic's lax mode would have changed are
pinned by tests: a string ttl, a bool ttl and an explicit null ttl are all the
caller's 400, never coerced. The docs/OpenAPI surfaces stay off (admin API
behind the outer app's auth). The response payloads are returned verbatim —
they are owned by the approval log's shape, not a fixed schema.

Parity evidence: `test_grokbot_approvals_api.py` passes unchanged (29 tests);
`test_grokbot_approvals_fastapi_parity.py` (5 tests) pins the mount shape, the
happy path, and nine legacy error cases verbatim. The whole grokbot + dashboard
sweep: **1013 passed, 53 skipped**.

### Interface-service HTTP surface — NOTHING TO MIGRATE (finding)

The task-76 interface service has **no HTTP surface at all**: it is a
JetStream/NATS service with a CLI (`health|capability`); no `omega_prime/interface/`
module in any tree mentions HTTP, and the package is not part of this branch
stack at all (it lives on task 76's `interface/*` branches, which are a
read-only coordination surface for this programme). There is no surface to
adopt FastAPI onto, and none was invented. When the interface branches merge,
the per-surface rule in the framework decision applies to any HTTP surface
they grow. aiogram/discord.py bot transports untouched, per the decision.

## 2. Wiring — the ported machinery reaches the production loop

- **O-3 (Rust, native seam)**: `speculation.rs` in omega-core —
  `SpeculativeLedger` (store / commit-single-shot / contains / clear / len)
  and `OutputBudget` (chars counted as Unicode scalar count, matching Python
  `len(str)`; negative cap is a `CoreError::Value` with the fallback's exact
  message). PyO3 classes `PySpeculativeLedger` / `PyOutputBudget`; the
  fallback pair in `native/fallback.py`; `capabilities()` gains
  `"speculation": true` on **both** engines. The production harness shapes now
  delegate to the core: `harness.SpeculativeCache` keeps its API and lock but
  stores through `native.SpeculativeLedger`; `budget.OutputBudget` keeps its
  public shape but counts through `native.OutputBudget`. Conformance:
  `test_native_wave6_conformance.py` runs the same scenarios against both
  engines (native seam suites total: **212 passed**).
- **PA-9 host-side remainders** (deferred to this wave by W5), all in
  `omega_prime/agent/`:
  - `session_journal.py` — `JsonlDecisionLog` / `JsonlCompactionTraceLog`:
    the core logs over append-only JSONL journals. Replay on open checks
    seq continuity (`JournalCorruptError`); a torn final line (crash
    mid-append) is tolerated, a corrupt middle line is refused. The trace
    journal restores the log's bounded 1024 window from the tail.
  - `decision_api.py` — the `decision_api` request protocol: `submit` mints
    `dec-N` ids (session-key prefixed when named) and records
    `decision_requested`; `resolve` is single-shot (unknown or duplicate →
    `UnknownDecisionRequest`); rebuild-from-journal restores the open set and
    keeps the id counter ahead of every journaled id.
  - `acp_headers.py` — ACP header discipline: protocol version `1.0`, owned
    keys (`x-acp-protocol-version` / `x-acp-session-id` / `x-acp-request-id`
    + client identity) that extras can never override (case-insensitive),
    `validate_headers` returns a problem list and never raises; version
    compatibility is same-major, minor ≤ ours.
  - `auto_refine_trigger.py` — deterministic trigger over caller-supplied
    signals: cooldown first, then the `drop_failed_pair` goal decision, then
    the failure streak (defaults 3 failures / 5-turn gap). The caller owns
    calling `refine.py`'s `refine(...)` — the trigger decides, it does not
    refine.
- **Core bundle on the production agent** (`core_wiring.py`):
  `attach_core(agent, session_dir=…, session_key=…)` attaches a `CoreBundle`
  (session inbox, `DecisionApi`, compaction trace log, `AutoRetry`, turn
  boundaries, refine trigger, capability fragment) plus an `ApprovalGate` in
  its shipped posture. `OmegaPrimeAgent.__init__` calls it for every
  production agent (JSONL journals under the session dir when one exists) and
  pops two new `loop_options`: `approval_gated_tools` and
  `context_budget_tokens`.
- **Approval gate in the tool round** (`turn_tool_round.py`): when the agent
  carries an `approval_gate` and the tool name is in the host-named
  `approval_gated_tools` set, the gate is consulted per call. ALLOW passes;
  PROMPT/DENY become the problem row `approval required for tool <name>:
  <reason>` — the exact phrase the loop already maps to `approval_refused` —
  and the prompt parks as a pending approval for the HITL channel. The gate
  is consulted **only** for host-named tools (an unconfigured gate prompts on
  everything, which would refuse the world). Ungated tools and gate-less
  agents are byte-for-byte the old behaviour; both directions are tested.
- **Compression family in the run path** (`runtime.py`): with
  `context_budget_tokens` configured, `run()` first runs
  `compression_family.compress_family` over the transcript, emits the
  started/completed events into the bundle's trace log (via
  `observability_stats`), replaces the messages with the pruned outcome and
  records the plan on `agent.last_compaction_plan`. Unconfigured (the
  default) the run path is unchanged.

**Recorded divergence (bundle-attach only)**: the native `PauseGate` /
`LiveSteerChannel` are attached on the bundle but not interposed into the
loop's pause/steer path — their API shapes differ from the Python harness
shapes the loop already uses (no interrupt-aware `wait_until_resumed`), and
forcing the seam would change loop behaviour the conformance suites pin.
True wiring landed where the APIs genuinely fit (speculation, budget,
journals, decisions, gate, compression); the pause/steer interposition is a
named follow-up for the integration wave, not silently claimed here.

## 3. Matrix rows closed this wave

- **O-3** — Rust core (above), both engines, conformance green.
- **O-8** — `memory_patterns.py`: tiered-memory promotion (one step at a
  time, gated on recalls **and** age), sha256-canonical-JSON content hashing,
  `SnapshotManifest.build/verify`.
- **O-10** — `extension_seams.py`: the closed hook catalogue
  (before_model / after_tool_round / on_turn_end), manifest unknown-hook
  reporting, capability grants = declared ∩ policy.
- **H-8** — in `memory_patterns.py`: `conversation_record` shape and the
  single-writer `WriterAuthority` (claim/release; a second writer is
  refused while one holds).
- **H-9** — `gateway_patterns.py`: `DeliveryEnvelope`, the idempotency-keyed
  `DeliveryLedger` (ack / dead-letter; `state()` = acked | dead | in_flight;
  a duplicate ack settles nothing twice), `routable_kinds`.
- **PA-7** — `provider_oauth.py`: real PKCE (S256 via stdlib),
  `OAuthFlow` (authorization_code requires PKCE), `TokenRecord` holding
  vault references only, `refresh_due` with skew.
- **PA-8** — `provider_oauth.py`: `ModelDescriptor` + validated
  `ModelCatalogue` (duplicate ids and non-positive windows refused).
- **PA-10** — `orchestration_patterns.py`: `ScheduleDescriptor.heartbeat_missed`
  — a verdict, never a restart.
- **PA-11** — `orchestration_patterns.py`: `RankedPlan` + the `rank_plan`
  gate (empty plans refused).
- **PA-12** — `daemon_patterns.py`: `SessionTree` fork parentage with
  `path_to`, `PeerTicket.allows(scope, now)`, `rpc_envelope`.
- **PA-13** — `orchestration_patterns.py`: `TraceEnvelope`, `AgentSpec`.
- **E-5** — `evot_patterns.py`: evidence-gated suggestions — no evidence,
  not a suggestion; ranked by evidence weight.
- **E-6** — `evot_patterns.py`: privacy classification `handling_for` —
  unclassified fails closed to `never_echo_never_log`.
- **E-8** — `evot_patterns.py`: descriptor-first media — `media_refusal`
  judges the descriptor (hash present, kind allowed, default cap
  25,000,000 B) before any byte moves.
- **E-9** — `evot_patterns.py`: `SessionIndex` over descriptors (tag/text
  search, newest first).
- **E-10** — `evot_patterns.py`: `ForkBudget.subdivide` — integer split,
  remainder stays with the parent, never over-issued.

Pattern rows land as small deterministic helpers whose contracts are the
port (the matrix's pattern mode), each with a provenance docstring and its
contract pinned in `test_agent_wave6_patterns.py` (19 tests).
`test_agent_wave6_wiring.py` (17 tests) pins the journals, the decision
protocol, ACP headers, the refine trigger, the bundle, the tool-round gate
(both directions) and the context-budget run path end-to-end through
`OmegaPrimeAgent.run`.

## 4. Evidence

- Rust: `cargo test --workspace` **81 passed / 0 failed** locally AND on
  Texas (sources md5-verified identical — the combined hash differed only by
  locale sort order; per-file hashes all match), `cargo clippy --workspace
  --all-targets` clean on both hosts. The rebuilt abi3 module is placed at
  `omega_prime/_native.abi3.so` (git-ignored, as before).
- Python, native configuration: native seam suites **212 passed**; agent +
  harness set (wave5 ports, wave6 wiring, wave6 patterns, continual harness,
  harness) green within the combined run of **311 passed**; dashboard +
  grokbot sweep **1013 passed, 53 skipped**.
- Python, fallback-only configuration (`.so` moved aside, then restored):
  the same ten-file agent/native set **206 passed, 2 skipped** (the
  pre-existing skips). Golden-schema drift check green in both
  configurations; no contract types changed.
- Ruff: clean over all touched surfaces. Compileall: exit 0.
- Repo currency checks: `catalog --check` exit 0, `plugin --check` exit 0,
  `prompt_format --check` exit 0, `test_docs.py` + `test_public_repo.py`
  **33 passed**. `assemble-prompts.sh --check` exits 1 in this shell
  (apscheduler missing) — verified **identical on the unmodified W5 base**;
  it is the gates host's leg, not a wave regression.
- Leverage: `lead_roster_status` exit 0 (receipt
  `receipts/lead_roster_status_w6.out`); `qua_gates_run` receipt
  `receipts/qua_gates_run_w6.out` (the suite leg's 600 s timeout is the known
  baseline — no full-suite verdict is claimed).

## 5. Divergences and open items

1. Interface-service HTTP surface: none exists (finding, §1) — nothing
   migrated, nothing invented.
2. PauseGate/LiveSteerChannel: bundle-attached, not interposed (§2) —
   follow-up for the integration wave.
3. `/api/snapshot` and the approvals responses are served verbatim rather
   than modelled — their shapes are owned elsewhere (poller model /
   approval log); recorded here so the choice is visible.
4. macOS/arm64 wheel still not built (Linux x86_64 only) — carried from W3.
5. H-2 yolo: untouched; the decision is the owner's, via the main seat's
   card.
