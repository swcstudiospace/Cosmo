# Omega Prime Interface Service v1

Wave 3 implementation of [Interface contract v1](interface-contract-v1.md):
the `omega_prime/interface/` package in this repo.

- `service.py` — dispatch lifecycle (§3), HITL relay (§5), steering
  (§6), tool/skill invocation with mandatory receipts and the §7.4
  category gate (§7), deterministic seat generation (§8.2),
  capability discovery (§9), bounds + `INTERFACE.PAUSED` kill switch
  + refusal vocabulary (§10), health/degraded modes (§11).
- `store.py` — the durable ledger (single writer, §1.2). Plane
  reachability is enforced by the service's fail-closed gate (§11).
- `events.py` / `nats_client.py` — JetStream pub/sub (§4): stream
  `OMEGA_PRIME_INTERFACE` on `op.>`, pub-ack publish, durable pull
  consumer with ack-after-send, bounded redelivery, dead-lettering
  to `op.dead.<dispatch_id>`. The raw-protocol client exists because
  the repo carries no NATS library.
- `discovery.py` — capability discovery. **O-1 resolution:** the
  connector helper's `list-tools` drops `inputSchema`; the service
  therefore discovers by speaking MCP `tools/list` to the MCP server
  directly over stdio. Measured against the real server: 141 served
  tools, 141 schema hashes, `schemas_complete: true`.
- `categories.py` — the fail-closed category manifest (§7.4):
  read/check allowed; write/send/deploy/claim/approval/process-control
  blocked pending the owner's per-category approval;
  `qua_greptile_review` refused by standing policy.

Run it: `python -m omega_prime.interface health|capability`.
Tests: `omega_prime/tests/test_interface_service.py`,
`test_interface_discovery.py`, and the real-plane
`test_interface_jetstream.py` (opt-in via `OMEGA_INTERFACE_JS_TEST=1`).

**O-2 decision (recorded):** interface events do not project SDLC
catalog events by default in v1 (§4.3 permits, does not require);
the interface event remains the record of the dispatch.
