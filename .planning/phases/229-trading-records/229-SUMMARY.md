# Phase 229 — Trading hardening record

Records only. No code changed and no paper run was started. 229.1 and 229.4 are recorded;
229.2 and 229.3 stay open behind the owner's ruling.

## 229.1 Repo records

Searched: the tree, `git log --all` for both file names and citations, and the Muse programme
folder `~/src/repos/muse-work/programmes/cosmo-trading-component`.

### P2-RECEIPT.md — absent

Never committed. `cosmo-trading-paper-run/PLAN.md` cites it, but no commit on any ref adds it.
This record states the absence; no receipt is reconstructed after the fact. What the repo does
show for P2:

- PR #326, merge `8df3e047` (head `5ebcb01e`): `95867186` runner, `df425cbc` format,
  `5ebcb01e` review-round fixes.
- Delivered: `trading_core::session`, the `paper_session` binary (`fetch`/`run`), Reports
  surfaces `session_status`, `session_report`, `paper_lessons`.
- Test counts in the `95867186` commit message (trading_core 198 lib, Reports 16/16) are the
  author's claim, not re-run by this phase.

### W7 evaluation report — registered as missing

The component plan's W7 row requires "Evaluation report: what the component can and cannot
honestly do". None exists in the repo, its history or the programme folder.

- **W7-REPORT-MISSING** — holder: owner (Ove). Next step: rule whether to write it or drop it.
  Recommended default: write it together with the P4 evaluation (229.3), so it rests on a real run.

W7 hardening itself did merge: `2a222624` (#275), `c6e7ca9e` (#276), `ab1cd935` (#277),
`f3e2d90d` (#280).

### Other gaps found

- The paper-run charter (`CHARTER.md`, including §7.1) and `P2-BUILD-BRIEF.md` live in a Muse
  programme folder that is not in this repo and was not found on this host.
- `WZ-CLOSEOUT`, cited by the paper-run plan (§2), was not found for this programme. The
  programme's `cosmo-trading-component.state.json` on this host still says W7 running and
  WZ pending (updated 2026-12-25).
- `docs/trading/CHARTER-AND-SAFETY-SPEC.md`, cited by the component plan, was removed by the
  docs reset `d2747e4d` (#329); it remains in git history.

## 229.2 / 229.3 P3 and P4 — owner-gated, not run

Gate: the paper-run plan holds P3 until the owner's run-start ruling after P2 merges
(CHARTER §7.1). P2 has merged; no ruling is recorded in the repo. P4 is queued behind P3.

- **Holder:** owner (Ove).
- **Recommended default:** hold P3 until the ruling is given with the charter in hand, and
  decide the lesson-key question below in the same ruling.

## TRD-01 paper_only

The live gate policy defaults to `paper_only` (`trading_core/src/host.rs`,
`LiveGatePolicy::default`), from the owner's ruling of 2026-12-25 06:59 AEDT (W5 receipt).
This phase adds no funds, keys or live path.

## 229.4 Remaining owner acts

| Item | What | Holder | Recommended default |
| --- | --- | --- | --- |
| W6-R1 | Public Ethereum-testnet settlement and AltDA for the SOON lane (build plan §8-S3; W6 receipt). Today: private local Anvil, no AltDA, no batcher/proposer. | owner (Ove) | Leave deferred; the paper run does not need it. |
| LessonKeyring key | Provision a real secret on the host (W5 carry (a); seam `trading_core::host::provision_keyring`). | owner (Ove), host act | Provision before any P3 run whose lessons must count. |

Note on the key: `paper_session` hard-codes `LessonKeyring::dev_default()`
(`src/bin/paper_session.rs`), a publicly known key, and `capture_attested` and `live_gate`
refuse under it. Placing a secret on the host therefore does not change what the P3 runner
signs with; using a real key there needs a code change, which TRD-03 excludes from this phase.
A run with the runner as it stands reports `is_dev_default: true`.

W6-R2 (Solana-devnet anchor) is closed (W6 receipt).
