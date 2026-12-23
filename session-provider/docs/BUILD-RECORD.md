# Build record — Dual-Harness W6 bridge + W7 adapter, Muse side

Built 2026-12-21 under Ove's 02:11 AEDT re-sequencing order ("Start now —
build the Omega Prime side (bridge service + provider adapter)"), in
parallel with Omp's KanbanOS-side W3–W5 builds. Authority and the
re-sequencing are recorded in the programme's `.planning/STATE.md`.

## What was built

`~/workspace/harness/kanbanos-bridge/` — a single-file stdlib-only Python
service (`bridge.py`, port 18743) that is both halves:

- **W6 bridge (Muse-side half):** contract §5 async envelope dispatch
  (store-and-forward), event + tool-call streaming (cursor reads and a
  WebSocket push channel), steering relay (`steering.intent` events),
  HITL relay (raise → parked → answer → resume), state sync with version
  counters, and conflict items for divergence — recorded, never
  auto-merged (OWNERSHIP L2 rule 5). Bridge records are written by the
  bridge alone into its own Databend database `kanbanos_bridge`
  (dispatches / receipts / events / hitl / conflicts) and the JetStream
  stream `KANBANOS_BRIDGE` on the local plane.
- **W7 adapter (Muse-side half):** Muse as a session provider —
  `GET /provider` serves the descriptor (kind `session`, async
  store-and-forward, roster ember default / wonder escalation-only with a
  mandatory reason / haiku + spark budget, bounds 3 in flight + 10/hour,
  kill switch `run/DISPATCH.PAUSED`). `provider-manifest.json` validates
  against the programme's `plugin-manifest.schema.json` (C-01).
- Tools: `tools/host.py` (KanbanOS-side stand-in / operator CLI),
  `tools/seat.py` (pickup seat CLI), `tools/bridge_client.py` (shared
  client; tokens read from files, never passed on a command line).
- Supervision: `harness-kanbanos-bridge.service` (enabled) +
  `install-and-start.sh` (idempotent restore; see RESTORE.md).

## Faults found and fixed in-run

1. First boot: Databend leg down — the query API needs the Basic auth
   header for the local root account (the BendSQL DSN's `root:` form).
   Fixed in `bridge.py`.
2. `stage` is a reserved keyword in Databend — DDL column renamed
   `stage_name` (and `class` → `event_class` pre-emptively).
3. The VM's tailnet IP is not a bindable local interface in this runtime
   (EADDRNOTAVAIL) — the bridge now logs the failed bind and continues on
   the binds that work instead of crash-looping.

## Proof (receipts)

- `tests/selftest.py` Leg A: **19/19 PASS, exit 0** (health, dispatch,
  idempotency, claim discipline, live WebSocket streaming incl. a
  tool_call frame, completion + version counter, token-derived identity,
  in-flight bound, kill switch both ways for dispatch AND claim, conflict
  item, Databend receipts, JetStream log). Full detail:
  `tests/SELFTEST-REPORT.json`.
- Leg B: a real Muse seat subagent worked dispatch `dsp-408a0495b135`
  end-to-end via `seat.py` — claim, intent, a real tool call (sha256 of
  `dual-harness`, digest matching the coordinator's independent value),
  HITL raised (`hitl-de06b5c3f80c`), answered from the operator side with
  `relay-verified-42` (≠ the default, so the echo proves the relay),
  echo posted, COMPLETED at version 6.
- Restore: `install-and-start.sh` re-run exits 0; records survive restart.
- Conformance: `CONFORMANCE.md` (C-01..C-16 dispositioned with evidence).

## Honest residue

- **Tailscale Serve is not configured** — impossible from inside this
  runtime (restricted tailscale wrapper, no tailscaled, tailnet IP not
  bindable). The bridge is loopback-live and token-gated; RESTORE.md
  records the one-command Serve step for a full-CLI host and the
  loopback alternative. No Funnel, no public exposure. The end-to-end
  KanbanOS-client proof waits on the upgraded KanbanOS being built and
  installed on the Mac (Ove's note, 2026-12-21 02:09).
- **Space projection view: spec only** (programme folder,
  `space-projection-view-spec.md`) — its build queues under the serial
  Space build lock as Wave 6's remaining item.
- W7's KanbanOS-side halves (acceptance scenario incl. CoWork-originated
  dispatch, divergence drill against a real second writer) remain open
  until the client exists; the waves' Muse-side halves are what this
  record closes.
