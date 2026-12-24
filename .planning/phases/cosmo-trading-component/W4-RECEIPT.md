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

## Gate-fix addendum 3 — PR #255 review findings F-1..F-12 disposition (2026-12-25)

The current-head verdict on 51be14e7 (driver 0/5, 12 findings) is answered
in-branch. An 11-edit patch to `learning.rs` (recovered intact from the
original executor's record after the Texas disk event, md5-verified) plus
8 regression tests:

- F-8: lesson ids are now domain-separated and versioned
  (`cosmo.trading.lesson/v2` enters the id hash).
- F-5: one `effective_instrument` definition shared by capture and
  verify; a strategy kill scopes to `strategy:<id>`, never BOOK.
- F-3: `validate_lesson` enforces the closed canonical regime vocabulary,
  well-formed evidence refs, and at least one `halt_receipt:` ref.
- F-11: ledger query live window is [recorded_ts, expires_ts) — a
  future-dated lesson is not live before its own recorded_ts.
- F-4/F-12: the ledger tracks supersession — `apply_clearing` supersedes
  lessons cleared by a DrawdownReset / KillSwitchesReset /
  InstrumentHaltCleared receipt (kept for audit, never recalled), and
  `capture_into` composes clearing-then-capture for session drivers.
- F-2/F-6: `verify_lesson` binds content — the lesson's observation and
  recorded_ts must match a cited receipt, and a cited receipt's lesson
  candidate event ids must all be cited (no dropped evidence).
- F-1: gate tie-break iterates in ledger order and replaces only on a
  strictly better (confidence, recorded_ts) pair — no filtered-index
  mixing.
- F-7: no code change (reviewer-resolved non-bug). F-9: this addendum.

**ID NOTICE (consequence of F-8):** the v2 domain separator changes
EVERY lesson id. Lesson ids cited in the receipt body and addenda 1–2
were computed under the v1 scheme and will not reproduce under the
current code; they stand as the historical record of those runs. The
exam's attribution property (a block names the exact lesson that caused
it) is unchanged and re-verified by the suite.

**Corrected counts (F-9):** `cargo test` (trading_core, this worktree,
this head): **130 lib + 3 bin = 133 passed, 0 failed** — the delta over
addendum 2's 122 lib is exactly the 8 new regression tests
(`fix_f1_*`, `fix_f2_*`, `fix_f3_*`, `fix_f4_f12_*`, `fix_f5_*`,
`fix_f6_*`, `fix_f8_*`, `fix_f11_*`), each named for the finding it
pins. `cargo clippy --all-targets -- -D warnings`: clean.
`learning.rs` rustfmt-clean.

**Honest residual — F-10 NOT closed by this patch:** the ai-security
finding (lesson id is an unkeyed, self-referential content hash, and the
gate path itself never calls `verify_lesson`) is architectural. The
patch narrows it (record now requires well-formed halt refs; verify now
binds content and candidate completeness), but a determined in-process
caller can still mint a self-consistent lesson. Closing F-10 needs a
keyed id / gate-side verification decision beyond this fix round; it is
carried openly to the gate re-drive.

## Gate-fix addendum 4 — verdict on bff9b504 answered in-branch (2026-12-25)

The re-driven verdict on the addendum-3 head (reviewer 2/5, driver 0/5;
host + Bazel green) closed F-10, F-11, F-12 and raised five new findings
(F-13..F-17) against the fix round itself. Disposition of everything
still open, in this head:

**Fixed in code, with regression tests (`fix2_*`):**
- F-14 (major): verify now requires exact-source reproduction — at
  least one cited halt receipt must deterministically reproduce the
  lesson in full via the capture path (every field, not only
  observation/timestamp). A lesson with a rewritten hypothesis, action
  or confidence now fails verification even with a genuine id.
- F-15 (major): `capture_into` applies effects in receipt order — a
  halt followed by its clearing in the same run ends superseded; a
  halt recurring after its clear revives (same-id) or re-blocks.
- F-17 (minor): `capture_into` is atomic — all batch lessons are
  validated before any ledger effect; an invalid batch changes
  nothing (no supersessions, no inserts).
- F-2 (verify side): `verify_lesson` now refuses a lesson citing no
  `halt_receipt:` ref outright; verify is no longer weaker than
  record for ref-less or event-only lessons.
