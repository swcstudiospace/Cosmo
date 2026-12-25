# W5 Receipt — Cosmo integration (Cosmo Trading Component)

**Wave:** W5 — Cosmo integration (build plan §9-W5) + W4 receipt addendum-9 named carry list (a)–(f)
**Branch:** `feat/trading-w5-cosmo-integration` (from origin/main `414292e3`, the W4 merge)
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; no live trading; no real funds; no strategy promotion; no PumpDesk restart. Realm OFF by owner ruling (not touched).
**Swarm:** correlation `muse-cosmo-trading-component-20261224`, task CT-w5 → IN_PROGRESS at open.

## What landed

### Plan scope

- **Skills as SKILL.json** — new pack `trading` in the host skill tree:
  `trading/component-status`, `trading/risk-report`, `trading/backtest-results`,
  `trading/lessons-list`. Manifest regenerated via `mix skills.build --force`:
  140 → **144 entries**, all four trading ids present.
- **Status/report surfaces (read-first)** — `CosmoHost.Trading.Reports`
  (`cosmo_host/lib/cosmo_host/trading/reports.ex`): component status, risk
  report, backtest results, lessons list. Each is a pure function over a
  host-assembled snapshot; the module has **no action methods** (nothing
  starts/stops the component, changes a limit, chooses a policy, or promotes
  a strategy). Backtest runs without both hashes and lessons without an
  evidence run id are dropped at the surface — lineage or it is not reported.
- **Structured-output hook coverage** — every Reports surface renders
  through the existing hook (`CosmoHost.Dispatch.xml_tool_envelope/2`, the
  superlean-deepening W4 envelope the served tools pass through), returning
  the same `{tool, ok, result, xml}` envelope shape. Acceptance sampling:
  `test/trading/reports_test.exs` (5 tests) samples **every** surface and
  schema-checks it — envelope keys, `mode: "paper"`, the surface's required
  keys, `Dispatch.tool_envelope_xml?/3` against the rendered XML twin, and
  JSON-encodability.

### Named carry list (addendum 9)

- **(a) F-32/F-41 — production key provisioning seam (host act).**
  `trading_core::host::provision_keyring` provisions a `LessonKeyring` from
  a host-supplied source: `SecretFile(path)` or `SecretEnv(var_name)`; the
  secret value is read, derived from, and dropped — never stored, logged or
  serialised. `KeyPosture { source, fingerprint, is_dev_default }` is the
  reportable state (fingerprint = first 16 hex of a domain-separated SHA-256
  over the derived key, via the new `LessonKeyring::fingerprint`). Until the
  host provisions a real secret, the posture is the labelled dev default and
  `is_dev_default` detects it — pinned by
  `w5_dev_default_posture_is_labelled_and_detectable`,
  `w5_provisioned_key_differs_from_dev_and_round_trips`, and
  `w5_secret_file_provisioning_reads_and_trims`. **The provisioning ACT on
  production (placing a real secret on the host) remains an owner/host
  deployment act** — this wave builds the seam and the detection; it invents
  no production secret.
- **(b) F-53/F-44 — live gate policy decision surface. OWNER ITEM BELOW —
  built, NOT decided.** `trading_core::host::LiveGatePolicy`
  (`Undecided | TrustAll | PaperOnly`) + `live_gate` wrapper: while
  `Undecided`, the live gate returns `GateDecision::Refuse` naming the
  missing ruling — it never silently defaults. Pinned by
  `w5_live_gate_refuses_while_policy_undecided` (which also proves the same
  verified paper lesson blocks under `PaperOnly`).
- **(c) F-38/F-50/F-51/F-52 — trust-boundary class, in-scope
  implementation.** Custody split in `trading_core::host`: `MintAuthority`
  is the only W5 seam that can attest runs; `GateVerifier` exposes verify +
  gate only — no capture, mint or attestation method exists on it, so a
  caller holding only a verifier cannot use this API as a signing oracle.
  Run attestation is the second half (see (d)). Honest limit, stated in the
  module docs: both halves wrap the same symmetric key inside the host
  process — the split is an API/custody boundary; moving the key into a
  separate custodian process is a deployment act, not a crate act.
