# W4 Receipt — Learning Continuum Test (Cosmo Trading Component)

**Wave:** W4 — Learning continuum test (build plan §9-W4; the §7 examination)
**Branch:** `feat/trading-w4-learning-continuum` (from origin/main `bb8949ed`, which contains the W3 merge `28478a92`)
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; no wallet keys; no exchange credentials; no network; Rust only. Clean-room: no PumpDesk code.
**Realm pre-flight:** PROVEN before coding (receipt `evidence/Cosmo-binding-receipt-2026-12-24-provision.json`, fresh probe pass).

## What landed

All in the Rust crate `cosmo_host/native/trading_core/`:

- **`learning` (new module)** — the Learning Continuum Bridge (§4.7 shape, in-crate per the task's W4 scope; the plan's Elixir shell is W5's integration surface, same honest limit as W2/W3):
  - **Lesson schema** — `Lesson` is structured data, never free-text only: `observation → hypothesis → action → outcome → evidence → confidence_bps → scope{instrument, regime} → recorded_ts / expires_ts` as separate typed fields. `EvidenceRef` mandates run id + input data hash + receipt refs (`halt_receipt:<seq>`, `event:<id>`). `lesson_id` is a SHA-256 over the lesson's canonical content, recomputed on verify — a tampered lesson fails its own id check. Confidence and the hypothesis/action/outcome text are derived deterministically from the governor's `HaltKind` (`lesson_shape`), so the same fault always teaches the same lesson shape. TTL 30 days; expired lessons are retained for audit but never recalled or applied.
  - **Capture** — `capture_from_receipts` converts a run's governor `HaltReceipt` log into lessons, one per receipt; the W3 source-disagreement `LessonCandidate` is the primary feed (its event ids are cited as evidence; candidate-bearing lessons carry 7500bps confidence vs 5000bps for single-limit trips). `capture_from_backtest` delegates with the backtest's own `run_hash` as run id and `input_archive_sha256` as data hash, so every lesson is traceable to the exact replay that taught it. Book-scoped halts (daily loss, drawdown, global kill) scope to instrument `"BOOK"`.
  - **Lesson ledger** — in-crate, in-memory, insertion-ordered, deduplicated by lesson id (capture is idempotent). `record` refuses — with the reason — any lesson with an empty schema field, an empty scope, missing evidence (no run id / data hash / receipt ref), confidence > 10000, or an id that does not match its content. An evidence-less "lesson" is logging, not learning, and cannot enter the ledger.
  - **Recall exam** — `recall_exam` cold-queries by instrument/regime, then `verify_lesson` checks each recalled lesson against an `EvidenceSource` (the run it claims to come from): id integrity, run id match, data hash match, and every cited receipt ref resolving to a real halt receipt / candidate event id in that run.
  - **Apply exam** — `lesson_gate` consults the ledger before a trade in a scope: a live lesson for exactly that (instrument, regime) blocks the trade and the block names the lesson id (highest confidence wins, earliest recorded breaks ties — deterministic). `ApplyExamReport::delta_attributable` is true only when behaviour changed AND blocks occurred AND they name specific lessons.

## The exam (§7) — three-part verdict

The exam harness is the module's test suite (Texas, this worktree). Training run: a fresh governor checks two reference ticks for PLUME — CoinMarketCap 10.00 vs Pyth 11.00 (10% > the config's 5% tolerance) — and fires exactly one `SourceDisagreement` halt carrying a lesson candidate.

| Part | Verdict | Evidence |
| --- | --- | --- |
| (a) Lessons ledgered with evidence? | **PASS** | `exam_a_lessons_ledgered_with_evidence`: capture ledgers exactly 1 lesson — scope PLUME / `source_disagreement`, all schema fields populated, evidence = run id + data hash + 3 refs (the halt receipt seq and both disagreeing event ids), confidence 7500bps, expiry = recorded + 30d, id intact. `ledger_refuses_evidence_less_lessons` and `capture_is_idempotent` also pass. |
| (b) Recall accurate against the ledger? | **PASS** | `exam_b_recall_verifies_against_evidence`: cold query (PLUME, source_disagreement) recalls 1, verifies 1, 0 failures against the training run as evidence source; wrong-instrument and post-expiry queries recall nothing. `exam_b_tampered_lesson_fails_verification`: a lesson with an altered data hash fails id integrity, and an intact lesson fails against a wrong-run source. |
| (c) Apply exam shows a delta attributable to specific lessons? | **PASS** | `exam_c_apply_delta_attributable_to_specific_lesson`: held-out scenario (timestamps +7 days, price 20 — data capture never saw) run twice through a fresh governor + paper broker. Recall OFF: the trade fills (1 fill). Recall ON: the lesson gate blocks it (0 fills, 1 block) and the block names the training lesson's exact `lesson_id`. `exam_c_no_lesson_no_delta` is the control: with an empty ledger the ON run fills exactly like OFF, so the delta cannot be an artefact of the harness. |

**Overall: the §7 exam passes all three parts** — within the bounded scope stated under Honest limits. This is a real, failable pass: each part has a test that would fail if capture dropped evidence, recall mis-verified, or the gate blocked without attribution (and the control test would catch a harness that manufactures deltas).

## Verification

