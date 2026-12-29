# W1 Record — Census & the upgrade register

Completed 2026-12-29 (Cosmo 50 logic upgrades, Wave 1 of 10).

## 1. The register

`REGISTER.md` (programme folder) is the definitive set: **39 upgrade
units (L-01…L-39) against the commissioned 50**, reconciled from the
three evidenced sources, each item exactly once and source-cited:

- logic-upgrade W7 record ambiguity register A1–A8 + its §1 unbuilt
  novel elements;
- the logic CENSUS (23 constructs);
- the Cosmo Build Plan inventory (F-01…F-47, U-01…U-05).

The shortfall (11) is stated, not padded. Cross-references counted
once at their build homes: F-28 → L-19, F-29 → L-08…L-13 + L-02 +
L-14, F-30 → L-03, F-31 → L-21 + L-18, U-05 → L-02. Excluded per the
commission: F-42, F-43, F-45 (owner-held); the gate fd fix (re-port
W12). Observed-but-not-commissioned items are named in the register
(F-12 desk gaps P-1/P-2; the CENSUS #20 path correction).

Per-wave unit counts: W1: 1 · W2: 2 · W3: 4 · W4: 6 · W5: 4 · W6: 3 ·
W7: 10 · W8: 5 · W9: 4 = **39**.

## 2. A2 — Core ci-ship re-dispatch (register L-01)

- Status check first: the re-port programme's ci-ship run
  `run-20261228T214536Z-9fef98e1` is still **running** (verified live
  via `core_status` through the custom.core helper).
- The re-dispatch was attempted for this programme: **refused, helper
  exit 3, reason `same-tool-non-terminal-run`** — the same refusal the
  prior programme recorded. A2 therefore remains owed and re-fires
  when the re-port run closes; it is carried in the register as L-01
  and re-checked at W10.
- This programme's GSD record is carried meanwhile by the fallback run
  (precedent: the logic programme's own fallback): autonomous dispatch
  fell back to workbook-select (exit 1 = proceed), run
  **`run-20261228T230913Z-588175eb`**, transitioned to **running**
  through the runner (the single writer of `.gsd/` records).

## 3. Plane materialisation (workspace swcstudiospace, project COSMO)

Parent **COSMO-156** (In Progress) with codeblocked PRD; wave
sub-issues, each with a codeblocked PRD naming its register units:

| Wave | Issue | State |
|---|---|---|
| W1 | COSMO-157 | In Progress → Done at this record |
| W2 | COSMO-158 | Todo |
| W3 | COSMO-159 | Todo |
| W4 | COSMO-160 | Todo |
| W5 | COSMO-161 | Todo |
| W6 | COSMO-162 | Todo |
| W7 | COSMO-163 | Todo |
| W8 | COSMO-164 | Todo |
| W9 | COSMO-165 | Todo |
| W10 | COSMO-166 | Todo |

## 4. Scaffolding receipts (commission-time)

- Kanban: parent `goal_d10a8ee084d5`; wave children W1
  `goal_54bf0a76b4bd`, W2 `goal_08a731929381`, W3 `goal_8ca51f8b6270`,
  W4 `goal_e96516066bcc`, W5 `goal_09ebdf2fda86`, W6
  `goal_280bf6ffee45`, W7 `goal_80fcb35164ed`, W8 `goal_832cf4004d52`,
  W9 `goal_2c8a529e9ec9`, W10 `goal_48c7a534b646` — all active from
  commission.
- Agent Tasks Space: task **144**, follow **000-000-128**, with the
  verbatim prompt, the hand-authored plan and the 10-wave TODO.
- State file + `.planning/` (ROADMAP.md, STATE.md, this phase record).

## 5. Notes for later waves

- Vitals at commission: host/ledger/reconciler/ultrathink green;
  texas_load RED (open itch, aggregate workload, diagnosed; no
  authorised single fix; not a programme block). Schedule proof/gate
  runs into load windows and say so.
- The canonical Cosmo tree's occupancy must be checked at W2 start
  (the logic programme's landing was owed precisely because the tree
  was occupied for its whole life); Realm pre-flight PASS (fresh, per
  workspace) precedes any coding in Cosmo or supercompute.
- One Decision is carried: **A5** (Superpositions two-floor
  reconciliation) at W4 — prepared as a single switch for Ove via the
  main seat; the programme does not pick a winner silently.
