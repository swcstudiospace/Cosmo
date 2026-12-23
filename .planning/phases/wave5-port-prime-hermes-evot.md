# Wave 5 — Port prime-agent + hermes-agent + Evot

**Status: EXECUTED 2026-12-23 — awaiting main-seat verification before the tick.**
Branch `rust-core/port-wave5`, stacked on PR #184 (`rust-core/port-oh-my-pi` @ `73ede5d5`).
Scope read from `port-matrix.md`'s Order column, per the commission: the prime-agent
rows ordered to W5, the hermes-agent rows ordered to W5, the Evot rows ordered to W5
(direct port under Ove's 2026-12-23 07:13 ruling), plus PA-4 and E-4 (Order=W4 in the
matrix, carried into W5 by wave structure and flagged by the W4 executor), plus the
oh-my-pi rows O-6/O-7/O-9 ordered to W5.

## Rows landed

### prime-agent (Rust core, R-tier — native + fallback parity)

- **PA-2** (`pa-agent` loop) — landed as **convergence, not a second engine**: pa-agent's
  turn loop is a second reference implementation of the same loop omp's O-1 descends
  from, and W4's `TurnCycle` already serves it. What PA-2 adds is `response.rs`'
  `ResponseAssembler` — the split-phase (prepare/execute/finalize) assembly of streamed
  provider events into the contract message shape — bound to the PR #149 contract types.
  No contract types changed; the golden schema is untouched and its drift check green.
- **PA-3** (`pa-agent` tool calling) — `response.rs`: `validate_tool_pairing` (duplicate
  call id / orphan result / duplicate result / missing result, reported in call order
  then result order) and `tool_result_message`, on top of W4's dispatch + schema
  validation.
- **PA-4** (`pa-agent` streaming + abort) — `abort.rs`: sticky idempotent `AbortFlag`,
  `ABORT_ERROR_MESSAGE = "Request was aborted"`, `settle_post_turn` classification,
  `poll_unless_aborted`, `aborted_assistant_message` (partial content preserved, zero
  usage shape, stopReason "aborted"). Carried from W4 per the wave-structure flag.
- **PA-6** (`pa-ai` streaming core) — `sse.rs`: faithful port of pa-ai's `SseDecoder`
  including the chunk-final `\r` CRLF rule; resilience patterns (retry-after parsing:
  `retry-after-ms` → seconds → HTTP-date via `days_from_civil`) landed in `retry.rs`.
  Provider clients stay Python (P1) — see E-1/H-4/O-7 below.
- **PA-9** (`pa-core` session engine) — sub-split as the matrix anticipated, all in
  `session_engine.rs`: `SessionInbox` (caps 512 items / 4 MiB, refusal messages
  byte-identical), `TurnBoundaryLog` (one open boundary), `AutoRetry` (quick/backup
  reasons, budget, end event forces `final_error` null on success), `DecisionLog`
  (append-only, seq from 1), `goal_continuation_decision` (pure; gate order ownership →
  owed → unsettled → mint; `drop_failed_pair`), `fork_notice_message` /
  `branch_has_notice` (backslash→slash normalization), `SemanticEdgeLog` (turn-retry
  preparation suppresses the duplicate `request_started`; child events carry the last
  request id), `CompactionTraceLog` (bounded 1024, oldest evicted). **Host-side
  remainders deliberately not ported**: the JSONL journals/ledgers behind these
  mechanics, the `decision_api` request protocol, ACP headers, and the
  `auto_refine_trigger` surface — they are host integration, not engine mechanics, and
  belong with the W6 wiring wave.

### hermes-agent (Python ports)

- **H-1** conversation-loop deltas — `omega_prime/agent/loop_deltas.py`: init-split
  chain setup, the fallback notice, per-rung api_mode recomputation, route-state
  rebinding shape. Deltas only — the loop itself already lives in
  `conversation_loop.py` and was not re-ported.
- **H-2** tool approval machinery — `omega_prime/agent/approval.py`: the gate
  (rule → preapproved → yolo → prompt; `check` never blocks, prompts register as
  `PendingApproval`), `YoloState` ported function-for-function from Hermes
  `approval/yolo.py`, `NotifyLease` (background prompts ride the dispatch-published
  callback; release cancels its pending entries with "background task ended"; no
  transport = fail closed). **Yolo semantics are NOT adopted**: every yolo enable path
  on the gate raises `YoloNotEnabledError` unless the gate is constructed with
  `yolo_owner_approved=True`. See the prepared owner decision at the end of this record.
- **H-3** auxiliary client resilience — `omega_prime/agent/auxiliary_resilience.py`:
  fallback chain walk with named refusals, health quarantine (transient reasons 60 s;
  long default `None`), the rate-limit ladder (1 same-credential retry, base 1 s /
  cap 4 s, declared cooldown > 5 s not waited out), structured-output capability
  memory, stream watchdog.
