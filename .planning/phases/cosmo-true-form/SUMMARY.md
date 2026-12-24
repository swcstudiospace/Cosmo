# Cosmo True Form — programme record

Commissioned 2026-12-24 by the owner: the host takes its true Cosmo
naming at full depth. Target scheme (decided in W1): directory
`cosmo_host/`, OTP app `:cosmo_host`, modules `CosmoHost` /
`CosmoHostWeb`, NIF crate `cosmo_native`. Historical record
(`.planning/**`, `.receipts/**`, CHANGELOG history, ADR titles) is
provenance and is NOT renamed.

## W1 — Census & rename map: COMPLETE

Priced work order, held Muse-side at
`~/workspace/programmes/cosmo-true-form/w1/` (four deliverables):

- `census.md` — tree/naming census @ `4fd7e876`: 1,694 tracked files;
  runtime naming concentrated in `omega_host/` (294 paths, 136+ module
  declarations: OmegaHost 107, OmegaHostWeb 29); host-proper conforms
  on no-TS/no-Python; bulk-in-Rust violated (NIF crate 82 LOC).
- `rename-map.md` — the priced rename inventory R1–R11 with blast
  radii and the PR slicing PR1–PR5 (each independently green; PR3 is
  the only production-moving PR and is coordinator-gated).
- `docs-gap.md` — documentation gap analysis for the rename window.
- `supercompute-explainer.md` — Quantum Rainforest / CognitiveOS
  explainer feeding the design-law record.

Leverage pass at W1: qua_gates_run ok (339 tests passed, cargo 1
passed), lead_brief / lead_doctor / lead_roster_status / ult_status
all answered.

## W2 — Rename execution (in progress)

- PR1 — Modules only (R3+R4+R6): `OmegaHost`→`CosmoHost`,
  `OmegaHostWeb`→`CosmoHostWeb`, `lib/omega_host/`→`lib/cosmo_host/`,
  `lib/omega_host_web/`→`lib/cosmo_host_web/`, test trees likewise,
  plus the Rustler init string (`Elixir.CosmoHost.Native`). Directory
  `omega_host/` and OTP app `:omega_host` deliberately unchanged in
  this PR. This programme record rides in PR1.
  LANDED: PR #221, merge commit `8310f074` (functional CI green;
  review headline 3/5, driver 0/5 round 2 — merged under the owner
  score-skip rule, no 5/5 claimed; the one substantive major, the
  stale tracked `.so`, was fixed in-PR; two further majors were
  refuted on evidence — a cited `lib_bak/` tree that does not exist
  and the stdlib-only forge runner).
- PR2 — NIF (R5): `native/omega_native/`→`native/cosmo_native/`,
  crate + `.so` rename, loader updates (incl. KeptTools cargo paths
  and host-ci working directory); native equivalence/dirty tests are
  the gate. LANDED: PR #223, merge commit `4290d5bf` (functional CI
  green; review headline 3/5, driver 3.5/5 — score-skip, no 5/5
  claimed; both findings dispositioned on evidence).
- PR3 — OTP app + directory (R1+R2+R11): `:omega_host`→`:cosmo_host`,
  `omega_host/`→`cosmo_host/`, config/app_dir/CI paths, session key
  and health app string. PREPARED AS A HELD DRAFT ONLY (W2 executor
  run, 2026-12-24) — production relaunch is coordinator-gated and has
  NOT been executed; production still serves from `omega_host/` on
  main. Deliberately unchanged even here: the connector token path
  `~/.omega-host/connector-token` (external file contract — the
  relaunch runbook must keep the token at that path) and priv/skills
  content (skills data).
- PR4/PR5 (satellites, docs) are later waves, not in this run.