- F-4: the live-window boundary convention [recorded_ts, expires_ts)
  is pinned by test at both ends.
- F-7: within-batch dedup in `record_all` is pinned by test.

**Already fixed by the addendum-3 head; the ledger entries restate the
pre-fix code and are answered by the code as it stands:**
- F-1: the gate tie-break no longer uses `enumerate()` over filtered
  results — it iterates in ledger order and replaces only on a
  strictly better (confidence, recorded_ts) pair; pinned by
  `fix_f1_*` in both insertion orders.
- F-3: `validate_lesson` enforces the canonical regime vocabulary,
  well-formed refs, and at least one halt ref (addendum 3). The
  run_id / data_hash values are opaque run identifiers with no
  canonical format to check against; they are bound by exact
  reproduction (F-14) instead.
- F-5: strategy kills scope to `strategy:<id>` via the shared
  `effective_instrument`; pinned by `fix_f5_*`.
- F-9: counts corrected in addendum 3 and again below.

**Carried openly (not fixed here):**
- F-13 / F-16 (majors, ai-security class): the lesson gate trusts
  self-consistent ledger entries and lesson ids are unkeyed content
  hashes; the live path does not verify against an evidence source.
  This is F-10's architectural core. The in-crate ledger has no
  evidence source to verify against at gate time and no key
  management exists in the crate; closing it is a design decision
  (keyed ids / gate-side evidence plumbing), not a patch. The
  record/verify boundary is now as tight as the unkeyed design
  allows: full deterministic reproduction at verify, canonical
  validation at record.
- F-6 (minor): the fail-closed ambiguity rule (every same-seq
  receipt must bind) is the behaviour the round-2 gate repair
  demanded; kept deliberately.
- F-8 (nit): the id hash mixes length-prefixed and fixed-size
  encodings; the encoding is unambiguous, and changing it would
  churn every lesson id again for no safety gain.

**Corrected counts:** `cargo test` (trading_core, this worktree, this
head): **136 lib + 3 bin = 139 passed, 0 failed** (addendum 3's 130
lib + the 6 `fix2_*` tests). `cargo clippy --all-targets -- -D
warnings`: clean. `learning.rs` rustfmt-clean.

## Gate-fix addendum 5 — verdict on 75b9d17c; escalation to the main seat (2026-12-25)

Third re-driven verdict (reviewer 3/5, driver 0/5; host PASS, Bazel
PASS): **all five round-2 findings (F-13..F-17) are marked addressed**,
including the two F-10-class items as then written. The wave's local
verification at this head: `cargo test` **136 lib + 3 bin = 139
passed, 0 failed**; clippy clean; rustfmt clean.

What still pins the driver score, and why this seat is escalating
rather than patching further:

1. **F-18 / F-20 (majors, round 3)** restate the F-10 theme — the gate
   does not call `verify_lesson`; lesson ids are unkeyed content
   hashes, so a self-consistent forged lesson can be constructed by
   any in-process caller. This is the same architectural item the
   ledger marked **addressed** as F-10 (round 1) and again as F-13 /
   F-16 (round 2), re-raised under new ids in the same verdict that
   closed its predecessors. No in-crate patch closes it: the ledger
   has no evidence source at gate time and the crate has no key
   management. It is a design decision (keyed ids, or gate-side
   evidence plumbing from the W5 host integration), and per the
   programme's gate law it goes to the main seat / owner as an
   evidence pack — this seat does not self-approve a skip.
2. **F-1..F-9 (round 1)** remain open with texts describing the
   pre-fix code. Each is dispositioned in addendum 4 with the fixing
   commit and a named regression test (F-1, F-3, F-5 fixed in the
   addendum-3 head; F-2, F-4, F-7 closed or pinned in the addendum-4
   head; F-6 is the deliberate fail-closed rule the round-2 repair
   demanded; F-8 is a hash-encoding nit; F-9's counts are corrected
   in addenda 3–5). The reviewer has not re-marked them across two
   re-drives, including for code that no longer exists (F-1's
   `enumerate()` tie-break was removed in a4708fc0).
3. **F-21 (major, round 3)** questions the wave's own §7 design:
   backtest/archive receipts teaching the live gate is the build
   plan's examination design (the apply exam is exactly that
   composition), not an implementation defect. Accepting or
   rescoping it is a plan-level decision.
