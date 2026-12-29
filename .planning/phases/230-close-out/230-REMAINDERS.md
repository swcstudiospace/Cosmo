# v26 remainders register (CLO-03)

Holder "orchestrator" is the session shipping v26; "owner" is Ove. Defaults are recommendations, not
rulings. HTIL questions are on the shared bus, project `cosmo`, graph `v26-open-remainders`.

## Shipping

| ID | Item | Holder | Next step |
|---|---|---|---|
| R26-01 | Resolved: PRs #338–#341 are merged (`main` `4b6dd21e`, host-ci run 52415273945 green). The close-out PR is still to merge | orchestrator | Merge it, then complete COSMO-30, 124–127, 105, 106, 109, 131 |
| R26-02 | Resolved: 226.4.1 ran on merged `4b6dd21e` (`226-VERIFICATION.md`); 226.4.2 is written | none | None |
| R26-03 | Resolved: executor suite 71/71 in CI, twice, including without `openat2`. The stall at 8 or more threads was seen only in the agent sandbox | none | None |

## Owner-gated

| ID | Item | Holder | Next step (recommended default) |
|---|---|---|---|
| R26-10 | Release and deploy of main, and the model bridge install (228.1, AUD-01); needs `bridge.py` from the Muse VM and a seat that claims dispatches. `htil-925f308eb099` | owner | Release `main` with the bridge serving; steps in `228-01-PLAN.md` and `226-VERIFICATION.md` |
| R26-11 | Release verification (226.4.3, BULK-03 not complete; 230.2, CLO-02) | owner, then orchestrator | Run checklist 226.4.2 and record the released commit |
| R26-12 | DP3 board export and live mirror parity, live side-by-side, live latency, `board_mirror` grant and Muse-side sync hook (228.3, BULK-02 not complete, AUD-03; O1–O3, O8). `htil-89583a3808b8` | owner | Consent for board-core tables only via `exportSpaceData`; delete the export afterwards |
| R26-13 | DP1 cutover (stays `:space`), DP2 exposure (stays loopback), `queryEntries` port (O9) | owner / T5 | No action in v26 |
| R26-14 | Stale dispatches `dsp-6ee51103d0a8`, `dsp-360e384f830e` (and `dsp-f8d883b5b238` if open); Muse chat export. `htil-1b170d01d5c2` | owner | Cancel once a bridge serves; drop the export |
| R26-15 | P3 bounded paper run and P4 evaluation (229.2, 229.3). `htil-2be1615a6ef6` | owner | Hold until the run-start ruling (CHARTER §7.1) |
| R26-16 | W7 evaluation report missing (W7-REPORT-MISSING) | owner | Write it with the P4 evaluation |
| R26-17 | `paper_session` signs with `LessonKeyring::dev_default()`; a host secret alone does not change that | owner | Rule with P3; using a real key needs a trading code change |
| R26-18 | W6-R1 public-testnet settlement and AltDA | owner | Leave deferred |
| R26-19 | Wire `Cognitiveos.Runtime` (224.4). `htil-559745168ad9` | owner | Keep off |

## Carried from phase 227 (open rows of `227-SUMMARY.md`)

| ID | Item | Holder | Next step (recommended default) |
|---|---|---|---|
| R26-30 | CQ227-02: `omega prime` names in 11 carried skills | future skills pass | Edit sources, then `mix skills.build` |
| R26-31 | CQ227-04: `seat_contract_test.py` integration run | bridge environment | Run after R26-10 |
| R26-32 | CQ227-11: unused `grokbot-image-publish` environment and config | owner | Delete both |
| R26-33 | CQ227-17: `~/.omega-host`, `omega_plane`, `OMEGA_*` names | owner | Keep; a rename needs a migration programme |
| R26-34 | CQ227-24: capacity allowlist and seat registry prepared, not performed | owner | Operator acts |
| R26-35 | CQ227-30: boot persistence not reboot-tested | owner | Check at the next planned reboot |
| R26-36 | CQ227-31: health watchdog restart seen only with a stub | owner | Accept |
| R26-37 | CQ227-46: shellcheck not run on `deploy/*.sh` | directed PR | Add a CI step |
| R26-38 | CQ227-47, -51: load flakes (`jobs_test.exs` cap/kill, `FlowTest` dedupe id, `TeeTest` unwritable ledger) | test-stability work | Fix the causes, no weaker assertions |
| R26-39 | CQ227-52: v25 HTIL defaults (`htil-8eff60f5d18e`, `htil-922550da844a`) | owner | Keep Rust twin and `:enforce` |

CQ227-29 (W5–W7 pending) is this milestone and is covered above.

## Recorded limits

| ID | Item | Holder | Next step |
|---|---|---|---|
| R26-50 | Redaction known limits (`225-01-PLAN.md`); secrets already in journals stay | owner | Accept, or widen the key list in a directed PR |
| R26-54 | `workspace_read` returns the sha256 of the real bytes beside length-preserving masks, so a low-entropy masked secret can be guessed offline (PR #341 F-19, waived) | owner | Accept (the header is the edit precondition), or change that contract in a directed PR |
| R26-51 | Original W1 19-row porting table not in the repo | owner | Reconcile the inventory if it is supplied |
| R26-52 | `Workspace.search` above 2 s under load | none | Accept; reopen with a quiet-host timing |
| R26-53 | The one Dialyzer ignore (`event_currents/checkpoint.ex`) kept, not re-verified in 228 | none | Accept; new warnings fail CI |

`htil-a14abfa28a61` (v25 outstanding waves) was answered "build now"; v26 is that build.
