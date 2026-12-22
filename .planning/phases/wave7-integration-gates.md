# Wave 7 — Integration, gates, merge train (prepared, not fired)

**Status: EXECUTED 2026-12-23 — awaiting main-seat verification before the tick.**
Branch `rust-core/port-wave7`, stacked on PR #187 (`rust-core/port-wave6` @ `e02b61ef`).
**PR #188** (draft, NOT merged — Duet wait). This wave's only code change is
`omega_prime/tests/test_native_wave7_integration.py` (the decision pins,
§2); everything else is verification, record, and train preparation.
**Nothing in the stack was merged.** The H-2 yolo decision is untouched:
`ApprovalGate` remains in its shipped gated-off state and nothing in this
wave depends on the outcome.

## 1. Integration verification — the stack as one body of work

All figures measured on the Wave 7 head (the Wave 6 head plus the pins
commit; Rust sources are byte-identical to Wave 6's, per-file md5-verified
against Texas).

- **Rust**: `cargo test --workspace` **81 passed / 0 failed** locally AND
  on Texas (68 unit + 3 schema + 10 loop integration; sources md5-verified
  identical per file — the only local extras are `target/` build
  artefacts). `cargo clippy --workspace --all-targets` clean on both hosts.
- **Python, native configuration**: the five native seam suites
  (contract_schema, loop, omp_port, wave5, wave6 conformance) **212
  passed**; the Wave 6 ten-file set (seam suites + wave5 ports + wave6
  wiring + wave6 patterns + continual_harness + harness) **311 passed** —
  both figures identical to Wave 6's own runs. The Wave 7 pins add
  **8 passed**.
- **Python, fallback-only configuration** (`.so` moved aside, then
  restored): the eleven-file set (ten-file set + Wave 7 pins) **214
  passed, 2 skipped** — exactly Wave 6's 206 + 2 skipped plus the 8 pins.
  The golden-schema drift check (`test_native_contract_schema.py`) is in
  the set and green in **both** configurations; no contract types changed
  anywhere in the stack.
- **Dashboard + grokbot sweep** (`pytest omega_prime/tests -k 'dashboard
  or grokbot'`): **1618 passed, 6 failed, 1 skipped** (573 s). The 6
  failures are `test_grokbot_oneclick.py` ×5 and
  `test_grokbot_state_dir.py::test_read_only_install_creates_state_skills_and_keeps_shipped_names`
  — the exact six grokbot entries in the estate's full-suite baseline
  catalogue (task 76, chunk 02). Verified directly: the same two files on
  **unmodified main @ 861e2bf7** produce the identical result (6 failed,
  63 passed). They are pre-existing, environment-shaped, and none is in a
  surface this programme touched. (Wave 6's recorded sweep figure —
  1013 passed / 53 skipped — was taken over a narrower collection and is
  not like-for-like with this `-k` sweep; the like-for-like incumbent
  comparisons are the ten-file set and seam suites above, which match
  Wave 6 exactly.)
- **Ruff**: clean over `omega_prime/native`, `omega_prime/agent`, and the
  stack's test files.
- **Repo currency checks**: `catalog --check` exit 0, `plugin --check`
  exit 0, `prompt_format --check` exit 0, `test_docs.py` +
  `test_public_repo.py` **33 passed**. `assemble-prompts.sh --check`
  exits 1 in the worktree shell (no in-tree `.venv`, so apscheduler is
  absent — the same artefact Wave 6 recorded against its base) and exits
  **0 on the main checkout**, where the venv is in place. Not a wave
  regression.
- **Leverage**: `lead_roster_status` exit 0 (receipt
  `receipts/lead_roster_status_w7.out`); `qua_gates_run` — see
  `receipts/qua_gates_run_w7.out` (evals **26/26 PASS** (exit 0), assemble **PASS** (exit 0 — the gates host's own run, which also confirms §1's worktree-shell exit 1 is the local venv artefact), suite leg **timed out at the helper's 600 s bound (exit 127)** — the recorded baseline since the census; the helper's gates verdict is ok:false on the suite leg alone.).