4. **F-19 / F-22 (minors)** — revival-replay semantics in
   `capture_into` (revival requires the identical lesson id: same
   run, same evidence, same receipt — an exact log replay) and
   recorded_ts provenance (the F-11 window fix bounds activation to
   [recorded_ts, expires_ts); the timestamps remain archive-supplied
   by design, as the module documents).

State at escalation: PR open at 75b9d17c, CI fully green, every
code-level finding raised across three rounds fixed at the root and
test-pinned (14 `fix_*` / `fix2_*` tests). The remaining pin is the
F-10-class architectural item plus ledger items whose texts no
longer describe the code. **Escalated to the main seat with this
addendum as the evidence pack; no merge, no score-skip, no W4 tick
by this seat.**

## Gate-fix addendum 6 — W4 remainder: keyed lesson ids + gate-side evidence plumbing (2026-12-25)

Owner ruling (2026-12-25 05:32 AEDT): commission the architectural
fix as the W4 remainder; the score-skip was declined. This addendum
is the remainder's receipt. The change is confined to
`learning.rs` + the `lib.rs` crate docs; no new dependencies.

**1. Keyed lesson ids (the id half of F-10/F-13/F-16/F-18/F-20).**
Lesson ids are now HMAC-SHA256 over the canonical content under a
`LessonKeyring` (domain separator `cosmo.trading.lesson/v3`). The
HMAC is implemented in-crate over the existing `sha2` dependency —
no new crate enters the supply chain — and is pinned against the
RFC 4231 test vectors (`fix3_hmac_sha256_matches_rfc4231_vectors`,
cases 1, 2 and 6). A caller without the key cannot mint a
self-consistent id: `fix3_forged_lesson_without_the_key_cannot_record_or_verify`
runs the attack end-to-end (a lesson minted from the genuine run's
receipts under an attacker key is refused at record and fails
verify; a genuine lesson does not verify under a wrong-key
source).

- **Key provisioning, stated plainly.** The crate ships a
  provisioned-key *seam*, not a production key.
  `LessonKeyring::from_secret` derives the HMAC key from a
  host-supplied secret (≥16 bytes; SHA-256 domain-separated
  derivation; the raw secret is never stored; the keyring's
  `Debug` is redacted). Until the host provisions one, ledgers run
  under `LessonKeyring::dev_default` — a **publicly known**
  development key, labelled in the source and detectable via
  `is_dev_default()` — under which ids are forgeable by anyone who
  has read the source. **Production key provisioning is a
  W5/host-integration act**; this wave invents no production
  secret story. Under a provisioned key the guarantee is real
  (`fix3_provisioned_keyring_round_trips_and_dev_is_labelled`);
  under the dev key it is a test posture, and this receipt does
  not claim otherwise.
