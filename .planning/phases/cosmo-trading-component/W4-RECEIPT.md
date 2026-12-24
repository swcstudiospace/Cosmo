
---

## Addendum 7 — 2026-12-25 ~06:20 AEDT — remainder fix round 2 (gate round 5 dispositions)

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