- **(d) F-33 residue — capture-path origin attestation, completed.**
  `MintAuthority::attest_run` mints a `RunAttestation` (HMAC under the
  custody key, domain `cosmo.trading.run-attestation/v1`, via the new
  `LessonKeyring::attest` / `verify_attestation`) covering run id + data
  hash + origin + attested_ts. `capture_attested` is the capture path: it
  refuses — with no ledger effect — a run whose attestation fails
  verification under the ledger's key, names different fields, or predates
  a receipt it covers. Pinned by `w5_attested_capture_requires_valid_attestation`
  and `w5_attestation_is_bound_to_origin_and_run` (relabelled origin fails).
- **(e) F-19/F-22 — dispositions.**
  - **F-19 (revival requires exact replay): KEPT, dispositioned as
    correct.** Scope-based revival would let a *different* halt resurrect a
    cleared lesson; exact-replay revival (same run, same evidence, same
    receipt, now under keyed v3 ids) is the conservative direction. No code
    change; the semantics stay pinned by the W4 `fix2_f15` test. Closed as
    a disposition, not a defect.
  - **F-22 (recorded_ts is run-supplied): BOUNDED by (d), residue stated.**
    Under `capture_attested`, a lesson's receipt timestamps are covered by
    a host attestation whose `attested_ts` must be ≥ every receipt
    timestamp, so run-supplied timestamps are attested at capture time by
    the key holder or the capture does not happen. The remaining residue —
    the attesting host's own clock is trusted — is inherent to any
    in-host attestation and is stated, not hidden.
- **(f) F-47 — docs wording on the key seam.** `lib.rs` crate docs rewritten:
  the crate ships no production secret; the keyring is provisioned by the
  host through the `host` seam (secret file / named env var); until then it
  runs under a publicly known, labelled development key detectable via
  `host::KeyPosture`, and the docs say that is a test posture, not a
  production key story. The previous "holds no keys" phrasing is gone.

### ROADMAP write-back

`.planning/ROADMAP.md`: the W0-era line now records W0–W4 landed (W4 via
PR #255, merged at `414292e3` under an owner-ruled score-skip on green CI —
no 5/5 claimed) and W5 in progress, record path unchanged.

## OWNER ITEM (b) — live gate policy: `trust_all` vs `paper_only` (F-53/F-44)

**The decision is the owner's. This seat built the surface and did not
choose.** The live gate refuses until the ruling is set at the integration
call site (one line: `LiveGatePolicy::TrustAll` or `::PaperOnly`).

- **Choose `paper_only`:** only lessons taught by live paper runs can block
  the live gate. Backtest- and archive-taught lessons are ignored live.
  Consequence: the safest posture — recorded history cannot silently teach
  live (paper) trading; the §7 apply-exam composition (backtest lesson
  blocks a held-out run) would NOT operate on the live gate, only in exams.
- **Choose `trust_all`:** verified lessons of every provenance (backtest,
  paper run, archive replay) can block the live gate. Consequence: the §7
  exam composition becomes the live behaviour — a lesson learned in a
  backtest can halt a live paper trade; archive-supplied timestamps enter
  live gating (bounded by attestation, see (d)).
- **Leave undecided:** the live gate refuses every gated trade (fail
  closed). Paper runs that do not consult the live gate are unaffected.

## Verification (this worktree, Texas)