No full-suite verdict exists and none is claimed: the gates suite leg
times out at the helper's 600 s bound, the recorded baseline since the
census.

## 2. The interposition decision — DECIDED: do not interpose

Wave 6 recorded that the O-2 core classes `PauseGate` /
`LiveSteerChannel` were "bundle-attached but not interposed into the
loop's pause/steer path (API-shape divergence)" and left interposition
as an integration-wave follow-up. Wave 7 read the code and decided the
question. **The end state is: not interposed, deliberately — and one
half of Wave 6's sentence was wrong.**

**Correction first.** The classes are not attached on the bundle.
`CoreBundle` (`omega_prime/agent/core_wiring.py`) has exactly seven
fields — inbox, decisions, trace_log, auto_retry, turn_boundaries,
refine_trigger, capabilities — and `attach_core` sets only
`agent.core_bundle` and `agent.approval_gate`. Nothing anywhere in
production constructs `native.PauseGate`, `native.LiveSteerChannel`, or
`native.TurnCycle` (grep over `omega_prime/`, tests excluded: no hits
outside `omega_prime/native/`). The classes are served through
`omega_prime.native` and consumed by the turn-cycle driver. A
corrective note has been appended to PR #187's body; this record is the
full account.

**Why interposition into the production loop is wrong, from the code:**

1. **The two pause contracts are opposite shapes, by design.**
   pyo3-contract.md binds the core: "Never block the event loop" —
   Python-facing calls complete synchronously from in-memory state or
   return a handle to poll. The core gate honours it: it is a
   poll-driven state machine (`pause` / `resume` / `hold` /
   `release_hold` / `paused` / `transitions`) with **no blocking wait
   and no listener subscription**. The production loop's pause contract
   is a blocking park: `conversation_loop` calls
   `pause_gate.wait_until_resumed(agent.interrupt)` at the top of every
   iteration (and in `_engine_preempted`), and `harness.wrap_tools`
   calls it before every tool execution — a wait that parks the loop
   thread, wakes on resume, and escapes on interrupt **without
   releasing the gate**. That protocol is `harness.PauseGate`'s
   (threading.Condition + `on_change` listeners), and only its.
   Interposing the core gate would require a Python adapter that
   re-implements the parking semantics around it — the load-bearing
   behaviour would still be Python, the core gate would be reduced to
   a state store behind an FFI hop, hosts' `on_change` subscriptions
   would silently stop firing, and the estate would carry two pause
   state machines where the loop's hosts already speak one.
2. **The steering protocols answer different questions.**
   `LiveSteerChannel` is a claim/settle protocol (`begin_claim` /
   `accept` / `reject`, deferred queues, settle-exactly-once) built for
   an **external split-phase driver** that claims steering batches at
   turn boundaries. The production loop has no external claimer: it
   drains its own queues at boundaries (`_fold_queued_steer`,
   `drain_steer`). Its steering invariants live in `PromptQueue` and
   are security-relevant: steering is **credential-bound** (the token
   authorizes, never the origin label — an unauthorized steer raises
   `PermissionError`), with steer priority and bounded-steer fairness,
   all pinned by the landed conformance suites. The channel has no
   credential surface at all; routing production steering through it
   would strip those invariants and replace them with a claim the loop
   makes to itself and immediately accepts — protocol costume, not
   integration.
3. **The classes are interposed where they belong.** Their consumer is
   the turn cycle: `TurnCycle.action(gate_engaged=...)` parks before a
   model call and before a tool batch while the gate is engaged,
   steering stays parked until after the tool batch, and claims settle
   exactly once — proven by the Wave 4 conformance suite (60 tests)
   inside the 212-test seam run above. The production `RunHandle` loop
   and the core `TurnCycle` are two drivers of the same PR #149
   contract; swapping the production driver for the turn cycle is an
   engine replacement (the estate's production caller drives
   `RunHandle`), not a gate interposition, and is not this programme's
   remaining scope.
