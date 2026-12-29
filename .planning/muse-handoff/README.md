# Muse handoff — Cosmo tool upgrades & 50 logic upgrades (2026-12-29)

This folder is the handoff package committed at the stop of Muse's Cosmo
tool-upgrade and 50-logic-upgrades work, so the work can continue on Duet
from the record rather than from chat memory.

**Owner ruling (Ove, 2026-12-29 22:52 AEDT), verbatim:**

> "stop our tool upgrades and 50 upgrades for Cosmo. I am continuing the work on Duet"

**Owner's packaging instruction (2026-12-29), verbatim:**

> "Before you stop: commit into swcstudiospace/Cosmo under .planning/muse-handoff/ your 50 logic upgrades register, the tool re-port wave list and records, and the storefront and LSP design docs. Merge that by PR on green CI, push any unpushed work on your open branches, then stop all Cosmo work and tell me you've stopped."

All build seats for these programmes were closed by the main seat at the
ruling. No Cosmo work continues after this commit. Scratch clones and their
working trees are preserved exactly as the seats left them (see per-folder
state below) — nothing half-finished was committed by the handoff seat.

Realm pre-flight for this change: fresh PASS, receipt
`Cosmo-binding-receipt-2026-12-29-handoff.json` (muse-ssh attach evidenced).

## Contents

### `50-logic-upgrades/` — Cosmo 50 Logic Upgrades programme

- `REGISTER.md` — the upgrade register: **39 evidenced units (L-01…L-39)
  against 50 commissioned; the 11-unit shortfall is stated in the register
  itself and was never padded.**
- `UPLIFT-RECORD.md`, `state.json`, `planning-ROADMAP.md`,
  `planning-STATE.md` — programme record and state at stop.
- `w1/W1-RECORD.md` — W1 census & register (landed).
- `w2/W2-RECORD.md`, `w2/w2-landing-pack-MANIFEST.md`,
  `w2/w2-canonical-sweep-RESULTS.md` — W2 landing record (L-02 landed with
  remainder; L-03 via PR **#346**, merged at genuine 5/5).
- `w3/W3-RECORD.md` — W3 host specialisation builds (L-04…L-07) landed via
  PR **#351**, merge `101bb8bd`.
- **W4 (Superpositions truth-alignment, L-08…L-13) — STOPPED MID-BUILD.**
  No W4 record file exists in the programme folder; the W4 state is the
  branch and clone below. Branch `feat/50-upgrades-w4-superpositions`,
  5 commits, all pushed (head `263d0466`); **PR #353 OPEN**. Clone:
  `/data/administrator/scratch/50-upgrades-w4/Cosmo`. Left uncommitted in
  that clone's working tree (4 unstaged modified files, preserved as-is):
  `cosmo_host/lib/cosmo_host/agent/tools/superpose.ex`,
  `cosmo_host/lib/cosmo_host/agent/tools/superpose/archive.ex`,
  `cosmo_host/test/agent/superpose_archive_test.exs`,
  `cosmo_host/test/agent/superpose_test.exs`.

### `tool-re-port/` — Cosmo tool re-port programme

- `planning-ROADMAP.md` — **the wave list** (Waves 0–8+; checkboxes lag the
  records — the per-wave records below govern).
- `scoping/` — the scoping set (INVENTORY, SCOPE, TRIAGE, PROMPT).
- `census/` — the four source censuses (OMP, EVOT, HERMES, PRIME).
- `wave0/` — W0 verification & vessel foundation records (5 files).
- `wave1/W1-RECORD.md` — W1 ELIXIR desk core, 18 tools, landed via PR
  **#332** (roster 17 → 35).
- `wave2/W2-RECORD.md` — W2 ELIXIR session/state writes, 9 tools, landed
  via PR **#337** (roster 35 → 44).
- `wave3/W3-RECORD.md` — W3 NIF bounded compute, 9 tools, landed via PR
  **#349**, merge `1c31760d` (roster 44 → 53).
- `phases-W0/W1/W2-RECORD.md`, `planning-STATE.md`, `RULING.md`,
  `COMMISSION-2026-12-29-0843.md`, `RELEASE-FLIP-2-RECORD.md`,
  `UPLIFT-PROMPT-0843.txt` — phase records, rulings and the release-flip
  record. Roster state at stop: **53 tools on main** from this programme's
  waves (68 on main in total after Books W3); 35 live in production at the
  last release flip (`07fc8465`).

### `storefront/` — Storefront toolset programme

- `DESIGN.md` — the design of record (W2 landed; §11 build set, 12 units,
  paper mode). `RESEARCH.md` + `research/` — W1 research.
  `PLAN.md`, `PRD.txt`, `BUILD-RECORD.md`, `state.json`,
  `planning-ROADMAP.md`, `planning-STATE.md`.
- **W3 build — STOPPED MID-FLIGHT.** Branch `feat/storefront-w3-toolset`,
  6 commits, all pushed (head `d4ed961f`); **PR #354 OPEN**. Clone:
  `/data/administrator/scratch/storefront-w3/cosmo`. Left uncommitted in
  that clone's working tree (11 unstaged modified files, preserved as-is):
  `cosmo_host/lib/cosmo_host/storefront/{compliance,listing,margin,tags}.ex`,
  `cosmo_host/native/storefront_compliance/src/lib.rs`,
  `cosmo_host/native/storefront_margin/src/{engine,tests}.rs`,
  `cosmo_host/native/storefront_match/src/lib.rs`,
  `cosmo_host/native/storefront_tags/src/lib.rs`,
  `cosmo_host/native/storefront_upsell/src/lib.rs`,
  `cosmo_host/test/storefront/storefront_test.exs`.

### `lsp/` — Cosmo LSP build programme

- `scoping-SCOPE.md` — the scoping/design of record; `B0-RECORD.md` — the
  B0 spike record; `B1-PREP.md` — B1 preparation/design; `B1-RECORD.md`,
  `CLEAN-BRIEF-B1.md`, `COMMISSION.md`, `lsp-registry.json` (the
  omp-polyglot server registry the broker implements),
  `planning-ROADMAP.md`, `planning-STATE.md`, `scoping-planning-STATE.md`.
- **B1 build — STOPPED MID-FLIGHT.** Branch `feat/cosmo-lsp-b1-broker`,
  4 commits, all pushed (head `512c1421`); **PR #355 OPEN** (in the review
  continuum at the stop). Clone: `/data/administrator/scratch/cosmo-lsp-b1/Cosmo`.
  **That clone is mid-merge** ("all conflicts fixed but you are still
  merging" — a merge of origin/main into the branch was in progress when
  the seat closed): 25 staged + 4 unstaged entries, preserved exactly
  as-is. Whoever resumes should first inspect `git status` in that clone
  and either complete or abort that merge deliberately.

## Branch / push state at stop (verified 2026-12-29, after fetch)

- All three programme branches above: **0 unpushed commits** — every
  committed unit of work is on origin. Uncommitted working-tree changes
  were left in place and are itemised per folder above; the handoff seat
  committed none of them.
- Canonical checkout (`/home/administrator/src/repos/Cosmo`) local-only
  branches with no remote counterpart (not programme branches of this
  handoff; reported, not pushed): `fix/host-test-revived-session-jobs`
  (+2 vs main), `fix/pr319-1` (+2), `fix/pr320-1` (+2), `fix/pr321-1`
  (+4), `fix/revived-session-watch` (+1).
