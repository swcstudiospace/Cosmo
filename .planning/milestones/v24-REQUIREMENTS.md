# v24 Wanda base — requirements

Port Wanda's stronger base into Cosmo: verified policy core, durable crash-only sessions, edit safety, context compaction, a Rust guest executor and per-session microVM guests.

## Owner decisions

- Scope: kernel resync, approvals, durable journal and recovery, edit safety, Rust guest executor, Nomad/Kata guests (owner card, 2026-12-28).
- Source: swcstudiospace/forge-bot main @ c5cae65, plus phase-12 context/compaction from commit fdaaa8c (uncommitted worktree edits are not used).
- Durable journal is the default for new sessions once phase 216 acceptance passes; Databend keeps receiving receipts.
- Ship: fix to 5/5; after 3 unscored review tries merge green PRs with admin override, recording 'no score'; release the Cosmo host and roll back on a failed health check.
- Tracker: PRDs live here; sync to Plane project COSMO when ~/.config/plane/api.env provides PLANE_API_KEY.

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- Do not port Wanda's ICP mainnet, attestation or nexus-host code.
- Ported files carry an 'Origin: wanda' header. Gates are never weakened.

## Requirements

| ID | Phase | Requirement |
| --- | --- | --- |
| WND-01 | 212 | The core decides Allow/Ask/Deny from tool class, host declaration and mode (policy.rt); plan mode runs only reads; an external action is never allowed outright. |
| WND-02 | 212 | Every Wanda conformance transcript passes on the Rattle ports and the Rust twin. |
| WND-03 | 213 | CRC-32 framed, fsynced append-only log; a torn tail is truncated, damage elsewhere raises. |
| WND-04 | 213 | One writer per journal: an epoch lease whose holder is pid + process start time + boot id. |
| WND-05 | 214 | exec, kill, read, write with expect_hash compare-and-swap, stat, list, search and jobs behave as in Wanda docs/EXECUTOR.md; paths cannot escape the work tree. |
| WND-06 | 215 | Operator rules file read with a 2 s timeout; deny all when it cannot be read. |
| WND-07 | 215 | Pending approvals are listed and decided through a LiveView page and a JSON API behind operator auth, and survive a restart. |
| WND-08 | 216 | Boot recovery resumes sessions with work pending in the last 24 h, one at a time. |
| WND-09 | 216 | Backoff 250 ms to 30 s, give up after 5 failures, give-up is durable and revivable. Journal.File is the default for new sessions. |
| WND-10 | 217 | Shown lines are derived from the journal and survive a session restart. |
| WND-11 | 217 | The turn core runs as an OS process over a port (packet:4, empty environment, 1 MiB frames), with the NIF as configured fallback. |
| WND-12 | 218 | history_search over the journal. |
| WND-13 | 218 | Compaction keeps each call with its result and the prefix stable. |
| WND-14 | 219 | One guest per session, no network, read-only root, capabilities dropped; opt-in by configuration, the bwrap jail stays the default. |

## Waves

```mermaid
graph LR
  A212[212 core resync] --> B215[215 approvals]
  A213[213 journal] --> B216[216 recovery]
  B216 --> C217[217 edit safety]
  A212 --> C217
  B216 --> C218[218 compaction]
  A214[214 executor] --> D219[219 guests]
```