4. **Attaching them to the bundle anyway would contradict the wiring
   module's own principle** — "a port nobody calls is inventory, not
   capability" (`core_wiring.py`). The bundle carries what the loop
   path consumes; pause/steer are not among its consumers, so they do
   not belong on it.

**The decision is pinned, not just written.**
`omega_prime/tests/test_native_wave7_integration.py` (8 tests, green in
both configurations) pins the five facts above: the core gate's poll
surface and the absence of `wait_until_resumed`/`on_change` on both
engines; the harness gate's blocking contract incl. interrupt escape;
the channel's claim/settle surface and lack of any credential entry
point, against `PromptQueue`'s proven credential binding; the turn
cycle parking on an engaged gate; and the bundle's exact field set with
`attach_core` leaving `agent.pause_gate` unset. Any future change that
alters one of these facts fails the suite and must revisit this
decision on purpose.

## 3. Port-matrix closure — 50 of 50 rows accounted for

Every row of `port-matrix.md` now carries a landed disposition. PRs are
the stack cars: #183 (W3), #184 (W4), #186 (W5), #187 (W6), #188 (W7).

| Row | Disposition |
|---|---|
| O-1 | **Landed** #184 — `turn_cycle` in omega-core (split-phase driver; pause gate consulted before each model call and tool-call start) |
| O-2 | **Landed** #184 — `pause_gate` + `live_steer` in omega-core; end state per §2 (consumed by the turn cycle; not interposed into RunHandle) |
| O-3 | **Landed** #187 — `speculation.rs`; production `harness.SpeculativeCache` + `budget.OutputBudget` delegate to the core |
| O-4 | **Landed** #184 — `dispatch` + `schema_validate`; execution still returns through the HostBridge (mechanics only, by design) |
| O-5 | **Landed with recorded exclusion** #184 — `diff`/`edit` primitives ported; omp's `shell`/`vfs`/`builtins` crates deliberately **not** ported: process/FS-bound, they belong host-side of the HostBridge (W4 record §O-5, divergence 4) |
| O-6 | **Landed** #186 — `compact.rs` mechanics under the landed Python planner; deterministic estimator divergence recorded (W5 divergence 1) |
| O-7 | **Landed (pattern, per matrix)** #186 — dialect/auth patterns in `provider_adapters.py`; the provider catalogue was not ported wholesale, by the matrix's own terms |
| O-8 | **Landed (pattern only, per matrix)** #187 — `memory_patterns.py` (tiered promotion, snapshot manifests); Substrate remains the store of record (P3) |
| O-9 | **Landed (pattern only, per matrix)** #186 — `wire_protocol.py`; transport stays with task 76's JetStream taxonomy |
| O-10 | **Landed (pattern, per matrix)** #187 — `extension_seams.py` (closed hook catalogue, capability grants = declared ∩ policy) |
| H-1 | **Landed** #186 — `loop_deltas.py` (deltas only; the loop itself was not re-ported) |
| H-2 | **Landed, authority withheld** #186 — full mechanics in `approval.py`; every yolo enable path raises unless the gate is constructed `yolo_owner_approved=True`. **Adoption is the owner's pending decision** (card presented by the main seat); this wave built nothing on it |
| H-3 | **Landed** #186 — `auxiliary_resilience.py` |
| H-4 | **Landed (pattern layer)** #186 — adapter families + credential pool in `provider_adapters.py`; live provider clients explicitly remain with the older programme's #150 / draft PR #175 lane (W5 record) |
| H-5 | **Landed** #186 — `code_execution.py`, estate posture: injected runner only, no subprocess/shell/socket in the module |
| H-6 | **Landed** #186 — `memory_manager.py` (contracts + routing; store of record stays Substrate per P3) |
| H-7 | **Landed** #186 — `compression_family.py`, composing with (not replacing) the landed planner; wired onto the run path in #187 behind `context_budget_tokens` |
| H-8 | **Landed (pattern only, per matrix)** #187 — `conversation_record` + `WriterAuthority` in `memory_patterns.py` |
| H-9 | **Landed (pattern only, per matrix)** #187 — `gateway_patterns.py` (delivery envelope + idempotency-keyed ledger) |
| PA-1 | **Landed** #183 — contract types discipline in `omega-core/types.rs` |
| PA-2 | **Landed as convergence** #186 — `response.rs` ResponseAssembler on the one engine; no second loop engine was built (matrix's named risk, resolved by convergence) |
| PA-3 | **Landed** #186 — tool pairing + result messages in `response.rs` |
| PA-4 | **Landed** #186 — `abort.rs` (carried from its W4 matrix order into W5 by wave structure, flagged in both records) |
| PA-5 | **Landed** #183 — `scripted.rs`, the conformance suite's deterministic driver |
| PA-6 | **Landed** #186 — `sse.rs` (incl. the chunk-final `\r` rule) + retry-after resilience in `retry.rs`; provider clients stay Python (P1) |
| PA-7 | **Landed (pattern, per matrix)** #187 — `provider_oauth.py` (real PKCE S256, vault-reference tokens only) |
| PA-8 | **Landed (pattern, per matrix)** #187 — `ModelDescriptor` + validated `ModelCatalogue` in `provider_oauth.py` |
| PA-9 | **Landed** #186 + #187 — `session_engine.rs` mechanics (W5 sub-split as the matrix anticipated); host-side remainders (JSONL journals, `decision_api` protocol, ACP headers, `auto_refine_trigger`) landed in W6 as the W5 record assigned them |
| PA-10 | **Landed (pattern only, per matrix)** #187 — `ScheduleDescriptor.heartbeat_missed` (a verdict, never a restart) |
| PA-11 | **Landed (pattern only, per matrix)** #187 — `RankedPlan` + `rank_plan` gate |
| PA-12 | **Landed (pattern only, per matrix)** #187 — `daemon_patterns.py` (session tree, peer tickets, rpc envelope); coordination surface, not a port, per the matrix |
| PA-13 | **Landed (pattern only, per matrix)** #187 — `TraceEnvelope`, `AgentSpec` |
| PA-14 | **OUT, per matrix** — host UI/CLI (`pa-tui`, `pa-cli`); Omega Prime's surfaces are its own. No code, by the matrix's own ruling |
| E-L1…E-L6 | **Landed before this programme** (PR #149, 2026-12-17 programme) — baseline, not re-ported; E-L1 is the PyO3 invariant surface the whole stack binds to |
| E-0 | **Consumed** — NAPI bridge design precedent, absorbed by Wave 2's architecture |
| E-1 | **Landed** #186 — Evot provider trait shape in `provider_adapters.py` (direct port under the 2026-12-23 07:13 ruling) |
| E-2 | **Landed** #186 — `retry.rs` (overflow phrase tables verbatim; explicit-jitter divergence recorded) |
| E-3 | **Landed** #186 — `tool_registry.rs` (presented names, `{{refs}}`, truncation/caps) |
| E-4 | **Landed** #186 — `spill.rs` (carried from its W4 matrix order into W5, flagged in both records; sync-`std::fs` divergence recorded) |
| E-5 | **Landed** #187 — evidence-gated suggestions in `evot_patterns.py` |
| E-6 | **Landed** #187 — privacy classification `handling_for`, fail-closed, in `evot_patterns.py` |
| E-7 | **Landed** #186 — `observability_stats.py` (TranscriptStats family) |
| E-8 | **Landed** #187 — descriptor-first media refusal in `evot_patterns.py` |
| E-9 | **Landed** #187 — `SessionIndex` in `evot_patterns.py` |
| E-10 | **Landed** #187 — `ForkBudget.subdivide` in `evot_patterns.py` |

Mode note for the Evot W6 rows (E-5/E-6/E-8/E-9/E-10): after the
owner's 2026-12-23 07:13 ruling flipped Evot to direct port, these rows
landed as contract ports — Omega Prime's own deterministic
implementations carrying Evot's contracts, the same character as W5's
E-1 (trait shape) and E-7 (stats family). Recorded here so the mode is
visible rather than implied.

**Closure verdict: 50/50.** The arithmetic the table supports:
50 rows = **42 landed in this programme's stack** (oh-my-pi 10 +
hermes 9 + prime-agent 13 + Evot remainder 10, in PRs #183–#188) +
**7 landed before this programme or consumed** (E-L1…E-L6, E-0) +
**1 explicitly out** (PA-14). The exclusions inside O-5 and H-4 carry
their reasons on their own wave records, and H-2's mechanics are among
the 42 while its authority remains the owner's. No row is silently
missing.

## 4. The merge train — PREPARED, not fired

Stack order and state, verified 2026-12-23 after this wave's body
updates:

| PR | Branch → base | Head | Mergeable | CI | Review |
|---|---|---|---|---|---|
| #183 | `rust-core/foundation` → `main` | `3ff8caf5` | MERGEABLE | no verdict — never executed | no verdict |
| #184 | `rust-core/port-oh-my-pi` → `rust-core/foundation` | `73ede5d5` | MERGEABLE | no verdict — never executed | no verdict |
| #186 | `rust-core/port-wave5` → `rust-core/port-oh-my-pi` | `356eb87d` | MERGEABLE | no verdict — never executed | no verdict |
| #187 | `rust-core/port-wave6` → `rust-core/port-wave5` | `e02b61ef` | MERGEABLE | no verdict — never executed | no verdict |
| #188 | `rust-core/port-wave7` → `rust-core/port-wave6` | this wave | MERGEABLE (at filing) | no verdict — never executed | no verdict |

- **No rebase was needed**: `origin/main` is still `861e2bf7`, the exact
  commit the foundation branched from (merge-base(main, foundation) =
  `861e2bf7`), and every branch still sits exactly on its parent's head
  (ancestry chain verified). The train is current as stacked.
- **CI state, read honestly**: every check on #183/#184/#186/#187 shows
  "fail", and **not one of those jobs executed**. Sampled jobs across
  all four PRs (docs, lint, eventstream, image, the review check) have
  `runner_name: ""` and zero steps: the hosted `ubuntu-latest` leg never
  provisioned a runner (jobs either failed within seconds or sat queued
  ~48 minutes and were failed unassigned). This matches the estate
  record — the hosted-runner leg is down (GitHub billing problem) and
  the org's self-hosted runners do not carry the `ubuntu-latest`
  label. A red check that never ran is neither a code failure nor a
  pass; **no CI verdict exists for any car**, and the local + Texas
  evidence in §1 is what the train currently stands on.
- **Review state**: the Ultrathink Muse Review check likewise
  never ran (no runner, no steps, no review body, no score). No 5/5
  exists for any car and none is claimed. Per Duet's instruction the
  estate is **temporarily waiting for the new Ultrathink release** so
  Code Review can continue; review-dependent merging stays held until
  it lands and a real review finishes.
- **Hold conditions recorded on every PR body** (#183/#184/#186/#187
  appended by this wave; #188 carries the section from creation):
  (1) Duet's Ultrathink release wait; (2) executed green CI required —
  the current reds are non-executions, not verdicts; (3) a real review
  verdict required — none exists. **The train fires only when all
  three clear, in stack order, and firing it is not this wave's call.
  Nothing was merged.**

## 5. Divergences and open items

1. Interposition: decided against, with evidence and pins (§2) — this
   closes Wave 6 §5 item 2 as a decision, not a deferral.
2. Wave 6 §2's "bundle-attached" wording: corrected (§2, and on PR
   #187's body).
3. CI/review legs have never executed on any stack PR (hosted-runner
   leg down; review service awaiting the Ultrathink release) — the
   train's hold is infrastructural, not code-shaped (§4).
4. macOS/arm64 wheel still not built (Linux x86_64 only) — carried
   from W3, unchanged.
5. H-2 yolo: untouched; the decision remains the owner's, pending on
   his card. `ApprovalGate` ships gated-off exactly as W5/W6 left it.
6. The 6 grokbot baseline failures (§1) pre-date the stack and are
   catalogued estate baseline; fixing them is not this programme's
   scope.
