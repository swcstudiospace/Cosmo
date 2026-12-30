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

## W2 design (items 2 + 6-host; EC-2, EC-3, EC-10)

Primary recommendations only; no alternative was named for these items
beyond the primaries, and none was needed. No new phase or event: the
machine stays 1.2.0 across all three twins, and the mechanics live in
the host layers around it, where W1 put the lease prechecks.

- `CosmoHost.Continuum.Attempts` — attempt budget with failure
  fingerprinting (EC-2). Every failed attempt of a step against a node
  is a ledger receipt (`Ledger.record_attempt/5`, tool
  `continuum.attempts`): (node, step, fingerprint, attempt n); the id
  carries the (node, fingerprint) digest plus a unique suffix per
  call, so concurrent recorders can never collapse into one row and
  the count is exact (round-2 review fix, F-4). The fingerprint is SHA-256 over
  `step <> <<0>> <> normalised error`, 16 hex chars — byte-identical
  to the W4 Muse-side core's construction, so one failure names one
  fingerprint in every layer. Identical fingerprint at budget
  (default 25; config `:continuum_attempt_budget`) forces a HOLD
  through the Driver with the fingerprint in the recorded reason
  (STOP is the verb from `proposed`). `Attempts.run/4` is the
  step-executor surface; the Driver additionally records an attempt
  for every transition step that fails at the mirror. Return from a
  budget hold is only via REPROPOSE with a changed approach: the
  Driver refuses RESUME on a budget-held node, and the counters are
  never cleared — an identical fingerprint after REPROPOSE re-holds
  on its next failure.
- Sticky held (EC-10), host side. `held` and `landed` are terminal
  against every writer: `Ledger.terminal_write_check/2` guards
  `Ledger.upsert_snapshot/3` — the one chokepoint every snapshot
  write passes through. Over a terminal snapshot only the identical
  resave, or (held only) a strict extension of the stored history
  whose appended records stand in the ledger as transition rows —
  the node's own recorded RESUME/REPROPOSE (a locally fabricated
  extension is refused; round-2 review fix, F-3/F-6) — is accepted;
  any other write is refused `{:terminal_snapshot_write_refused, node, state}`,
  the conformance failure a mutating writer fails by. The attempt
  recorder skips terminal nodes without incrementing.
- Single-writer convergence (EC-3). The host (through the Driver)
  is the only writer of record — the snapshot guard above is its
  enforcement at the ledger boundary; projections converge within
  one reconcile cycle and the Reconciler already reports divergence
  as a held graph rather than picking a winner (unchanged).
- Closure invariant (EC-3). `CosmoHost.Continuum.Closure` is a third
  Sweeper leg beside lease + reaper: a parent whose children are all
  landed LANDs on a seeded closure receipt naming every child and
  its evidence ref (a LAND refusal falls back to HOLD with the
  refusal in the reason), or — from `proposed`/`orphaned`, which
  cannot LAND — is held with the closure reason. `Lease.children/2`
  is the all-children read (landed included, fail-closed).
- LAND evidence enforcement (item 6). Already two layers (machine:
  non-empty ref; Driver: ref must resolve). W2 closes the bypass:
  `Node.send_event/2` — the unmirrored path that never reaches the
  Driver — applies the same ledger resolution to a LAND itself.
  Missing and unresolvable refs are refused on every path, node
  unchanged.

## W2 proof (required, exercised end-to-end)

Against a booted host from this clone: a step is driven to identical
failure past its budget — the node HOLDs with the fingerprint
recorded, a further drain/reconcile attempt does not increment it,
RESUME is refused and REPROPOSE exercised as the only way back; a
LAND with no evidence reference and one with an unresolvable
reference are both refused with the node unchanged; a foreign writer
attempting to mutate a held node's snapshot fails the conformance
check; a parent whose children all land is closed by the closure
sweep on their evidence. Receipts are filed in the wave record on
the VM programme folder.

