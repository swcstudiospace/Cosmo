# Phase 227 — Code-quality census

Census of 55 rows against `main` `62fb624c` (2026-12-28): 23 fixed, 12 open, 16 refused, 4 owned by 228. Code was read on `main`; PR states,
Dependabot alerts, org runners and the environment came from GitHub; the release, unit and boot time from the host.
No tests were run and no code changed.

## Census

| ID | Source | Item | Status | Evidence or holder |
| --- | --- | --- | --- | --- |
| CQ227-01 | cosmo-true-form/REMAINDERS.md | R-TF-1: console stored-record keys `omega-prime` | refused | moot here: `console/` was removed from the repository (33d8ebcb); no `actions.ts`/`schema.ts` is on main |
| CQ227-02 | cosmo-true-form/REMAINDERS.md | R-TF-2 (and 206): omega-era names in carried skills | open | partly fixed (206 #232; superlean W2 #216); 19 lines in 11 `priv/skills` SKILL.json files still say `omega prime`/`omega-prime`. Holder: a skills pass registered by 230 (regenerate the manifest with `mix skills.build`) |
| CQ227-03 | cosmo-true-form/REMAINDERS.md | R-TF-3 and W6: gated rewrites of docs/quantum-rainforest.md and structured-output.md | refused | both documents were removed in the docs reset (d2747e4d, #329); PR #334 writes the replacement set |
| CQ227-04 | cosmo-true-form/REMAINDERS.md | R-TF-4: session-provider `seat_contract_test.py` full integration run (unrun) | open | test is on main; needs a live bridge with a queued dispatch. Holder: bridge environment, after 228.1 installs the bridge |
| CQ227-05 | cosmo-true-form/REMAINDERS.md | R-TF-5: no systemd supervision | fixed | eb4bd67f (#288); installed unit is byte-identical to main |
| CQ227-06 | cosmo-true-form/REMAINDERS.md | R-TF-6: provider runtime checkout keeps a vendored OMEGA_PRIME.xml | refused | a separate tree outside this repository; the bridge seat's call |
| CQ227-07 | cosmo-true-form/REMAINDERS.md | R-TF-7: omega names in spike evidence and external-root paths | refused | deliberate: historical evidence and external contracts (closed by design in the register) |
| CQ227-08 | cosmo-true-form/REMAINDERS.md | W3-W5: receipts held Muse-side and claims 'unverified from this PR alone' (PD-1) | refused | the documents making the claims were removed (#329); main is now gated by CI, and receipts outside the repo cannot be re-derived |
| CQ227-09 | cosmo-sota-cleanup/SUMMARY.md | S1: #190 / #193 held | fixed | both merged: b52dadfe (#190), 4fd7e876 (#193) |
| CQ227-10 | cosmo-sota-cleanup/SUMMARY.md | S2: `packages/eventstream-ts` keep or remove | fixed | retired in f7d40451 (#219) |
| CQ227-11 | cosmo-sota-cleanup/SUMMARY.md | S3: `grokbot-image-publish` environment and config record | open | GitHub environment and `.github/grokbot-image-publish-environment.json` both still exist, no workflow reads them. Owner ruling; recommended default: delete both |
| CQ227-12 | cosmo-sota-cleanup/SUMMARY.md | S4: org-level ci-pool runners | fixed | the org runner list has no ci-pool-* registration (only mac-mini-1, vps-1); repository runners: 0. Changed outside the repo |
| CQ227-13 | cosmo-sota-cleanup/SUMMARY.md | S5: #177 + #201 held on review; #177 F-13 `.bazelignore` | fixed | merged 2ff7d7ca (#177), 0f0ac74b (#201); `.bazelignore` lists `**/target` |
| CQ227-14 | cosmo-sota-cleanup/SUMMARY.md | S6: #213 held on review | fixed | merged 5bd64f67 (#213) |
| CQ227-15 | cosmo-sota-cleanup/SUMMARY.md | S7: #202 not converging | fixed | #202 closed; rebuilt and merged as 742dd115 (#235) |
| CQ227-16 | cosmo-sota-cleanup/SUMMARY.md | R1-R5, R15: checkout dir, OTP app, modules, directories, NIF crate, assembled-logic XML | fixed | #221 8310f074, #223 4290d5bf, #224 98200e2c, #225 64b9ee28; checkout is `repos/Cosmo` |
| CQ227-17 | cosmo-sota-cleanup/SUMMARY.md | R6, R7, R13: `~/.omega-host` paths, `omega_plane` identities, `OMEGA_*` env names | open | still on main. Owner-gated rename; recommended default: keep (external contracts; a rename needs a dual-read migration programme) |
| CQ227-18 | cosmo-sota-cleanup/SUMMARY.md | R8, R10, R11: npm package name, console registries, `console/` folder | refused | moot: the package (#219) and `console/` (33d8ebcb) no longer exist |
| CQ227-19 | cosmo-sota-cleanup/SUMMARY.md | R9, and #204's four skills unregistered in the manifest | fixed | 1e8f4b3f (#216) converted and de-prefixed the carry; `mix skills.build` registers every SKILL.json (115 at W2, 140+ since #232) |
| CQ227-20 | cosmo-sota-cleanup/SUMMARY.md | R12, R14: retired-service files, social card, docs/omp-* | fixed | no omega service file on main; social card rebranded in efdaddd8 (#331); docs/omp-* removed by #329 |
| CQ227-21 | cosmo-sota-cleanup/SUMMARY.md | R16: stale local VM clone | refused | outside this repository |
| CQ227-22 | cosmo-sota-cleanup/SUMMARY.md | Continuation: TypeScript/Python residue | refused | what is left is deliberate: the Python session-provider and the one Node shim for TypeScript-only agentOS libraries (`omp-sandbox/package.json`) |
| CQ227-23 | cosmo-sota-cleanup/SUMMARY.md | Continuation: host, Rust and TS builds not Bazel-driven | refused | not a code-quality defect and no requirement asks for it; Mix and Cargo gates cover the builds |
| CQ227-24 | cosmo-sota-cleanup/SUMMARY.md | P-1 / P-2: capacity allowlist and seat registry prepared, not performed | open | operator acts, not code. Holder: owner; recommended default: register in 230 |
| CQ227-25 | cosmo-superlean-deepening/W3-TRANCHE2-OMP-SANDBOX-RUST.md | F-23: omp-sandbox server handles requests sequentially | fixed | 934bb5da (#261) serves each request on its own thread (hardened by 8930e9a8, #283) |
| CQ227-26 | cosmo-superlean-deepening/W3-TRANCHE2-OMP-SANDBOX-RUST.md | F-31 missing vmRoundTrip fake; F-10/F-20; stale review-ledger entries | refused | F-31 has no seam to fake and is exercised by up/e2e; F-10/F-20 are behaviour parity; the ledger entries are fixed code at old line numbers |
| CQ227-27 | cosmo-superlean-deepening/SUMMARY.md | W2: companion files of skills are not hashed by the manifest | refused | by design: `skill_read` serves only manifest (SKILL.json) entries; the generator and tests check that links resolve |
| CQ227-28 | cosmo-superlean-deepening/SUMMARY.md | W2-W4: 'production not relaunched' (unrun verification) | fixed | superseded by later releases; the live release is d2747e4d7b05 and `/health` answers ok with native loaded |
| CQ227-29 | cosmo-superlean-deepening/SUMMARY.md | W5, W6, W7 (and console T2/T3) pending | open | planned v26 work: phases 224, 225, 226 |
| CQ227-30 | cosmo-upgrade/02-PLAN.md, runners-upgrade/02-SUMMARY.md | Boot persistence never reboot-tested | open | host last booted 2026-12-24 17:38 UTC, before the unit was installed. Owner-gated reboot; recommended default: check at the next planned reboot (230.2 records it), do not force one |
| CQ227-31 | cosmo-upgrade/02-PLAN.md | Health watchdog restart only tested with a stubbed restart | open | the timer has not been seen restarting the real unit. Holder: owner (needs a fault injected on production); recommended default: accept |
| CQ227-32 | cosmo-upgrade/02-PLAN.md | Interim unit used ELIXIR_ERL_OPTIONS for the app root | fixed | the installed unit equals main and sets `COSMO_APP_ROOT` |
| CQ227-33 | runners-upgrade/03-SUMMARY.md | JobsTest race that left a gate failure unnamed | owned by 228 | naming fixed by 3c306ebf (#289); the flaky test itself is 228.2 |
| CQ227-34 | 204-host-hardening/SUMMARY.md | Deferred: dispatch check-then-act race | fixed | 2beb9254 (#249), originations under `:global.trans` |
| CQ227-35 | 204-host-hardening/SUMMARY.md, 208-agent-engine/SUMMARY.md | Deferred: `kept_tools` stubs and twin-crate coverage (208 left the stubbed tools out) | fixed | 435d97ee (#252); `@crates` lists all four crates |
| CQ227-36 | 205-quality-gates/SUMMARY.md | Open minimatch/uuid dependency alerts | fixed | no open Dependabot alert for them (the only two open are in `witness_program`, trading code, out of scope); `omp-sandbox/package.json` overrides uuid |
| CQ227-37 | 205-quality-gates/SUMMARY.md | `Req` migration not done | refused | all `:httpc` callers reach loopback services with timeouts; the dependency is not worth the transport risk (record's own reason) |
| CQ227-38 | 210-console-t1/SUMMARY.md | Live board parity run and /console/board capture (DP3) | owned by 228 | 228.3 (also in the v23 audit) |
| CQ227-39 | 212-kernel-resync/212-01-SUMMARY.md | `mode` not sent to the kernel | fixed | 3488f59b (#319); `session.ex` sends `kernel_mode/1` at open and on switch |
| CQ227-40 | 214-guest-executor/214-01-SUMMARY.md | Nothing talks to the executor; guest image must ship the musl binary | fixed | 3ae1fa0c (#320): `agent/guests/`, `deploy/guests/Dockerfile` builds the musl binary |
| CQ227-41 | 214-guest-executor/214-01-SUMMARY.md | `--sole`/`--hold`/`--end` tested only against a fake /proc | fixed | run in real guests: the job runs `--hold`, `install.sh` runs `--sole --wipe/--end`, `guests_live` 2/2 (v24 audit 219.4) |
| CQ227-42 | 215-host-approvals/215-01-SUMMARY.md | `COSMO_AGENT_RULES` wiring wanted | fixed | 3488f59b (#319), `config/runtime.exs` |
| CQ227-43 | 217-edit-safety-port-core/217-01-SUMMARY.md | No release run and host CI not run | fixed | released 92359bcc (v24 audit); CI ran on #321 |
| CQ227-44 | 218-context-compaction/218-01-SUMMARY.md | Wanda planner, drop/trim and fallback summary not ported | refused | different compaction design; out of the phase's scope, reasons in the record |
| CQ227-45 | 219-guest-per-session/219-01-SUMMARY.md | Credo warning in `agent/recovery.ex`; Nomad driver config not validated | fixed | credo passed on merged main 92359bcc; driver config proven by the live guest run (219.4) |
| CQ227-46 | 219-guest-per-session/219-01-SUMMARY.md | shellcheck never run on `deploy/*.sh` | open | not installed on the host and no CI step. Holder: a directed PR adding the step; recommended default: register in 230 |
| CQ227-47 | 219-guest-per-session/219-01-SUMMARY.md | Eight-job cap/kill test (`jobs_test.exs`) failed once under load | open | passed 6/6 on rerun; distinct from the two tests 228.2 names. Holder: the 228.2 test-stability work or 230 register |
| CQ227-48 | 220-verified-evidence-core/220-SUMMARY.md, 223-verified-host/223-SUMMARY.md, v25-MILESTONE-AUDIT.md | v25: not deployed | fixed | live release d2747e4d7b05 contains 345961b1 and ships `cosmo_verify_port` |
| CQ227-49 | 220-verified-evidence-core/220-SUMMARY.md, v25-MILESTONE-AUDIT.md | v25: `content` bytes equal to the unescaped JSON member, and SHA-256 vs its standard, not proved | refused | accepted limit; both are tested |
| CQ227-50 | v25-MILESTONE-AUDIT.md | v25: Rust port exits 0 with stdout closed at start (Rattle port 5) | refused | Rust std ignores EBADF on stdout; the host always gives the port a pipe, and a broken pipe or full device exits 5 on both |
| CQ227-51 | v25-MILESTONE-AUDIT.md | v25: `FlowTest` dedupe-id and `TeeTest` unwritable-ledger tests flaky under load | open | both tests still on main, passed on rerun and in CI. Holder: 228.2-style test work or 230 register (not among 228's two named tests) |
| CQ227-52 | v25-MILESTONE-AUDIT.md | v25: HTIL defaults (verifier binary, mode, outstanding waves) | open | owner; recommended default: keep the defaults in force (Rust twin, `:enforce`, waves tracked as PRDs) |
| CQ227-53 | v25-MILESTONE-AUDIT.md | v25: F-5 no rollback after a failed EFFECT (waived) | refused | rollback could destroy another writer's bytes (HTIL default taken) |
| CQ227-54 | v23-MILESTONE-AUDIT.md | v23: dispatch window / kept_tools stubs / cosmo_kernel coverage; board parity; Muse chat export; stale dispatches; Dialyzer ignores; review pipeline | owned by 228 | all six Open bullets; 228 writes the dispositions |
| CQ227-55 | v24-MILESTONE-AUDIT.md | v24: no model bridge; two flaky tests; accepted ledger-rollback limit (also 216 summary) | owned by 228 | all three Open bullets; 228 writes the dispositions |

## 227.3 Directed fix PRs

The owner has directed no code-quality PR for W4, so none was opened or merged. The two open PRs (#332, #334) belong
to other programmes. SOTA Hardening was not touched.

## Write-back

Each source record has a "Phase 227 dispositions" section. The v23 and v24 audits were not edited: phase 228 owns them.
