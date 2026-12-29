# Phase Plan — Cosmo Continuum Edge-Case Fixes (EC-1…EC-10)

Programme record (VM): `~/workspace/programmes/cosmo-continuum-edge-case-fixes-2026-12-30/RECORD.md`
Census: `~/workspace/programmes/continuum-edge-cases-2026-12-30/FINDINGS.md`

## Verdict + ruling head (from the VM RECORD.md, verbatim substance)

- Commission: the owner's UPGRADE-PROMPT (census companion deliverable), pasted
  verbatim as a `gsd-poteto` commission 2026-12-30 03:19 AEDT.
- Uplift attempt 1: Ultrathink session `4589047c-090e-42ed-8d77-62a803523cb9`
  (complete protocol, 15 sequences, 38 answers) → server verdict
  **`invalid_plan`**. The commission stopped at that gate: no Core dispatch,
  no scaffold, no substitute plan.
- **OWNER RULING (2026-12-30 06:38 AEDT):** "Ok if we get invalid plans just
  proceed with our original prompts btw." — Applied here: **no new uplift
  attempt**; the programme proceeds with the ORIGINAL prompt as given.
  **Nothing prompt-derived is labelled an uplift** — the wave tree below is
  the owner's own text, not an Ultrathink product.

## Waves (the prompt's own structure)

- **W1** lease + `orphaned` + reaper/TTL in the host continuum (prompt items 1, 4).
- **W2** attempt budget + sticky held + LAND evidence enforcement (items 2, 6-host).
- **W3** `dormant` + gates-that-die (items 3, 5).
- **W4** Muse-side machinery: tracked store, Space sync, state files, reply outbox (items 1, 2, 4, 6 applied locally).
- **W5** queue-as-nodes + baseline-relative gating (items 7, 8). Calibration only — governor enforcement is NOT re-enabled.
- **W6** the proof suite, run end-to-end, plus a closing census re-run published against FINDINGS.md.

## W1 design (items 1 + 4; EC-1, EC-8, EC-9)

Primary recommendations only; the named alternative (lease mechanics without
the new phase, expiry → held "lease expired") was NOT taken — it requires the
owner's ruling and was not needed.

Phase machine 1.1.0 → **1.2.0** (Rust kernel twin
`cosmo_host/native/cosmo_kernel/src/phase.rs` + Elixir
`CosmoHost.Continuum.Machine`, conformance vectors in
`kernel/conformance/phase.jsonl` extended):

- New phase **`orphaned`**: the executor is gone; nobody chose to hold the
  node. Distinct from `held` on every surface that reads the snapshot state.
- New events:
  - `HEARTBEAT` — active → active; the named holder renews the lease.
  - `EXPIRE` — active → orphaned; fired when the lease lapses.
  - `ADOPT` — orphaned → active; a new holder takes the node, recorded, with
    a fresh lease.
  - `STOP` — any live phase (proposed / active / gated / orphaned) → held
    with reason, origin = the phase it came from. From orphaned this is the
    prompt's STOP; from the other live phases it is the reaper's close verb.
  - `TRANSFER` — active / gated → same phase; the only way a continuation
    takes a node: records old holder, new holder, reason, and re-issues the
    lease to the new holder.
  - `REPARENT` — any non-terminal phase → same phase; changes the node's
    recorded parent (the reparenting step the parent-close rule requires).
  - `HOLD` / `BLOCK` also accepted from orphaned (origin `orphaned`);
    `RESUME` from a hold whose origin is `orphaned` returns to `orphaned`.
- Lease context on ACTIVATE (and re-issued on ADOPT / TRANSFER / RESUME /
  GATE_APPROVE back into active): `holder` (event `holder`, default the
  node owner), `leaseSlaSeconds` (event `leaseSlaSeconds`, default 7200 =
  2 h, declared per node at ACTIVATE for long operations),
  `leaseIssuedAt`, `leaseExpiresAt`, `lastHeartbeatAt`. Lease payloads ride
  the transition row's `note` as JSON when they differ from the defaults, so
  ledger replay reconstructs them exactly (the LAND evidence pattern).
- `CosmoHost.Continuum.Lease` — the lease surface: `holder/1`, `expired?/2`,
  `heartbeat/3` (refused from a non-holder), `expire/2`, `adopt/3`,
  `transfer/4`, `claim/3` (a second live claim by a different holder is
  refused with the current holder named — never silent duplication),
  `live_children/2` + the parent-close guard.
- Parent-close rule, enforced in `CosmoHost.Continuum.Driver` on LAND: a
  node with live children (same graph, snapshot context `parent` naming it,
  phase not landed/held) cannot LAND unless the event carries `reparentTo`;
  with it, each live child is REPARENTed first, recorded, then the LAND
  proceeds.
- `CosmoHost.Continuum.Reaper` — agent/runtime records (EC-9): terminal TTL
  of 7 days without activity (`@ttl_seconds` 604_800, measured from the last
  history record's `at`); `close_record/3` closes a record cross-scope —
  no holder check, the reaper is the authority — via a STOP transition
  whose ledger row carries the authority and reason. A close is a
  transition, never a delete: the record and its history remain.
- `CosmoHost.Continuum.Sweeper` — supervised in the continuum tree;
  periodically (config `:continuum_sweep_ms`, default 60 s; no-op when the
  ledger plane is disabled) expires lapsed leases (EXPIRE) and reaps
  TTL-stale records (STOP by the reaper), so an executor that dies
  mid-flight orphans visibly without any human running a census.

## W1 proof (required, exercised end-to-end)

Against a booted host from this clone: a node's executor (a heartbeat
process) is killed mid-flight; at lease expiry the node transitions to
`orphaned` on the ledger + snapshot (no surface keeps calling it running);
ADOPT and TRANSFER are then exercised with receipts. Receipts are filed in
the wave record on the VM programme folder.
