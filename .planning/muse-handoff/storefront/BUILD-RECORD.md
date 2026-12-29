# Storefront W3 — build record (scratch-clone lane)

- Lane: scratch clone `/data/administrator/scratch/storefront-w3/cosmo`, branch `feat/storefront-w3-toolset`, from origin/main @ `101bb8bd`.
- Owner clearance: Ove stamped "unblock" 2026-12-29 19:48 AEDT against the prepared sentence for this clone. The execution-risk check did not fire again during the build.
- Uplift: session `15d5c746-b232-4149-a42b-a106b3fcad0d`, verdict `invalid` (known invalid_plan defect; no `planned` claimed) — proceeded per Ove's 19:03 pre-ruling on the produced six-wave tree + DESIGN.md. Clarify defaults: fee tables exactly as printed in DESIGN.md §2, labelled secondary-sourced; one PR.
- Realm: fresh PASS for the Cosmo workspace — receipt `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-29-storefront-w3-build2.json` (a PASS never carries forward; this lane's own probe).

## Built (all 12 DESIGN §11 units)

- Five Rust crates under `cosmo_host/native/` — `storefront_margin`, `storefront_match`, `storefront_compliance`, `storefront_tags`, `storefront_upsell` — 29 cargo tests, incl. the §2.5 conformance fixtures to the cent (Example A: landed 5781c, net 683c, 759bp ⇒ kill rule 4; Example B: net −283c ⇒ kill rule 2; drinkware: cash 872c / economic 805c, no-CoO +34c).
- Elixir contexts `CosmoHost.Storefront.*` (Scope, Margin, Provenance, Gates, Compliance, Tags, Listing, Upsell, Fees, KeepaRead, Status, Config, Ledger, Nodes) over the 13 §8 ledger tables (dual ETS/Databend mode) and the host continuum; SP-API + Keepa + AcosHelper boundaries; KeptTools surface 53 → 72 tools; `store_listing_submit` approval-write, refuses in paper mode naming the W4 Decision.
- SKILL.json `storefront/storefront` (W3.4); manifest regenerated 152 → 153; verified via `skill_read`.

## Verification (in the clone)

- `mix compile` clean, no warnings.
- `test/storefront/storefront_test.exs`: **24/24**.
- Affected existing suites green: kept_tools, desk_core, bounded_compute, bounded_surface, state_writes, skills, skills_verify, kept_tools_followups, gate_receipt, wanda delegation (after building the gitignored cosmo_kernel port binaries — a fresh-clone gap that pre-exists this change; the skills-verify suites fail without them on baseline too).
- `structured_output_test` F-5/F-6: times out at the default 60s under Texas load (~180 on 48 cores); passes standalone in 76.9s with a raised timeout, on code paths this change does not touch.

## Design discrepancy noted

DESIGN §4.2's summary line says "9 read, 9 paper-write, 1 approval-write"; its own table gives 10 read / 8 paper-write / 1 approval-write across the same 19 tools. The table was built (roster: `store_tags_set` + `store_tags_query`, not separate assign/remove tools).

## PR / gate law

- PR: https://github.com/swcstudiospace/Cosmo/pull/354 — head `6a8fef84`.
- Commission gate law: 5 review rounds, findings to this seat (originating session), final score recorded as achieved, merge on all-green CI.
- Reconcile (owed until merge): canonical `/home/administrator/src/repos/Cosmo` fetch → merged main, HEAD == origin/main verified, tree accounted, recorded here; first-merged-first among the parallel Books W3 / LSP B1 lanes. Clone disposition after reconcile.

## Review round 1 (head 6a8fef84) — 1/5, 17 findings, all addressed

CI round 1: Bazel PASS; host FAILED on `mix format --check-formatted`
(new files unformatted) — fixed by a format commit (34c3191b); host then
PASS (7m7s). Pre-existing unformatted files on main
(data_mesh/certifier.ex, workpool.ex) were deliberately excluded from
both format commits.

Review verdict 1/5, driver 0/5: 3 blocker / 10 major / 4 minor — all
substantive, all fixed in d652d95e with regression tests (storefront
suite 24 → 35; cargo margin 11, compliance 7, upsell 6; affected
suites 130/130):

- F-1/F-15 receipt-only sufficiency is per-gate complete (each of
  ASIN/brand/category needs its own fresh approved check).
- F-2 invoice with no unit quantities cannot grade invoice_grade
  (compliance crate guard).
- F-3 unknown compliance class fails closed (incomplete).
- F-4 compliance verdict over the union of classes.
- F-5 gate checks record their checker (+ ledger column).
- F-6 empty-string SP-API credentials count as absent.
- F-7 SpApi.config/0 made private.
- F-8/F-16 submit preconditions (passing validate + fresh approved
  restriction) moved BEFORE the external call; the landing sequence
  activates the draft node and honours LAND — refused LAND records
  `submission_unlanded`, reports NOT live. (Round-1 code ignored the
  LAND result entirely and the node was still `proposed`: the review
  was right that a "landed" claim could be false.)
- F-9 S&S excludes receipt-only stock (§9).
- F-10 bundle contribution carries other_deductions.
- F-11 zero/negative weight = named error, not a NIF panic.
- F-12 non-integer dims rejected by name in both paths.
- F-13 Keepa spends no token without a transport.
- F-14 ensure_tables called at StoreKeeper boot (SQL backend).
- F-17 tag provenance derived, never caller-supplied; protected tag
  removal refuses except the internal tier path while the tier stands.

## Friction: formatter version skew (round 2 CI)

Round 2 host CI failed the format step again — on files the Texas
formatter considered clean. Diagnosis: Texas carries Elixir 1.18.3;
host-ci pins Elixir 1.20.5 / OTP 29, and the two formatters disagree
(long `do:` lines, case-clause expansion). Fix: Elixir 1.20.5
precompiled (otp-27) installed at
/data/administrator/scratch/elixir-1.20.5 on Texas; tree reformatted
with it (939aceda); `--check-formatted` clean under 1.20.5. The 1.20
formatter touches only this change's files — the two pre-existing
files the 1.18 formatter kept churning (certifier.ex, workpool.ex)
are untouched under 1.20, confirming they were never unformatted by
CI's measure. Lesson for later lanes: format Cosmo work with the
CI-pinned Elixir, not the host's.

## Leverage pass — complete (receipts in leverage/)

All nine calls returned receipts: lead_roster_status, lead_doctor,
durable_status, omega_capacity, cron_jobs_list, ult_status,
lead_brief, qua_secret_scan (ok, 0 findings),
qua_supply_chain_check (verdict ok), and qua_gates_run (landed
2026-12-29 10:27Z after a ~7.7 min run). qua_gates_run overall
ok=false — against the PRODUCTION tree (this change is not in it):
1 cargo failure (executor protocol test
`a_job_runs_on_after_its_start_and_is_read_in_pieces`) and 9 mix
failures (8× Agent.DistroTest, 1× Continuum.ReconcilerTest) — all
pre-existing suites in other lanes' domains; none touch the
storefront surface. Recorded as observed, not repaired here (not
this lane's code; the distro failures belong to the BW3 lane's
domain).

## Dialyzer step (round 3 CI)

Format passed under 1.20.5; the host job then failed at the
dialyzer step: "Total errors: 3" with one detailed block printed —
listing.ex:528 pattern_match_cov (a catch-all clause dialyzer
proves dead against Nodes.transition's spec). That clause is
removed locally; the other two errors are not detailed in the CI
log, so a local `mix dialyzer` run is queued behind the Texas
concurrency governor (lane cosmo-storefront-w3, waiting on the
load window — recorded in the governor QUEUE.md, not a block).
