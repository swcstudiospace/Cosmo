# Cosmo Trading — Bounded Live Paper-Run Phase — Phase Plan (repo record)

**Programme:** Cosmo Trading — Bounded Live Paper-Run Phase
(`cosmo-trading-paper-run-2026-12-29` on the Muse side; Space task 136)
**Commission:** WZ decision gate of the Cosmo Trading Component —
Option B (extend), owner ruling 2026-12-29 03:25 AEDT, HITL card
`widget-35a93e4d1d26`.
**Charter of record:** the programme folder's `CHARTER.md` (window,
book, metrics and pass bar are DEFAULTS there, not rulings) and
`P2-BUILD-BRIEF.md`. This repo record is the pointer the estate's
`.planning` convention requires; the charter binds from there.

## Purpose

The Trading Component (W0–W7) never ran a live paper run: no
session runner existed, and the `paper_only` gate's lesson set was
empty (WZ-CLOSEOUT §2). This phase builds the runner (P2), runs one
bounded live paper phase behind the owner's run-start ruling (P3,
GATE-HELD), and evaluates the governed loop against a pass bar that
is explicitly not a PnL bar (P4).

## Hard lines

`paper_only` binds (no real funds, no live trading, no wallet keys);
no PumpDesk; no token / public mainnet (witness stays on the W6
lanes); no TypeScript/Python in the host proper; no paid data.

## Waves

| Wave | Content | State |
| --- | --- | --- |
| P1 | Charter & protocol; P2 build brief | Landed 2026-12-29 |
| P2 | Paper-session runner build (this phase's code) | PR — see P2-RECEIPT.md |
| P3 | Bounded live paper run | **GATE-HELD** — owner run-start ruling required after P2 merges (CHARTER §7.1) |
| P4 | Evaluation & lessons close-out | Queued behind P3 |

## P2 build summary

- `trading_core::session` — session lifecycle over the governed
  engine: feed assembly with recorded per-feed status (DIA source
  of record, CoinMarketCap cross-check with 429 backoff, SQD
  warm-up, Pyth treated as absent — 401 keyless, recorded, never
  fabricated), config snapshot hashed at open, production lesson
  capture with `EvidenceOrigin::PaperRun` into a `LessonLedger`,
  witness root over the session artefacts (W6 machinery), close-out
  report with the CHARTER §6 metrics.
- `paper_session` binary — `fetch` (live payloads + fetch report,
  build_sample pattern) and `run` (session over recorded payloads).
- Read-only Reports surfaces: `session_status`, `session_report`,
  `paper_lessons` (+ SKILL.json pack entries; manifest 144 → 147).
- LessonKeyring stays on the labelled dev default; the posture
  (fingerprint + `is_dev_default`) is surfaced in every session
  report. Provisioning a real key is an owner act.
