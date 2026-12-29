# v26 milestone audit — Open remainders (2026-12-28)

Goal: finish what was left of superlean deepening (W5, W6, W7, WZ), SI Waves W4, the v23/v24 audit
open items and the trading paper run. Requirements: `v26-REQUIREMENTS.md`. Tracker: Plane project
COSMO (programme COSMO-98).

**Status: shipped, with owner-gated gaps.** All v26 code is merged (`main` `4b6dd21e`); nothing is
deployed. BULK-02, BULK-03, AUD-01, AUD-03 and CLO-02 wait for owner acts.

## Delivery

| Phase | PR | State | Gate |
|---|---|---|---|
| 224 | #338 | merged `c9853d4b`, 2026-12-28T23:20:37Z | Muse review 5/5 |
| 228 | #339 | merged `b1947a48`, 2026-12-28T23:49:05Z | all 4 findings false positive (dispositions on the PR) |
| 226 | #340 | merged `4b6dd21e`, 2026-12-29T00:15:13Z | 3 review rounds |
| 225 | #341 | merged `dc630993`, 2026-12-29T00:02:23Z | 3 review rounds |
| 227, 229, 230 records | #343 | merged `84663a2e`, 2026-12-29 | docs only |

Merged under the owner's ruling: all CI green, no 5/5 review score required.

## Requirements

| ID | Status | Evidence or gap |
|---|---|---|
| QRS-01 | met (#338) | five `qr-spec-*` skills from the vendored SPECs; `spec_carry_test.exs` |
| QRS-02 | met (#338) | `224-GAP-MAP.md` rows all present, each with a test; no float introduced |
| ALP-01 | met (#341) | `225-INVENTORY.md`, rebuilt because the W1 table is not in the repo |
| ALP-02 | met (#341) | `cosmo_redact` NIF for the one open row; `225-CONTINUUM-CHECK.md` |
| ALP-03 | met | written from public token formats; no code copied |
| BULK-01 | met (#340) | `226-CENSUS.md`: no move, reasons per module; behaviour tests unchanged |
| BULK-02 | **not complete** | T2 and T3 built and fixture-tested (#340); live mirror parity and latency not run (DP3) |
| BULK-03 | **not complete** | 226.4.1 pre-release checks and 226.4.2 checklist done on `4b6dd21e` only; no release run, no release of main verified |
| CQ-01 | met | `227-SUMMARY.md`: 55 rows against `62fb624c` (23 fixed, 12 open, 16 refused, 4 owned by 228) |
| CQ-02 | met | the owner directed no fix PR, so none shipped; SOTA Hardening not touched |
| AUD-01 | **not met** | bridge not installed (owner-gated) |
| AUD-02 | met (#339, #341) | executor fix and regression test (#339); kill-race test change in #341's jobs tests; executor 71/71 twice in CI |
| AUD-03 | **not met** | no real export (DP3 consent) |
| AUD-04 | **partial** | closed items recorded in the v23 and v24 audits; owner rulings pending |
| TRD-01 | met | gate policy default `paper_only`; no funds, keys or live path added |
| TRD-02 | met | P3 not started; no ruling recorded |
| TRD-03 | met | no trading code changed |
| CLO-01 | met | Plane states match the merged PRs and records (2026-12-29); owner-gated issues stay open (`230-SUMMARY.md`) |
| CLO-02 | **not met** | production does not run a v26 commit |
| CLO-03 | met | `230-REMAINDERS.md` |

## Review findings

| Phase | Outcome |
|---|---|
| 224 | adversarial review: no blocker, three warnings, all fixed; Muse 5/5 |
| 225 | one blocker (edit unmasked a key) plus warnings, fixed. Muse, 3 rounds: fixed F-2, F-3, F-4, F-5 to F-7, F-12 (colour-code boundary), F-13 (blank lines in a key body); F-18, F-19, F-26 waived as known limits; rest false positive |
| 226 | one blocker (display caps hid newest entries) plus warnings, fixed. Muse, 3 rounds: fixed F-1 (hardening), F-7, F-8, F-9, F-10, F-13, F-15; rest dispositioned |
| 228 | Muse: all 4 findings false positive |

Recorded limit (#341 F-19): `workspace_read`'s sha256 header of the real bytes plus length-preserving
masks allows offline guessing of low-entropy masked secrets (`225-01-PLAN.md`, R26-54).

## Gates

host-ci run 52415273945 on `main` at `4b6dd21e` (all v26 code) succeeded: compile with warnings as errors,
format, credo, dependency audit, dialyzer, sobelow and clippy; `mix test` 1314 passed, 2 excluded; `cargo test`
cosmo_native 5, cosmo_kernel 17, cosmo_executor 71 (twice, once without `openat2`), cosmo_redact 15.

## Open

- Run the release checklist (`226-VERIFICATION.md` 226.4.2) once the owner releases.
- Owner questions open on HTIL: deploy `htil-925f308eb099`, DP3 export `htil-89583a3808b8`, stale
  dispatches `htil-1b170d01d5c2`, paper run P3 `htil-2be1615a6ef6`, Cognitiveos runtime
  `htil-559745168ad9`.
- W7 evaluation report missing; `paper_session` uses `LessonKeyring::dev_default()`.
- Everything else with holder and next step: `phases/230-close-out/230-REMAINDERS.md`.