- `cargo test` (trading_core, this worktree): **118 lib + 3 bin = 121 passed, 0 failed** (W3's merged tree carried 108 lib + 3 bin on its final gate head; the +10 here are main's intervening merges plus this wave's 7 learning tests — the learning tests are: exam_a, ledger_refuses_evidence_less, capture_is_idempotent, exam_b, exam_b_tampered, exam_c, exam_c_no_lesson control).
- `cargo clippy --all-targets -- -D warnings`: **clean**.
- `learning.rs` is `rustfmt`-clean (`rustfmt --check` passes on the new file; pre-existing fmt drift in W1-era files was left untouched, per the W3 receipt's lesson).
- Defects found during the build, fixed at root: (1) the held-out execution first used price `"20.00"`, which the money parser rejects (`invalid decimal`) — the governor's own tests use plain integer price strings; the exam now uses `"20"`, and the rejection surfaced by temporarily printing the governor's rejection code rather than assuming the cause. (2) The first expiry assertion used the wrong base timestamp (disagreement receipts stamp the later tick of the pair); the test now derives the bound from the lesson's own `expires_ts`.

**Leverage pass (via `custom.cosmo` helper, production host — host healthy this wave):**
- `qua_gates_run`: ok: true — mix_test exit 0 (617 passed), cargo_test exit 0, cargo_test_trading exit 0. (The host runs its gates against the production tree on main, not this worktree; the worktree's own cargo numbers are the ones above.)
- `qua_secret_scan`: ok: true, zero findings.
- `qua_supply_chain_check`: verdict ok, no unpinned dependencies (cargo_lock and mix_lock present). The learning module adds **no new dependency** — it uses only the crate's existing `serde`, `serde_json`, `sha2`.
- `lead_roster_status`: the five supervised connections (core, ultrathink, substrate, swarm, realm) alive; continuum ledger at 1,661 receipts at call time.

## Honest limits

- The lesson ledger is in-crate and in-memory; Databend persistence is W5's integration surface (the same limit W2 recorded for the PnL ledger and W3 for the receipts log). Nothing here claims persistence across a host restart.
- Capture is driven from halt receipts: the bridge learns from what the governor receipts. A run with no halts teaches no lessons — capture does not (yet) mine fills or PnL outcomes for lessons; that is a strategy-analytics question beyond this wave's exam scope.
- The apply exam's behavioural surface is the lesson gate on (instrument, regime): block/allow with lesson attribution. Sizing modulation (e.g. halving size on a lower-confidence lesson) is not implemented and is not claimed; the measured delta is halts/admissions, one of the three delta classes §7 names (risk decisions, halts, sizing).
- The training and held-out scenarios are constructed fixtures in the sample-archive conventions (same `price_tick` construction as the W1–W3 suites), not a replay of the committed PLUME sample archive: the archive's governed backtest path never trips a disagreement halt, so it cannot serve as the training run. The exam's training data and held-out data are disjoint by construction (different timestamps, different prices, different data hash).
- No Elixir/NIF surface exposes the bridge yet — host integration is W5, as in W2/W3.

## Gate-continuation addendum — review round-1 head repaired (2026-12-25)

The Muse Review driver's round-1 push (head 068ef3b8) carried substantive
findings, all kept entire: (1) `compute_id` now hashes every lesson field
(length-prefixed) — hypothesis/action/outcome/confidence/expiry could
previously be altered under an "intact" id; (2) clearing receipts
(DrawdownReset, KillSwitchesReset, InstrumentHaltCleared) are no longer
captured as blocking lessons, and reset kinds got their own regime names.
The pushed head failed host CI at the clippy step: the widened
`compute_id` took 9 arguments (`clippy::too_many_arguments`, -D warnings).
Repaired at the root by this seat without touching the findings: the hash
inputs are grouped into a single `LessonIdParts` struct (one definition
shared by capture, `id_is_intact`, and the driver's own test call site).
Verification (Texas, this worktree, before push): cargo test — 121 lib +
3 bin passed, 0 failed (the round-1 pushes added 3 lib tests over the
built head's 118); cargo clippy --all-targets -- -D warnings — clean;
learning.rs rustfmt-clean.

## Gate-continuation addendum 2 — review round-2 head repaired (2026-12-25)

A further driver push (head aea770ed, labelled round 1 by the driver)
carried five more substantive findings, all kept entire: F-1 BOOK-scoped
lessons now recall/gate for every instrument in their regime only;
F-2 verify binds cited receipts by regime + effective instrument (not
mere existence) and event refs must belong to a cited receipt's own
candidate; F-3 record_all is atomic (validate-all before inserting any);
F-4 expiry must be exactly recorded_ts + TTL (None / other expiries
rejected at record); F-5 capture skips receipts whose timestamp + TTL
overflows instead of panicking/wrapping. Its own new test
(round2_book_binding_atomic_ttl_and_overflow) failed on the pushed head:
receipt seqs are per-run (governor seq starts at 1 in every run), so in
the test's merged evidence source the fabricated lesson's cited seq 1
matched the training run's disagreement receipt first and verification
accepted a first-match binding. Repaired at the root in verify_lesson:
a cited seq must bind for EVERY receipt carrying that seq in the source
— an ambiguous seq fails closed; no assertion was changed and no check
was weakened. Verification (Texas, this worktree, before push): cargo
test — 122 lib + 3 bin passed, 0 failed; cargo clippy --all-targets
-- -D warnings — clean; learning.rs rustfmt-clean. Note: an earlier
verdict comment on this PR already reads Muse Code Review: 5/5
(rounds: 1, 0 outstanding) against head 068ef3b8; the verdict for the
current head is the one that counts and is awaited at the gate.