- `cargo test` (trading_core): **151 lib + 3 bin = 154 passed, 0 failed**
  (W4's merged 145 lib + 6 new `w5_*` tests). `cargo clippy --all-targets
  -- -D warnings`: clean. `host.rs`/`learning.rs` rustfmt-clean (pre-existing
  fmt drift in W1-era files left untouched, per the W3/W4 lesson).
- `mix test test/trading/reports_test.exs`: **5 passed** (OTP 29 /
  Elixir 1.20.5, the estate toolchain at /data/dev).
- `mix test` (full host suite): **736 passed, 0 failed** (this worktree; includes the 5 new Reports tests).
- `mix skills.build --force`: wrote 144 entries; `trading/*` ids present.

## Leverage pass (via `custom.cosmo` helper, production host)

The host runs its gates against the production tree on main, not this
worktree; the worktree numbers above are this branch's own.

- `qua_gates_run` (first call): ok: true — mix_test exit 0 (**710 passed**),
  cargo_test / cargo_test_kernel / cargo_test_trading exit 0.
- `qua_gates_run` (second call, later): ok: false — mix_test exit 2,
  **730/731 passed, 1 failed** on the production tree, which other
  programmes were actively changing at the time (the tree had grown from
  710 to 731 tests between the two calls); all cargo legs exit 0. The
  failing test is on the production tree, not this branch; this branch's
  gate is its own CI. Recorded plainly, not smoothed over.
- `qua_secret_scan`: ok: true, zero findings.
- `qua_supply_chain_check`: verdict ok, no unpinned dependencies
  (cargo_lock and mix_lock present). W5 adds **no new dependency** in
  either ecosystem.
- `lead_roster_status`: the five supervised connections (core, ultrathink,
  substrate, swarm, realm) alive; continuum ledger at 1,688 receipts at
  call time.

## Honest limits

- Production key provisioning (placing a real secret) and the live gate
  policy choice remain owner/host acts — the seams, detection and decision
  surface are built; neither is faked here.
- The lesson ledger remains in-crate and in-memory (the W2–W4 limit);
  Databend persistence is not claimed by this wave.
- Reports surfaces render host-assembled snapshots; no NIF bridge wires
  the Rust ledger into the host at runtime yet — the surfaces' contract,
  schema and envelope coverage are what this wave lands and proves.

## ADDENDUM — owner ruling on (b) + review round 2 (2026-12-25)

**Owner ruling (b) — RECORDED AND WIRED.** On 2026-12-25
06:59 AEDT (HITL card `widget-d0af2f52-b654-4fd3-996b-68cbc5135a94`)
the owner ruled the live gate policy (F-53/F-44): **`paper_only`**
— only lessons earned in live paper runs may block live paper
trades; the §7 exam composition stays exam-only; verified
backtest/archive lessons do NOT block live. Wiring:
`LiveGatePolicy::default()` IS the ruling (`PaperOnly`);
`GateVerifier::gate_default` is the integration call site that
uses it; `LiveGatePolicy::Undecided` remains the explicit
unconfigured marker and still refuses, fail closed. The Reports
surface reports the snapshot's policy and defaults an omitted
policy to the ruled `paper_only`. Pinned by
`w5_ruled_default_is_paper_only` (backtest lesson does not
block under the default; paper lesson does).

**Review round 1 → round 2 fixes.** Round 1 verdict was
reviewer 3/5, driver 1/5 — 7 outstanding findings (2 major,
5 minor), all on THIS head's new code (not carried/stale).
Dispositions, all fixed in code and pinned by tests:

- **F-1 (major) — `GateVerifier::verify` ignored its own
  keyring** and delegated to `verify_lesson(lesson, source)`,
  whose key comes from the caller-supplied `EvidenceSource`.
  Fixed: the verifier re-binds the source to its own
  provisioned custody key before verifying; a source-carried
  keyring is never used. `GateVerifier::gate` additionally
  refuses a ledger held under a different custody key.
  Pinned by `w5_verifier_verifies_under_its_own_keyring_only`
  (fails pre-fix, passes post-fix).
- **F-2 (major) + F-6 (minor) — custody split defeated by the
  public keyring accessor.** `GateVerifier::keyring()` handed
  out the full keyring, and `LessonKeyring::attest` is pub —
  a verifier-only holder was a signing oracle. Fixed: neither
  `GateVerifier` nor `MintAuthority` exposes a keyring
  accessor; both report posture via `fingerprint()` only. The
  keyring leaves custody only at the provisioning act
  (`ProvisionedKeyring`, pre-split). The documented honest
  limit stands unchanged: both halves wrap the same symmetric
  key inside the host process — the split is an API/custody
  boundary; a separate custodian process is a deployment act.
- **F-3 (minor) — attestation not bound to the receipt set.**
  `RunAttestation` now carries `receipts_digest`, a canonical
  SHA-256 over the exact receipt set, inside the MAC payload;
  `capture_attested` refuses any set whose digest differs —
  an attestation cannot be replayed over different receipts.
  Re-presenting the identical capture stays idempotent
  (capture_into dedupes by keyed lesson id, and
  `retain_evidence` already refuses conflicting evidence for
  a run). Pinned by
  `w5_attestation_replay_over_different_receipts_refused`.
- **F-4 (minor) — `key_is_dev_default` passed through
  unvalidated.** `Reports.component_status` now routes it
  through `boolean_field/3`: only a real boolean passes; any
  other value falls back to the safe default (`true` — a
  malformed snapshot reports the dev posture, never a false
  production claim). Pinned by the new Reports test.
- **F-5 (minor) — `string_map_field` raised on non-String.Chars
  keys.** Keys are now filtered to atoms/binaries before
  stringification; a malformed key is dropped, never raised
  on. Pinned by the new Reports test.
- **F-7 (minor) — capture/gate paths never refused the
  dev-default key.** `capture_attested` and `live_gate` now
  refuse outright while the ledger runs under the publicly
  known dev-default key, naming the posture. Detection is no
  longer report-only on these paths; production provisioning
  (carry (a)) remains the owner/host act that lifts the
  refusal. Pinned by
  `w5_dev_default_refuses_attested_capture_and_live_gate`.

**Verification (this worktree, Texas, post-fix):**

- `cargo test` (trading_core): **155 lib + 3 bin = 158 passed,
  0 failed** (round-1 head had 151 lib; +4 new `w5_*` tests).
  `cargo clippy --all-targets -- -D warnings`: clean.
  `rustfmt --check src/host.rs`: clean (pre-existing fmt drift
  in W1-era files left untouched, per the standing lesson).
- `mix test test/trading/reports_test.exs`: **7 passed**
  (5 + 2 new). `mix test` (full host suite): **738 passed,
  0 failed** (736 + the 2 new Reports tests).

**Leverage pass (via `custom.cosmo` helper, production host):**

- `qua_secret_scan`: ok, zero findings.
- `qua_supply_chain_check`: verdict ok, no unpinned
  dependencies; this round adds no new dependency.
- `lead_roster_status`: five supervised connections alive;
  continuum ledger at 1,700 receipts at call time.
- `qua_gates_run`: see the gate record on the PR — the host
  runs its gates against the production tree on main, not
  this worktree; this branch's gate is its own CI.

**Carry list status after this round:** (a) seam built —
production provisioning remains the owner/host deployment
act, now additionally enforced by the F-7 refusals; (b)
RULED `paper_only` and wired (above); (c) custody split
hardened per F-1/F-2/F-6; (d) attestation completed and
bound to the receipt set per F-3; (e) F-19/F-22 dispositions
stand (F-22's bound strengthened by the digest binding);
(f) docs wording stands. Nothing from addendum 9 remains
open inside this wave's scope.

## ADDENDUM 2 — review round 2 verdict + round 3 fixes (2026-12-25)

Round 2 verdict on head `6dbb8322`: reviewer 3/5, driver 0/5 —
2 addressed (F-6, F-7), 13 outstanding. The 13 split into three
classes, handled differently:

**Class 1 — F-1..F-5 carried with round-1 text (re-verification
requested).** The verdict lists F-1..F-5 at their round-1 line
numbers with round-1 descriptions, but head `6dbb8322` contains
the fixes: F-1 at host.rs `GateVerifier::verify` (source re-bound
to the verifier's own keyring; pinned by
`w5_verifier_verifies_under_its_own_keyring_only`, which fails
against the round-1 code), F-2 in the removed `keyring()`
accessors, F-3 in the `receipts_digest` MAC binding, F-4 in
`boolean_field/3`, F-5 in the `string_map_field` key filter.
The same evidence is posted on the PR as a re-verification
request. This is the W4 ledger pattern (findings carried across
heads without re-verification) recurring on this PR; it is
recorded here so the pin, if it persists, is attributable.

**Class 2 — new findings on the round-2 code, fixed (round 3):**

- **F-8 (major) — digest omitted two receipt fields.**
  `receipts_digest` now covers EVERY `HaltReceipt` field,
  including `triggering_values` and `lesson_candidate`.
  Pinned by `w5_receipts_digest_covers_every_receipt_field`.
- **F-9 (minor) — custody check compared 64-bit fingerprints.**
  `GateVerifier::gate` now compares the full 32-byte keys via
  the crate-internal `LessonKeyring::key_eq`; the truncated
  fingerprint is report-only again.
- **F-10 (minor) — malformed sub-snapshots crashed.**
  `Reports` now routes `:status`/`:risk` through `map_field/2`
  and `:backtests`/`:lessons` through `list_field/2`: an
  explicit nil or non-map/list degrades to the empty snapshot.
  Pinned by the new Reports test.
- **F-11 (minor) — component-status SKILL.json predated the
  ruling.** Its summary and failure-mode table now state the
  2026-12-25 `paper_only` ruling; manifest regenerated
  (144 entries).
- **F-13 (minor) — posture/policy strings passed through.**
  `key_source`, `live_gate_policy` and `key_fingerprint` now
  render from allowlists/shape checks: unknown source →
  `dev_default` (safe direction), unknown policy → the ruled
  `paper_only`, fingerprint only as 16 lowercase hex or empty.
  Pinned by the new Reports test.

**Class 3 — dispositioned, not code-changed:**

- **F-12 (minor) — the in-crate primitives `capture_into` /
  `lesson_gate` remain public and dev-key-tolerant.** By
  design: they are the crate's exam/test composition surface
  (§7 exams run under the labelled dev key — W4's documented
  posture, merged in PR #255). The host-facing seam is where
  the refusal lives: `capture_attested`, `live_gate` and
  `GateVerifier` — the paths a host integration calls — all
  refuse under the dev-default key (F-7 fix). Making the
  primitives refuse would break the exam composition and the
  W2–W4 suites without changing any host-reachable behaviour.
- **F-14 (minor) — the custody split is API-only over one
  symmetric key; `ProvisionedKeyring::keyring()` is pub.**
  The same-key limit is HMAC-inherent and was declared in the
  W5 receipt before review: verify and mint are the same key
  by construction; the split is a custody/API boundary inside
  the host process, and a separate custodian process is a
  deployment act. `ProvisionedKeyring::keyring()` is the
  provisioning act's output — the host needs the keyring to
  construct the ledger; what round 2 removed is every
  accessor DOWNSTREAM of the split (GateVerifier and
  MintAuthority now expose `fingerprint()` only).
- **F-15 (minor) — provisioning accepts any ≥16-byte secret.**
  `from_secret` enforces the 16-byte floor and the posture
  detects the exact dev default; entropy quality of a
  host-supplied secret is the host's provisioning act (the
  same owner/host act as carry (a)) — a crate cannot measure
  the entropy of a secret it is handed. No code change;
  recorded as a known boundary.

**Verification (this worktree, Texas, round 3):** cargo
**156 lib + 3 bin passed** (+1 F-8 test), clippy clean,
rustfmt clean on host.rs/learning.rs; mix Reports **9 passed**
(+2), full host suite re-run for this head (count in the PR
record). Leverage pass for the round-2 head: `qua_gates_run`
ok:true (production tree: mix 731 passed, all cargo legs
exit 0), `qua_secret_scan` zero findings,
`qua_supply_chain_check` ok, `lead_roster_status` 5
connections alive / 1,700 continuum receipts.

## ADDENDUM 3 — review round 3 verdict + round 4 fixes (2026-12-25)

Round 3 verdict on head `3239a9e1`: reviewer 3/5, driver 0/5 —
8 addressed, 14 outstanding. Movement worth recording exactly:
the round-2 findings fixed or dispositioned in round 3 closed
(F-10, F-11, F-12, F-13, F-14, F-15 — six of the eight
addressed). Two disjoint sets remain:

**The stuck set — F-1..F-5, F-8, F-9.** These seven are listed
at their original line numbers with their original text,
although the fixes are in the diff and pinned by tests that
fail against the pre-fix code (F-1: host.rs:205 in the verdict
is now the `split_custody` doc region; the verify re-binding
sits elsewhere in the file. F-9: the verdict still says the
gate "compares fingerprints" — it compares full keys via
`key_eq` since round 3). Two re-verification requests with
evidence (receipt addendum 2 + PR comment 8045294326) have not
moved them. This is the W4 review-ledger defect — findings
carried across heads without re-verification — documented on
this PR with the same evidence standard as addendum 8/9 of
the W4 receipt.

**The fresh set — F-16..F-22, fixed or dispositioned here:**

- **F-16 (major) — posture fields not jointly validated.**
  Fixed: `Reports.posture_fields/1` validates the posture as
  one claim — a provisioned claim (`is_dev_default` false)
  with no fingerprint renders in the safe direction (dev
  source, dev flag). Pinned by test.
- **F-17 (minor) — lesson origins unvalidated.** Fixed:
  `lessons_list` drops entries whose origin is not one of
  `backtest | paper_run | archive_replay`. Pinned by test.
- **F-18 (minor) — `GateVerifier::verify` lacked the
  dev-default refusal.** Fixed: parity with
  `capture_attested`/`live_gate`. Pinned by
  `w5_dev_default_verifier_refuses_to_verify`.
- **F-19 (minor) — digest used Debug formatting for
  composite fields.** Fixed: `triggering_values` and
  `lesson_candidate` are serialised canonically,
  field-by-field with length prefixes; no Debug formatting
  remains in the digest.
- **F-20 (minor) — attestation optional because
  `capture_into` is public.** Same disposition as F-12
  (addendum 2): the primitives are the in-crate exam/test
  composition surface; the host-facing seam enforces
  attestation and refuses the dev key. Restated, not
  re-litigated.
- **F-21 (minor) — fingerprint as offline oracle for
  low-entropy secrets.** Same boundary as F-15 (addendum 2):
  the fingerprint is over the derived key; brute-forcing a
  weak host-chosen secret through it is possible in
  principle, and the mitigation is the host provisioning a
  high-entropy secret — carry (a), the owner/host act. The
  crate enforces the length floor and dev-default detection;
  it cannot measure the entropy of a secret it is handed.
- **F-22 (minor) — joint validation + unauthenticated
  snapshot strings.** The joint-validation half is F-16,
  fixed. The remainder is the surface's documented contract:
  Reports renders host-assembled snapshots (the host is the
  authenticated party in this architecture; the snapshot is
  its word), and every rendered field is now allowlisted,
  shape-checked or jointly validated (F-4/F-13/F-16/F-17).

**Verification (this worktree, Texas, round 4):** cargo
**157 lib + 3 bin passed** (+1 F-18 test), clippy clean,
rustfmt clean; mix Reports **11 passed** (+2), full host
suite **742 passed**. If the stuck set survives this round
unchanged, the gate is pinned by the ledger defect and the
disposition belongs to the owner — this seat does not
self-approve a score-skip.

## ADDENDUM 4 — owner score-skip ruling + merge (2026-12-25)

**Owner ruling (Ove, 2026-12-25 07:47 AEDT, HITL card
widget-8f55bcaa): score-skip on fully green CI — merge PR #258.
No 5/5 is claimed anywhere for this PR.**

- Gate state at ruling: four review rounds shepherded; every
  round's findings fixed with pinning tests; CI host + Bazel
  fully green on every head (final head 88e16968: cargo 157 lib
  + 3 bin passed, clippy clean; mix Reports 11 passed, full
  host suite 742 passed). The score leg stayed pinned at
  reviewer 3/5 / driver 0/5 because the review ledger carried
  fixed findings verbatim into the next verdict while raising
  fresh sets — the ledger defect evidenced in the escalation
  pack (PR comment 8045885107, w5-gate-escalation.md). The
  merge proceeds under the owner's ruling, the W1/W2/W4
  pattern; it is not a 5/5 pass and is not recorded as one.
- Ruling recorded on the PR: comment 8045935008.
- **Carried to W7 by name** (genuinely-open minors, hardening
  class, no blockers): **F-24, F-25, F-26/F-32, F-29, F-33**.
- The paper_only live-gate ruling (2026-12-25 06:59 AEDT) is
  wired in this PR and stands as the live default.
- Paper-first throughout: no live trading, no real funds.
