# W3 Record — Host specialisation builds (L-04, L-05, L-06, L-07)

Executed 2026-12-29 by the W3 continuation seat. All coding in the
canonical Texas project folder `/home/administrator/src/repos/Cosmo`
on branch `feat/50-upgrades-w3-host-specialisation` (no worktrees,
no scratch clones). Realm pre-flight: provisioner PROVEN idempotent;
fresh probe PASS filed at
`~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-29-50upgrades-w3.json`
(muse-ssh attributed).

## Landing outcome

Cosmo PR **#351 MERGED 2026-12-29** — merge commit
`101bb8bdc7072db76af7399890d463ec245c59db`. Final head `ba197286`.
CI on the final head: **host PASS, Bazel PASS, kernel conformance
PASS** — all green. Review continuum: 8 rounds run under the
standing gate law (2026-12-29 06:29/06:31); every real finding
raised was fixed in the originating session or dispositioned on
the PR with evidence (five disposition comments:
8177862139, 8178152114, 8178433704, 8178709047, 8179136948,
final basis 8179384947). **Final score recorded as achieved:
reviewer 3/5, driver 0/5. No 5/5 claimed.** The driver score is
computed from the review ledger's open-findings count, which the
known ledger carry-over defect inflates (dispositions are never
machine-applied; four issues — land_facts, historical States,
check-then-insert, refusal volume — were re-raised verbatim every
round after disposition).

Two mid-flight host-leg reds are evidenced on the PR as not this
PR's code: the `BoardWriteTest` PubSub-supervisor restart defect
fails identically on unmodified main (reproduced locally on main
and on the branch, 42/44 in the two affected files both ways),
and one suite-wide runner collapse (281 failures across unrelated
modules on identical code).

Post-merge reconcile (AGENTS.md reconcile law): canonical checkout
brought to merged main — HEAD `101bb8bd` == `origin/main`, verified;
tree clean except the pre-existing untracked `.gsd/` and `.swarm/`
directories, which predate this lane and are not its product.

## Per-unit disposition

- **L-04 LANDED** — `CosmoHost.Continuum.States`: `take/2`
  assembles the State artefact from snapshot + transitions over an
  injected seam; provenance is DERIVED from the record
  (transition_refs `node_id@seq`, receipt_refs = the transitions'
  evidence refs); commitment = bare-hex sha256 over the stored
  snapshot bytes (stored bytes must reproduce as `Jason.encode!`
  of the decoded content); refusals `:no_snapshot`,
  `:no_transitions`, `:undecodable_snapshot`,
  `:snapshot_bytes_not_reproducible`, and phase disagreement as
  `{:provenance_defect, detail}`. `read_back/2` legs: position
  (graph-bound, exact seq, phase), receipts, commitment, plus a
  snapshot leg at the node's latest position (forged content with
  a self-consistent forged commitment is refused there);
  malformed States refused, never raised on. `relation/2` and the
  kernel decisions (`commitments_equal/2`, `resolve/4`,
  `supersedes/2`) included. Kernel cases `states.jsonl` (7) replay
  green. `Ledger.fetch_snapshot_bytes/1` added.
- **L-05 LANDED** — `CosmoHost.Continuum.Branches`:
  `branch_well_formed/4` + `confluent/2` kernel-identical;
  `outcome_digest/1` over the estate canonical encoding (a GATE
  row's note is digested — it is the question, the crossing's
  payload; other notes stay annotations); `record_branch/4` +
  `check_confluence/3` over a seam (conflict digests as `sha256:`
  hex citations; the report is plain JSON-encodable data). Ledger
  branch journal added: `continuum_graph_branches` DDL,
  `graph_record_length/1`, `graph_transitions/1`,
  `insert_branch/5` (idempotent same-relation; conflicting parent
  or fork seq → `{:branch_conflict, existing}`),
  `graph_branches/0`. Kernel cases `continuums.jsonl` (5) replay
  green. Host law: graph ids never contain `/`.
- **L-06 LANDED** — refusal recording: `Ledger.record_refusal/5`
  writes a `continuum.driver` receipt, outcome `refused`, detail
  the JSON of {node, event, state, why, at}, receipt id
  `"refusal-" <>` first 40 hex of the sha256 of that canonical
  JSON detail (round-1 review fix: the original delimiter join
  was ambiguous and could have suppressed a later genuine
  record). The Driver's `transition_with_seq` records both
  machine and precheck refusals best-effort (a recording failure
  logs a warning and never changes the refusal's shape or
  result); no-op `:ok` when the ledger is disabled.
- **L-07 LANDED** — `CosmoHost.Spacetime` (§11 surface over the
  Spacetime SPEC): Canonical facade over the one shared
  CognitiveOS implementation; pure Assembly (§5.3 two-pass
  admission — mandatory seated first from the view's
  `mandatory_ids`, the single source of mandatory status;
  §4.2 normative vector reproduced byte-for-byte); pure
  insert-only Store (collapse guards in SPEC order, receipt-id
  collision refusal, mark idempotence on the natural key,
  fail-closed decay); §11 Tables (insert-only; assembly ids
  verified against contents at the durable boundary;
  decode-or-error reads); live facade (hydration loads the
  node's assemblies, collapses AND marks; interrupted-write
  completion for collapse/receipt pairs). **Named gap:** the
  SPEC references a `storage.sql` (§11) that does not exist in
  `cosmo_host/priv/spec/spacetime/` (SPEC.md only) — the DDL was
  authored from §11's column list and the gap is named in the
  Tables moduledoc.

No unit needed the landed-with-remainder path: all four built in
full. Tests at merge: 194/194 in continuum + spacetime +
cognitiveos (46 of them new-surface W3 tests at first landing,
grown by the review fix-ups); full host suite green on the final
head's CI run.

## Leverage pass (receipts)

- `qua_gates_run` via the custom.cosmo helper against the
  production checkout: executed, `ok: false` — secret scan ok
  (findings []), supply chain ok (issues []); failing legs are
  pre-existing production-checkout legs outside this change
  (Python format in `apps/session-provider/`, DistroTest timeouts
  and executor protocol tests under Texas load; cargo kernel +
  trading legs pass). Same pre-existing-leg pattern as recorded
  at BW2.
- `lead_receipt_check` via the helper: returned isError false.

## Review fix-up summary (what the continuum earned)

Round 1: F-2 mandatory-budget admission flaw (real, major) —
two-pass admission; F-3 read-back graph leg; F-5/F-12 decode
crashes; F-9 GATE-question digests; F-18 assembly-id verification.
Round 2: F-22 interrupted-write completion (real, major).
Round 3: F-30 mark-return crash (blocker, in my own round-2
fix), F-31 hydrate must load collapses (major). Round 4: F-41
completion ownership check, F-45 single mandatory source, F-46
duplicate component ids, F-47 ref shape. Rounds 5–8: lookup
error contract, marks hydration, NULL snapshot handling,
fail-closed decay, record-shape and validation hardening.
Dispositioned without code change, with reasons on the PR:
F-1 (evidenced incorrect — unequal-length confluence returns
false, evaluated at head), the land_facts family, the
historical-State family, the check-then-insert family, §6.2
record-in-same-operation, trivial confluence (report carries
the count), refusal-recording volume (L-06's requirement
itself), recorded_by posture.
