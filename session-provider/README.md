# session-provider — the Muse session-provider adapter

The provider half of the kanbanos bridge, extracted from the
`bridge.py` monolith in **Wave 2** of the *Session Provider into the
Omega-Prime repo* programme, behind the 12 interfaces named by the
Wave 1 seam census (`.planning/phases/wave1-seam-census.md` in the
programme record).

**Provider-in-Reverse:** Cosmo / KanbanOS do not embed a model
provider. Muse *is* the provider — whole Muse sessions on the app
token pool, dispatched asynchronously, store-and-forward. A live
synchronous app-pool endpoint cannot exist; this component models the
async semantics honestly (dispatch → queued → claimed by a Muse seat
→ events stream back → optional HITL relay → completion receipt).

## Layout

```
src/muse_session_provider/
  config.py        env → constants (names/defaults byte-identical to bridge 1.4.1)
  runtime.py       Refusal, now_iso, log, log_event, ID_RE (I-10)
  ledger.py        Ledger protocol + PlaneLedgerAdapter (I-1)
  flow.py          FlowPublisher protocol + NatsFlowAdapter (I-2)
  events.py        emit_event (I-3) + dead_letter
  store.py         the single CACHE + STORE_LOCK, persist/load/sync (I-4)
  auth.py          token loading, principal_for (I-5)
  seat_contract.py boot-time seat-contract check (I-6)
  xml_hooks.py     structure_prompt, envelopes, validators (I-7) + schemas/
  hitl.py          HITL templates, sweeps, summary
  health.py        PLANE_STATE, plane_check
  provider.py      ProviderService — the dispatch-lifecycle routes (I-11/I-12)
contracts/         provider-manifest.json, SEAT-CONTRACT.md, CONFORMANCE.md,
                   assembled-logic/ (Q-1 pinned vendored COSMO.xml)
schemas/           prompt-1.0.xsd, event-1.0.xsd (package data)
tools/             launcher.py, generate_seat.py, seat.py, host_exec.py, host.py, bridge_client.py
tests/             the carried-over bridge suites (11 files + 2 report JSONs)
deploy/            unit template, install-and-start.sh, bridge.env.example
                   (key names only), RESTORE.md
docs/              BUILD-RECORD.md (historical, 2026-12-21)
```

## How the deployment consumes it

Path-based import from a dedicated checkout on the bridge VM
(census §6): the host launcher (`~/workspace/harness/kanbanos-bridge/
bridge.py`, a thin composition root since Wave 2) puts
`<checkout>/session-provider/src` on `sys.path`
(`KBRIDGE_PROVIDER_HOME` overrides the checkout location), imports
this package, builds the host legs (Plane/Nats clients, LinkManager,
FlowTracker) and binds them in via `muse_session_provider.bind_host()`
— the plane clients stay host-side behind the Ledger/Flow adapters
(Q-4), and link/flow status reaches the provider only through the
injected status providers (R-3). The launcher logs the package path
and the checkout SHA at boot, so which source is running is always
provable.

Queue identity is frozen (R-6): stream `KANBANOS_BRIDGE`, durable
consumer `bridge-link-events`, database `kanbanos_bridge`, subjects
`kb.>`, event seq allocated as `max(seq)+1` under the store lock.
The extraction does not fix — and does not touch — the known
unclaimed-dispatch seam; that is the session-provider lane's own
remainder.

## Secrets

The repo carries code + contracts only. Token files, password files,
`run/bridge.env`, seat files and logs are runtime artefacts of the
deployment and are never committed; `deploy/bridge.env.example`
carries key names with empty values only.