- **Id break, called out.** Keyed v3 ids differ from v2 ids for
  identical content — every lesson id changes AGAIN (cf. addendum
  3's v2 notice). No v2 lesson verifies under v3 and there is no
  compatibility shim, deliberately: a shim would re-admit unkeyed
  minting.

**2. Gate-side evidence plumbing (the gate half).** The ledger
now retains each captured run's halt receipts as evidence
(`capture_into` retains automatically; `retain_evidence` serves
direct `record`/`record_all` flows). `lesson_gate` verifies each
candidate — in the established rank order (confidence, earliest
recorded_ts, ledger position) — against the retained evidence for
its cited run under the ledger's key, through the same
`verify_lesson` the recall exam uses. The first candidate that
verifies blocks (`Block`). A candidate that cannot be verified
(no retained evidence for its run, or verification failure) never
blocks and never allows: if no candidate verifies, the gate
returns the new typed **`GateDecision::Refuse { lesson_id,
reason }`** — fail-closed, and distinct from a verified `Block`.
Pinned by `fix3_gate_refuses_lesson_without_retained_evidence`;
the §7 exam re-passes against the verifying gate (the apply exam's
ON run now blocks on a *verified* lesson; the OFF/ON delta
attribution is unchanged). Gate tests that hand-built lessons via
`reid()` were re-based onto captured lessons
(`gate_tie_breaks_*`, `fix_f1_*`, `fix_f11_*`): hand-built lessons
are precisely what the verifying gate refuses, so the tie-break
and live-window properties are now proven on verifiable lessons.
`fix_f8` is succeeded by `fix3_f8_*` (keyed determinism + key
binding).

**3. F-21 (provenance) — mechanism implemented, policy carried.**
`EvidenceRef` carries a typed `EvidenceOrigin` (`Backtest` /
`PaperRun` / `ArchiveReplay`), MAC-bound into the id (flipping it
breaks the id) and set by construction at capture
(`capture_from_backtest` always produces `Backtest`).
`lesson_gate` takes an explicit `GatePolicy`: `trust_all()` —
the §7 exam's composition, now stated in the open at the call
site — or `paper_only()`. `fix3_f21_gate_policy_distinguishes_provenance`
proves a backtest-taught lesson blocks under `trust_all`, does
not block under `paper_only`, and a paper-taught lesson blocks
under both. **Carried for the owner/plan:** whether the LIVE gate
should trust backtest/archive-taught lessons is now a one-line
policy choice at the W5 integration call site; the remainder
implements the mechanism and takes no plan-level position beyond
recording that the exam's own composition requires `trust_all`.

**4. F-19 / F-22 (minors) — carried, with analysis.** F-19
(revival requires exact replay): semantics unchanged, now under
keyed ids — revival still requires the identical lesson (same
run, evidence, receipt) to recur after its clear. That is the
conservative direction: scope-based revival would let a
*different* halt resurrect a cleared lesson. No code change;
pinned as-is by `fix2_f15`. F-22 (recorded_ts is run-supplied):
the F-11 live-window bound stands, and provenance typing (item 3)
now makes archive-supplied timestamps identifiable at the gate —
a policy excluding `ArchiveReplay` removes them from live gating
entirely. The residue (timestamps are run-supplied data, bounded
but not independently attested) is inherent to the in-crate
design; closing it wants host-side run attestation, a W5 surface.

**Corrected counts:** `cargo test` (trading_core, this worktree,
this head): **141 lib + 3 bin = 144 passed, 0 failed** (addendum
5's 139 + 5 new `fix3_*` tests; `fix3_f8` replaces `fix_f8`
one-for-one). `cargo clippy --all-targets -- -D warnings`: clean.
`learning.rs` rustfmt-clean. The `lib.rs` crate docs now state
the keyring posture in place of the previous "holds no keys"
claim.

---

## Gate-fix addendum 7 — remainder fix round 2; verdict on a5a66177 answered in-branch (2026-12-25)

Gate round 5 verdict on head `a5a66177` (remainder round 1): reviewer
2/5, driver 0/5, 18 addressed / 22 outstanding, CI host + Bazel green
(the review check itself fails by design below 5/5). Triage, honestly:

**Addressed by remainder round 1:** F-18, F-20, F-21, F-22 — absent
from the round-5 outstanding list.

**Fixed in this round** (commit `f905de06`, learning.rs only):

- **F-34** (major) — `retain_evidence` appended blindly; re-capturing
  a run duplicated its whole evidence bucket. Retention now dedupes
  exact duplicates and reports how many receipts were newly retained.
- **F-40** (minor, security) — a conflicting receipt (same run, same
  seq, different content) appended beside the genuine one poisoned
  verification via the F-6 all-bind rule into a permanent gate
  refusal. Retention now REFUSES conflicting evidence (and internally
  conflicted batches) without mutating the bucket, and `capture_into`
  runs retention inside its atomic pre-check, so a conflicted batch
  changes nothing. The all-bind rule itself is unchanged.
- **F-33** (major, in-crate half) — `verify_lesson` reproduced the
  lesson using the lesson's OWN claimed origin. Evidence buckets now
  retain the origin the run was captured under; `EvidenceSource`
  carries the source's attested origin and verification refuses a
  mismatch. The direct-record relabel path (record a backtest lesson
  as paper) is closed at the gate. The capture path's origin remains
  the capturing run's own attestation — independent attestation is a
  host act (W5), as scoped in addendum 6.
- **F-35** (major) — `apply_clearing` superseded by scope alone: a
  clearing receipt dated BEFORE a lesson was recorded still cleared
  it. A clearing now supersedes only lessons recorded at or before
  the clearing receipt's timestamp.

**Stale-text re-raises** (the finding text describes pre-fix code in
the present tense): F-23 is the F-10/F-18 theme restated — the gate
verifies (addendum 6), ids are keyed, and the `reid` test helper
re-keys under the dev key rather than recomputing an unkeyed hash.
F-1, F-2, F-5, F-7, F-9, F-27, F-28 likewise cite behaviour the
current code does not have; their dispositions stand in addenda 3–5.
F-6 (all-bind ambiguity rule) is kept deliberately — it was a round-2
gate demand; F-40's fix removes the poisoning leverage at the
retention boundary instead of weakening verification.

**Commissioned posture restated as findings** (owner's design, not
defects): F-32 — the default ledger's dev key is the brief's
authorised seam, labelled and detectable; production provisioning is
W5 (addendum 6). F-38 — "capture is a signing oracle": a caller with
mutable access to the ledger is inside the crate's trust boundary by
design; splitting mint authority from verification requires host-side
key custody (W5). F-39 — capture-path provenance is caller-asserted;
see F-33 above for the half that closes in-crate.

**Carried, with analysis:** F-24 — the reset receipt kinds carry no
narrower scope in the W3 receipt schema (a kill-switch reset names
no instrument/strategy), so scope-narrowing has nothing to key on;
global reset semantics are the governor's design. F-25 — capture
atomicity is structural (bulk validation precedes all effects;
retention conflicts now also fail in the pre-check). F-26 —
`effective_instrument` precedence, pre-existing minor. F-36 —
strategy-scoped lessons are not reachable by the instrument+regime
gate; a strategy consultation shape is a W5 driver question. F-37 —
`capture_into`'s return is the bulk conversion count, before
dedup/supersession effects; stated here rather than changing the
return contract. F-19 — carried from addendum 6.

**Verification for this head** (`f905de06`): cargo test 145 lib +
3 bin passed, 0 failed (four new `fix4_*` tests); clippy
`--all-targets -D warnings` clean; learning.rs rustfmt-clean. Counts
are claimed for this head only (F-28).

State: pushed for gate re-drive. If the next verdict pins below 5/5
solely on the restated classes above (stale text, commissioned
posture, trust-boundary/attestation) with CI fully green, the
remainder escalates to the owner with this pack rather than looping
further — the owner declined a skip once; no skip is self-approved
here either.

---

## Gate-fix addendum 8 — remainder round 2 verdicted; ESCALATION to the main seat (2026-12-25)

Gate round 6 verdict on head `e8a91d00` (code `f905de06`): reviewer
3/5 (up from 2/5), driver 0/5, 22 addressed / 31 outstanding. CI
fully green: host PASS, Bazel PASS (the review check fails by
design below 5/5). Local verification for the code head: cargo test
145 lib + 3 bin, clippy `--all-targets -D warnings` clean.

**The pin is no longer made of fixable in-crate defects.** Triage of
the 31 outstanding:

- **Provably stale (fixed in this head, carried with pre-fix
  text):** F-33 ("EvidenceSource carries no origin" — it does
  since `f905de06`; the same verdict's F-43 concedes "origin is
  now checked against source.origin"), F-34 ("retain_evidence
  appends without dedup" — it dedupes and refuses conflicts),
  F-35 ("no timestamp/order check" — the guard is in and tested).
  The findings ledger is not re-verifying carried findings
  against the new head.
- **Incorrect about the current code:** F-43's multi-cite exploit —
  exact reproduction compares the FULL lesson including its
  receipt_refs, so a lesson re-keyed to cite an extra receipt is
  reproduced by no single cited receipt and fails verification.
- **Self-negating:** F-42 concludes "not a bug" twice in its own
  body; F-46 says "No issue — remove?".
- **Commissioned posture (owner's design, restated):** F-32/F-41
  (the labelled dev key; provisioning is W5), F-47 (a docs-wording
  point about the same seam).
- **Trust-boundary class:** F-50 (= F-38, capture-as-oracle),
  F-51, F-52, F-44 (second half) — every variant reduces to "a
  caller with mutable ledger access can use the public API".
  Inside one process that caller IS the session driver; closing
  this class requires host-side key custody and run attestation
  — W5 host integration, as scoped in addendum 6.
- **Design-policy class:** F-53 and F-44 (first half) attack
  `trust_all` — the §7 exam's own composition. The mitigation
  exists (`GatePolicy::paper_only`); which policy the LIVE gate
  runs is the named W5 owner/plan decision carried in addendum 6.
  F-53's chain otherwise describes the exam working as designed:
  genuine backtest lessons, genuinely verified.
- **Pre-existing carried items** with dispositions in addenda
  3–7: F-1, F-2, F-5, F-6, F-7, F-9, F-19, F-24/F-45, F-25, F-26,
  F-27, F-28, F-36, F-49 (a test-strengthening nit).

**Escalation.** Per the remainder brief's stop rule — a pin below
5/5 resting on the same theme re-raised under new ids (F-41 =
F-32, F-50 = F-38, F-45 = F-24, F-43/F-44/F-53 = the F-21/F-33
lineage) with CI fully green — this wave STOPS here and escalates
to the main seat with this pack. No merge, no board tick, no
score-skip requested or self-approved: the owner declined a skip
once, and the remaining questions are his (the dev-key posture,
the live gate policy, and whether the gate's ledger-carry
behaviour itself needs a word with the review leg's operators).
What would change the picture: a verdict that re-verifies carried
findings against the head, or an owner ruling on the posture /
policy questions above.

State: PR #255 OPEN at this docs head; branch
`feat/trading-w4-learning-continuum`; paper-first throughout.

## Gate-fix addendum 9 — OWNER RULING: score-skip merge; W4 landed; named W5 carry list (2026-12-25)

**Owner ruling.** On 2026-12-25 06:13 AEDT, via HITL card
`widget-790e8960-af65-4e83-8816-83b09340391a`, the owner ruled:
**score-skip — merge PR #255 on green CI + reviewer 3/5, and carry
the dev-key, live-policy and trust-boundary items to W5 by name.**
This merge is an owner-ruled score-skip on fully green CI. **No 5/5
is claimed anywhere for this merge.**

**Gate state at the ruling.** PR #255 head `77aad24b` (code
`f905de06` + receipt addenda 7–8). CI: host PASS, Bazel PASS —
fully green. Reviewer 3/5. Driver 0/5, pinned on: findings carried
with pre-fix text that is false about this head (F-33/F-34/F-35 —
the verdict's own F-43 concedes the origin check exists), one
exploit claim that does not reproduce (F-43 multi-cite), findings
that negate themselves (F-42, F-46), the owner's own commissioned
dev-key posture (F-32/F-41), the trust-boundary class (host-side
custody — W5), and the §7 design-policy class (live-policy choice —
W5). The findings ledger carried findings across heads without
re-verifying them; that stale-ledger behaviour is stated plainly
here as the proximate cause of the final pin.

**Merge.** PR #255 squash-merged to `main` under this ruling
(merge commit recorded in the programme state file and the W4
board tick; this addendum rides the PR branch so the receipt
lands on main with the merge).

**Named W5 carry list** — these items are W5's opening scope,
by name, not by implication:

- (a) **Dev-key posture for the paper crate (F-32/F-41)** —
  production key provisioning for the `LessonKeyring` is a W5
  host act; the labelled, detectable dev default stays until
  the host provisions a real key.
- (b) **Live gate policy choice: `trust_all` vs `paper_only`
  (F-53/F-44)** — a named W5 owner item; W5 builds the decision
  surface, the owner picks the live policy.
- (c) **Trust-boundary class (F-38/F-50/F-51/F-52)** — closing
  this class needs host-side key custody and run attestation;
  W5 host integration work.
- (d) **Capture-path origin attestation completion (F-33
  residue)** — retained-origin attestation landed in-crate in
  round 2; capture-path attestation is a W5 host act.
- (e) **F-19/F-22** — carried with their analyses from addenda
  6–8; disposition in W5.
- (f) **F-47** — docs wording on the key seam; W5 docs pass.

**W4 verdict.** The §7 learning-continuum examination's W4 scope
is landed: keyed (HMAC-SHA256 v3) lesson ids, gate-side evidence
verification with fail-closed refusal, provenance typing, and
the exam composition as built. Local verification on the merged
head: cargo 145 lib + 3 bin passed, clippy `--all-targets
-D warnings` clean. Paper-first throughout: no live trading, no
real funds, no strategy promotion.