Round-2 addendum (PR #423 review, round 1: 3/5, 8 findings — five
real, fixed in the fix-up commit; F-2 dispositioned not-real on the
PR with the code path cited; F-5 fixed by construction):

- F-1/F-8 (blocker/minor, recursion): the forced budget close is
  now driven with `attempts: false`, so a mirror failure of the
  close itself is returned, never re-recorded — the recursion is
  impossible by construction, pinned by a unit test.
- F-3/F-6 (major/minor, guard strength): `terminal_write_check`
  now verifies a held extension's appended records against the
  ledger's transition rows, seq by seq — a locally fabricated
  extension is refused; unit-tested both ways, and the live proof
  now refuses the unrecorded continuation and accepts the driven
  one (proof4: 25/25 checks PASS, graph `w2proof1798585537`).
- F-4 (major, counter race): attempt receipt ids carry a unique
  suffix per record call — concurrent recorders cannot collapse
  into one row; the count is the exact row count.
- F-5 (minor, sweep cost): the closure leg reads children through
  `Lease.children_map/2` — one pass over the prefix's snapshots per
  sweep instead of a per-parent graph scan.
- F-7 (minor, unmirrored RESUME): `Node.send_event` refuses a
  RESUME on a budget-held node identically to the Driver.

Round-3 addendum (PR #423 review, round 2: 3/5; F-1/F-3/F-4/F-5
re-listed verbatim from round 1 — the known review-ledger
carry-over defect; per-finding dispositions on the PR are the
accurate record. New findings F-9…F-20 triaged: seven fixed here,
the rest dispositioned in writing on the PR):

- F-9: the Driver logs the attempt record's outcome — a budget
  exhaustion, and above all a forced HOLD that did not land, is
  never silent.
- F-11/F-18: the held-extension check also requires the appended
  records to be exits the machine allows from held (RESUME /
  REPROPOSE) and the incoming state to be where the last appended
  record lands — record agreement alone no longer suffices.
- F-12: `Attempts.run/4` returns the hold result with the
  exhaustion tuple, matching `record/4`.
- F-14/F-15/F-16: integration pins — the no-recursion property is
  exercised through the real Driver with a persistently failing
  mirror; the `send_event` LAND evidence guard has a committed
  ledger-backed test; the closure production read path
  (`Lease.children_map/2`) has committed ledger-backed tests.
- F-19: closure verifies every landed child's evidence ref
  resolves before seeding the closure receipt that names it; an
  unresolvable child ref is a loud error outcome, never a close.
- Live proof re-run on the round-3 code: proof6, 25/25 checks
  PASS, graph `w2proof1798586875`.

Round-4 addendum (PR #423 review, round 3: 3/5; the outstanding
list again carries every earlier finding verbatim — the ledger
carry-over defect; dispositions on the PR are the record. New
findings F-21…F-27 triaged: four fixed here, F-21 dispositioned
not-real with the Driver's normalisation cited, F-25/F-27
dispositioned as recorded bounds):

- F-22/F-26: the held-extension check is now a replay — the
  appended records' events, rebuilt from their ledger rows, are
  re-run through the machine from the stored snapshot, and the
  result must equal the incoming snapshot exactly. No state,
  context or history field can ride a genuine record rewritten.
- F-23: a stored snapshot whose state is not a known phase fails
  the guard closed (`:terminal_snapshot_unreadable`), not open.
- F-24: `Attempts.run/4` returns the step's own error when the
  node turned terminal mid-step; the uncounted attempt is logged.
- Live proof re-run on the round-4 code: proof7, 25/25 checks
  PASS, graph `w2proof1798587776` — the driven RESUME passes the
  replay guard against the real ledger.

Round-5 addendum (PR #423 review, round 4: 3/5; new findings
F-28…F-32 — F-31 fixed here, the rest dispositioned on the PR;
F-28 is F-21 re-raised under a new number):