- **H-4** provider adapters — in `omega_prime/agent/provider_adapters.py` with O-7/E-1:
  adapter-family descriptors and the credential pool (stable entry identity across
  token refresh, round-robin rotation, exhaustion/restore). Live provider clients are
  not in this row; the older programme's #150 providers debt / draft PR #175 covers
  that layer and this module is the pattern layer it plugs into.
- **H-5** code execution — `omega_prime/agent/code_execution.py`: lifecycle + RPC
  mechanics (numbered request dicts, error-as-response), output sanitize/spill/truncate
  shaping, timeout/interrupted envelopes. **Posture: the estate's, not Hermes'
  defaults** — execution exists only through an injected runner (the gated estate
  seam); the module contains no subprocess, shell, or socket code; no network or
  ambient credentials are implied by anything here.
- **H-6** memory manager + providers — `omega_prime/agent/memory_manager.py`: the
  provider contract (Hermes' method surface), the manager's owner discipline
  (write-side hooks reach the owner provider alone; a failing provider is dropped,
  never fails the turn), `SessionMemory` buffer shape, `CommittedScopeVersions`.
  The store of record stays Substrate/Python per architecture P3 — contracts and
  routing only.
- **H-7** compression family — `omega_prime/agent/compression_family.py`: prune
  (O-6 mechanics) → plan (`compaction_planner.plan_compaction`) → E-7 events. It
  **composes with** the landed planner and does not replace it; the planner remains
  the single summarization decision-maker.

### Evot (direct port per the 2026-12-23 07:13 ruling)

- **E-1** provider layer — the trait shape (StreamConfig with pre-call window
  clamping, StreamOutcome) in `provider_adapters.py` with H-4/O-7.
- **E-2** retry machinery — `retry.rs` (Rust R3) + fallback parity: RetryPolicy
  (2 s initial, 2× multiplier, 30 s cap, ±20% jitter), Evot's overflow phrase tables
  ported verbatim (31 overflow phrases; "rate limit" / "too many requests" /
  "throttl" veto), error classification, `should_retry` with the api-class overflow
  veto, retryable-status extraction.
- **E-3** engine tools — `tool_registry.rs`: canonical-name registry with per-model
  presented names (a model string containing "claude" sees `claude_name`),
  `resolve_tool_refs` (`{{name}}` placeholders; unknown names emitted verbatim minus
  braces; unterminated placeholders verbatim), alias normalization, error/text
  truncation (10 000 / 5 000 head-tail), tool-result content capping.
- **E-4** spill — `spill.rs`: 100 000-byte threshold, 4 000-byte newline-cut preview,
  key sanitization `[A-Za-z0-9_-]` else `_`. Carried from W4 per the wave-structure flag.
- **E-7** observability — `omega_prime/agent/observability_stats.py`: the
  TranscriptStats family (7 kinds, `kind_str` / `to_item` / `try_from_item`
  round-trip; unknown kind or schema mismatch decodes to `None`), plus a StatsLog
  with report aggregations.

### oh-my-pi (W5-ordered rows)

- **O-6** compaction — `compact.rs` (Rust R4 mechanics under the landed Python
  planner): usage-anchor trust rules, context-token calculation (explicit
  `contextTokens` wins; else total or billable sum minus orchestration),
  transcript estimation from the anchor, budget slicing (last message always kept),
  superseded-read pruning (key = tool name + content hash of canonical args),
  uneventful-result pruning (≥50 tokens), content-hash message token cache.
  `capabilities()` now reports `"compact": true` on both engines.
- **O-7** provider layer — dialect/auth *patterns* in `provider_adapters.py`
  (bearer / x-api-key / api-key presentations, base-URL normalization, api-mode
  families). The provider catalogue was not ported wholesale.
- **O-9** wire protocol — `omega_prime/agent/wire_protocol.py`: patterns only
  (length-prefixed framing, versioned envelope, refusal-as-data). Transport stays
  with task 76's JetStream taxonomy, as the matrix directs.

## Evidence

- Rust: `cargo test -p omega-core` — **75 passed, 0 failed** (62 unit incl. all W5
  modules + 3 schema + 10 loop integration), locally **and on Texas** (sources
  md5-verified identical, 30 files). `cargo clippy --workspace --all-targets` clean
  on both hosts. Release cdylib built and placed as `omega_prime/_native.abi3.so`.
- Python, native configuration (module present): W5 conformance **108 passed**;
  W3+W4 native suites included in the combined run — **197 passed, 0 failed**.
- Python, fallback-only configuration (module moved aside): **99 passed, 2 skipped**
  (the 2 skips are pre-existing W3/W4 conditional skips), golden-schema drift check
  green in both configurations.
- Python ports: `test_agent_wave5_ports.py` — **30 passed** (H-1…H-7, O-9, E-7,
  provider patterns, RPC/lifecycle, memory contracts).
- Ruff clean on every touched file; compileall clean.
- Repo currency checks: `catalog --check` 0, `plugin --check` 0,
  `prompt_format --check` 0, `assemble-prompts.sh --check` 0,
  `test_docs.py` + `test_public_repo.py` 33 passed.
- Leverage pass: `qua_gates_run` + `lead_roster_status` via the omega helper —
  receipts `receipts/qua_gates_run_w5.out`, `receipts/lead_roster_status_w5.out` in
  the programme folder. Result (identical profile to Waves 3 and 4): evals **26/26
  PASS** (exit 0), assemble **PASS** (exit 0), suite leg **timed out at the helper's
  600 s bound (exit 127)** — the recorded baseline; no full-suite verdict exists and
  none is claimed. `lead_roster_status` exit 0.

## Divergences (recorded, per the rules)

1. **Deterministic token estimator vs BPE** (O-6): omp's production counter is a
   native BPE tokenizer; the core uses the shared deterministic estimator
   (ceil(chars/4) + 4/message) so both engines agree byte-identically. Counts are
   the port's contract, not omp's production counts.
2. **Explicit jitter sample** (E-2, H-3): Evot/Hermes draw jitter randomly; the port
   takes the sample as an input (default 0.5 = the mean) for cross-engine
   determinism.
3. **Synchronous spill** (E-4): `std::fs` where Evot is tokio — executor differs,
   mechanics identical.
4. **Atomic abort flag** (PA-4): an `Arc<AtomicBool>` where pa-agent uses a tokio
   watch channel — sticky/idempotent semantics identical.
5. **Spill I/O error text** (E-4): both engines raise `ValueError("spill io: …")`,
   but the OS error rendering inside the message is the host runtime's own
   (Rust `io::Error` Display vs Python `OSError` str). Type and prefix are asserted
   in conformance; the inner rendering is executor-level, like (3).
6. **DecisionLog / CompactionTraceLog `at` field**: wall-clock by design in both
   engines; conformance compares records with `at` stripped.
7. **PA-9 host-side remainders** not ported (see PA-9 above) — W6 wiring scope.
8. **H-2 yolo**: mechanics ported, enable owner-gated — the prepared decision below.
9. No contract types changed; the golden schema is untouched.

## Prepared owner decision — H-2 (Hermes "yolo" approval semantics)

**What yolo would change.** Hermes' approval gate has a per-session bypass: once a
session is flagged yolo, tool calls that would otherwise prompt are allowed without
asking. The flag can be toggled live, persisted across restarts (a persisted ON
restores the bypass in a fresh process), seeded once at launch (`--yolo`), restored
by the gateway (including restoring OFF), and transferred when a session rotates
(compression/branch). A frozen process-level `--yolo` skips restores entirely.
Adopting it as-is would mean any surface that can set the flag can silence approval
prompts for that session — a standing hole in the §7.4-style gate posture the
interface programme established (write/send/deploy/claim/approval actions gate).

**What was built instead.** All of the mechanics, none of the authority:
`approval.py` ports the full toggle/restore/transfer/lease contract, but the gate is
constructed with `yolo_owner_approved=False` by default and every enable path
(enable / toggle / restore) raises `YoloNotEnabledError` — "yolo bypass is not
enabled for Omega Prime: the H-2 owner decision (Wave 5) has not approved it;
approvals still gate". A frozen launch yolo also requires the owner flag. With the
flag off, `is_session_yolo_enabled` is always False and the gate's order (rule →
preapproved → prompt) is exactly the estate's current posture. Tests prove both
sides: enable attempts raise and prompts still fire; an owner-approved gate allows
via yolo with `decided_by="yolo"` on the record.

**The two options for Ove's card.**
- **Option A — Keep yolo disabled (recommended).** The mechanics stay in the tree,
  owner-gated off. Approvals keep gating every session; nothing changes
  operationally. The flag can be revisited per-surface later with its own ruling.
- **Option B — Enable yolo under owner control.** Gates may be constructed with
  `yolo_owner_approved=True` (per-surface, in code, never from session input), so a
  surface Ove names can offer the per-session bypass with its persistence/transfer
  semantics. Sessions could then run unprompted until toggled off or rotated away.

## Merge posture

Draft PR stacked on #184; **not merged** — Duet's Ultrathink-release wait holds the
merge train, and the Omega Prime exemption is recorded on the PR. No 5/5 claimed.
