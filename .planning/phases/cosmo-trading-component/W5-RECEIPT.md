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