- F-31: closure's child-evidence verification now also requires
  the ref to be the child's own recorded landing — a LAND row in
  the child's transition history, to `landed`, carrying this ref —
  so a snapshot cannot borrow another node's receipt. (The fix
  caught a latent key bug in the round-4 replay: transition rows
  carry `evidence_ref`, not `evidence` — corrected in both the
  replay and this check.)
- Live proof re-run on the round-5 code: proof8, 25/25 checks
  PASS, graph `w2proof1798588787`.

## W3 design (items 3 + 5; EC-7, EC-4)

The primary recommendation is implemented; the named alternative
(held + a mandatory `wake_condition` field instead of a dormant
phase) was **not** taken and did not need an owner ruling — the
phase was buildable, following the W1 `orphaned` precedent exactly:
a machine change in lockstep across all three twins, proven by the
shared conformance vectors.

- Machine 1.2.0 → **1.3.0** (Elixir `CosmoHost.Continuum.Machine`,
  Rust kernel `phase.rs`, Rattle kernel `phase/src/lib.rt` +
  `kernel_port/src/main.rt`; `kernel/conformance/phase.jsonl` gains
  three dormancy vectors). New phase `dormant`; new events `DORMANT`,
  `WAKE`, `CHECKIN` (18 events, 7 states); new origin `dormant`.
  `DORMANT` enters from `proposed`/`active` only, and the machine
  refuses it without a named **wake condition** and a usable
  **check-in cadence** (payload guard, the LAND-evidence pattern).
  The record carries `wakeCondition`, `checkinSeconds` (default
  86 400 s = 24 h, clamped 1 s..30 days like the lease SLA),
  `checkinMonitor`, `dormantSince`, `lastCheckinAt`, `nextCheckinAt`
  and `dormantOrigin` — the phase the node slept from, carried as
  its own field because a node has two origins to remember (a hold's
  origin and a dormancy's origin; `RESUME` is judged on the first,
  `WAKE` on the second). `CHECKIN` renews the cadence window and
  carries the dormancy origin through untouched; `WAKE` returns to
  `dormantOrigin` (active re-issues the lease to the recorded
  holder; proposed simply waits); a lapsed cadence orphans by the
  same `EXPIRE` as a lapsed lease. `HOLD`/`BLOCK`/`STOP` from
  dormant hold with origin `dormant`; `RESUME` from such a hold
  returns to dormancy with the claim intact. Payload notes round-trip
  through `Node.row_event/1` replay (DORMANT/CHECKIN/GATE payload
  keys), as lease payloads did in 1.2.0.
- `CosmoHost.Continuum.Dormancy` — the surface: `enter/3`,
  `checkin/2`, `wake/3`, `expire/2`, pure reads (`status/2`,
  `due?/2`, …) and the Sweeper's dormancy leg (`sweep/1`): a
  dormant node whose cadence lapsed is expired to `orphaned`,
  loudly, per node. WAKE is driven by whatever judged the wake
  condition fired (a hook, a cron, an executor watching a receipt)
  — conditions are external facts; the host owns the recording.
  Entering dormancy suspends the active lease (the holder is not
  working); `Lease.claim/3` on a dormant node is refused as
  `{:dormant, status}` — armed nodes are not claimable. The Reaper
  never closes a dormant record (its silence is explained by its
  cadence; the dormancy leg owns it, and the TTL runs from the
  orphaning), and Closure skips a dormant parent (closure is judged
  when it wakes).
- Gates that can die (EC-4). A `GATE` record is now the whole gate:
  `gateQuestion`, `gateOwner` (default: the node's owner),
  `gateExpiresAt`, `gateSubject` — recorded when named, cleared
  when not, riding the GATE row's note as JSON when present (the
  bare-question note otherwise, unchanged for pre-1.3.0 gates).
  `CosmoHost.Continuum.Gates` is the Sweeper's gate leg: a gate
  whose subject has **landed**, or whose subject's graph stands in
  the ledger's retirement journal, is STOP-held with reason
  **"gate subject gone"** (naming subject and fate) for the owner's
  disposition; an unreadable subject is never judged gone. A gate
  past its declared expiry **re-surfaces exactly once**: a ledger
  receipt under the deterministic id `gate-resurface-<digest>`
  (SHA-256 over gate node + GATE seq, tool
  `continuum.gate_resurface`) whose detail carries question, owner,
  expiry and subject; the receipt's existence is the
  already-surfaced mark, and a re-asked gate is a new GATE record
  with a new id. Expiry escalates; it never answers.
- Rendering (the display half of both items). `CosmoHost.Console`
  states list gains `dormant`; the console badge + detail lines
  render `dormant` with its wake condition / monitor / next
  check-in (and `gated` now also shows expiry and subject); badge
  CSS gains `dormant` (and the previously unstyled `orphaned`);
  `Harness` node views carry the gate and dormancy fields. No host
  surface projects `gated` or `dormant` into a running count: the
  board (`Ledger.held_gated/1`) carries gated rows as gated, and
  per-state counts key on the state itself.

## W3 proof (required, exercised end-to-end)

Against a booted host from this clone: a node enters dormant with
a wake condition + cadence and reads `dormant` on the snapshot,
the lease status surface and the console state counts — never
running, never stopped; the wake condition firing (a seeded ledger
receipt the proof's monitor watches for) returns it to active via
WAKE. A gate is created with a subject; the subject lands, and the
gate leg holds the gate with reason "gate subject gone"; a second
gate past its declared expiry re-surfaces as a receipt on the
first sweep and seeds nothing on the second (exactly once).
Receipts are filed in the wave record on the VM programme folder.

## W3 review round 1 (PR #431, score as achieved 3/5)

Six findings, dispositioned on the PR; the fixes landed in the
fix-up commit: F-1 — CHECKIN/REPARENT out of dormancy are now
judged on the dormancy origin in `Machine.send`, matching the
twins' carry-through (WAKE already was); F-2 — `Gates.subject_fate`
judges graph retirement before the subject snapshot (a retired
graph's subject can still carry a standing snapshot), with a
regression test; F-3 — the re-surface leg fails loudly
(`:gate_history_missing`) instead of seeding under a nil id when a
machine's history carries no GATE record, plus a round-trip test
pinning that persisted snapshots preserve the re-surface id; F-4 —
the gate-killing STOP's `reparentTo ""` justified in place (the
Driver's close rule requires the key over live children); F-5 —
`Dormancy.expire/2`'s two-clock shape documented (the Driver's
verdict stands; same shape as `Lease.expire/2`); F-6 — not
applicable at head: the Rattle kernel port parses no incoming
state/origin (it is stateful, driven by RESET + the event stream);
the dormant arms it needed — event parsing and reply
serialisation — are present, and the Bazel leg passes.
## W5 design (items 7 + 8; EC-5, EC-6)

Queue-as-nodes + baseline-relative gating live in the Texas concurrency
governor (`~/workspace/programmes/claude-connection-optimisation-2026-12-29/governor/texas-build-gate.sh`,
VM-side tooling), not in this repo — deliberately. The governor gates
access to the host; a gate that had to write to the host continuum
before it could decide would be circular (a down or busy host would
leave the gate itself undecidable), and the governor's state must
survive host restarts. So waits and the gate are **node-shaped records
in the governor's own state**, carrying the same fields and lifecycle
as host nodes (phase, named holder, lease, history, terminal
transitions) — the architecture supports the shape exactly; only the
store differs, for the circularity reason above.

- A governor wait is a node (`state/waits/<lane>.json`, field `node`):
  `id governor-wait/<lane>`, `kind governor-wait`, phase `active`,
  a named holder, a **dedupe key `(programme, wave)`**, and a **lease**
  (default SLA 86 400 s = 24 h — longer than a host node's 2 h because
  a governor waiter's whole job is one long blocking acquire; the
  waiting seat renews by `heartbeat`, which now works for waits as
  well as slots, and every acquire poll heartbeats). Legacy wait
  records are migrated to the node shape in place.
- **Terminal check** (`sweep`, also run inside every held acquire): a
  wait expires immediately when (1) its wave or programme is terminal
  in the operator terminal-evidence registry
  (`state/terminal-evidence.json` — recorded stop/land rulings with
  evidence refs), or (2) its programme's own state file leads with a
  terminal status, or its wave's recorded status there is terminal, or
  (3) its lease lapses with no heartbeat (the waiter is gone), or
  (4) another live wait already holds its dedupe key (the earliest
  wait is kept). Terminal means the status **leads** with the terminal
  word — "running — Wave 4 LANDED" is not terminal. Expiry is a
  transition, never a delete: the record moves to
  `state/waits-expired/` with phase `held`, the reason and the evidence
  ref in its history, and an event in `state/events.jsonl`.
- **Baseline-relative gating (EC-6).** The load window's threshold is
  no longer an absolute constant: `measure-baseline` measures the
  Texas always-on service baseline (the census §6.2 SERVICE classes)
  as instantaneous CPU cores (per-process `/proc` utime delta over
  ~30 s) plus mean runnable/D-state service threads across the sample
  — that sum is `baseline_load1`, written to `state/baseline.json`.
  The effective threshold is `baseline + HEADROOM_LOAD1` (48), falling
  back to the legacy `LOAD1_LT` when no fresh baseline exists. Every
  snapshot (`check`, `status`, `state/status.json`, `QUEUE.md`)
  publishes **(baseline, current load, headroom, time-since-window-open)**.
  The gate itself is a node (`state/gate-node.json`, `id
  texas-build-gate`): its phase follows the window (`active` = open,
  `held` = closed), transitions are recorded in its history and in
  `events.jsonl`.
- **Calibration only.** The owner's 2026-12-30 ruling stands:
  `governor.conf` MODE remains `advisory`; W5 does not re-enable
  enforcement. The calibration exists so any future enforcement is
  sound. Measured baseline at W5 landing: **31.76 load units**
  (gate-measured 2026-12-30T00:39:47Z; a standalone measurement minutes
  earlier read 36.28 — the estimator's variance is recorded, not
  hidden), effective threshold **79.76** at HEADROOM 48, against a
  current load1 of ~245–255 (headroom ≈ −175: the window is closed on
  real lane demand, not on a miscalibrated constant).

## W5 proof (required, exercised end-to-end)

- The census's named phantom waits (FINDINGS §6.1) were pruned through
  the new terminal check, not by hand: queue 8 → 2 live waits, 6
  expired with reasons + evidence refs in `state/waits-expired/`
  (50-upgrades W4 stopped; Storefront W3 programme complete; tool
  re-port W6 landed; tool re-port W1-P waiter-gone — verified from its
  own lane record, the work unit itself untouched; EF1 programme
  complete; EF2 W2 programme complete — the pair's second lane file
  was already gone, verified). The two remaining waits belong to
  programmes whose state files lead with `running`.
- Stop-a-programme proof (sandbox state dir, enforce conf): a wait
  for a live programme was held; the programme's state file was
  flipped to `stopped`; `sweep` expired the wait and the live queue
  length fell to match live demand (0). Duplicate-wait, wait-heartbeat
  and lease-expiry legs were exercised in the same sandbox, plus a
  regression case: a programme whose status reads "running — Wave 4
  LANDED" keeps its wait.
- Gate snapshot proof: live `check` publishes baseline 31.76, current
  load1, headroom and time-since-window-open from the measured
  baseline; `QUEUE.md` carries the gate node's open/held line.
- One defect the proof caught in the wave's own code: the first live
  sweep's terminal matcher used a substring test and expired two live
  waits whose status strings contain "landed" mid-sentence. Fixed to
  a leading-word match, both waits restored verbatim from the
  pre-deploy backup, the correction logged in `events.jsonl`, and the
  regression case above added. Full receipts: `W5-RECORD.md` in the
  VM programme folder.
