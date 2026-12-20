# Owner switch — direct query surface for Substrate's Databend

Kind: build switch. Instance: `substrate-databend` (Substrate / VPS).
This document is about Substrate's Databend only. It is never about
Omega Prime's local Databend (`local-databend`), which is a different
instance on a different machine; nothing in this switch touches the
local plane.

## 1. The decision

Approve building a direct, deeper query surface for Substrate's
Databend — the VPS production warehouse, database
`substrate_warehouse` — beyond the fixed-shape `warehouse_*` read
tools that Wave 2 already wired.

## 2. What exists today

Census evidence (Wave 1 census, section 2; evidence files
`10-warehouse_status.json`, `17-warehouse_coverage.json`,
`11-fabric_status.json`, `09-vps-inventory.txt`):

- Substrate Databend is `reachable-and-answering`: `warehouse_status`
  returned `state: ok`, `configured: true`, database
  `substrate_warehouse`, Databend Query v1.2.881, 23 tables, 20,691
  total rows, sync current at census time. A second independent read
  (`warehouse_coverage`) confirmed the same state.
- The container `substrate-prod-databend` was Up 19 hours, healthy,
  in the VPS inventory at census time.
- The existing surface is exactly three connector tools:
  `warehouse_status`, `warehouse_search`, `warehouse_coverage`.
  `fabric_status` additionally probes `databend` at health level.
- Wave 2 wired those three tools into Omega Prime as the
  `substrate_leverage_warehouse` tool, returning the architecture
  contract's envelope. That wiring is landed work, not part of this
  switch.
- The host has no Databend client of its own: the census found zero
  `databend` occurrences in `omega_prime/**/*.py` on `origin/main`,
  and no BendSQL path to the VPS warehouse.
- The same warehouse payload carries known quality caveats:
  `docsStale: 141`, `docsProvenanceMissing: 224`, and a `wh_sync_dlq`
  table holding 673 rows. These are visible today only in the fixed
  shapes the three tools return.

Not evidenced: any existing arbitrary-query, SQL, or BendSQL endpoint
for this warehouse on any surface the census read. The census roster
(97 substrate-mcp tools, evidence `01-substrate-list-tools.json`)
contains no tool named for databend or bendsql.

## 3. Exactly what the owner approves

Approval of this switch approves, and only approves:

1. Specifying and building one direct query surface for
   `substrate-databend`, read-only, that can ask questions the three
   fixed-shape `warehouse_*` tools cannot express (for example
   per-table freshness, row counts over time, and inspection of the
   sync dead-letter rows behind `wh_sync_dlq`).
2. The Substrate-side work in section 4, if the chosen design needs a
   new substrate-mcp surface, and the Muse-side host work in
   section 4.
3. Nothing else: no write access to the warehouse, no change to the
   warehouse's sync pipeline, and no contact with Omega Prime's local
   Databend.

## 4. The concrete change

The census does not evidence an existing direct-query endpoint, so
the first step of the approved work is a design step, not a guess:

- **Substrate side (VPS):** add one read-only query surface for
  database `substrate_warehouse` to substrate-mcp (the service whose
  97-tool roster the census read), or evidence and adopt an existing
  Databend query endpoint reachable the same way the connector
  reaches substrate-mcp today. The exact endpoint shape, port, and
  configuration keys are **not evidenced** by the census and must be
  established by the implementing work, then recorded. Any surface
  built must be read-only at the Databend level, not merely by
  caller convention.
- **Muse side (this repo):** extend the leverage path built in
  Wave 2 — a new method on the existing substrate client
  (`omega_prime/substrate/client.py`, reusing its `_call_tool` round
  trip and error taxonomy) and a tool in
  `omega_prime/tools/substrate_leverage.py` returning the
  architecture contract envelope with provenance instance
  `substrate-databend`. Query results stay bounded by the contract's
  result and error caps; arbitrary result sets are not forwarded
  unbounded.
- **Connector side:** reaching the new host tool through the
  `custom.omega-prime` connector is a separate switch
  (`allowlist-admission.md`); this switch does not admit anything.

## 5. Risk

- A direct query surface is a wider read than three fixed shapes: a
  badly bounded query can cost warehouse compute or return far more
  data than a caller needs. The contract caps and a read-only surface
  are the mitigations; both are part of the approved design, not
  optional extras.
- The warehouse holds estate-wide mirrored state (including the
  `wh_anda_*`, `wh_hindsight_*`, and `wh_cache_snapshot` mirrors);
  a direct surface reads all of it, not only the tables the fixed
  tools chose to expose.
- Substrate's services are loopback-only on the VPS (census, section
  on the existing surfaces); any design that widens network exposure
  of the warehouse to reach it directly would exceed this switch and
  needs its own ruling.

## 6. Rollback

- Muse side: remove the new client method and tool (additive code in
  the two files named in section 4); the Wave 2 warehouse tool is
  untouched and keeps working.
- Substrate side: remove or disable the added substrate-mcp surface;
  the three pre-existing `warehouse_*` tools are unchanged by this
  switch and remain the fallback.
- No data migration is involved on either side, so rollback loses no
  data.

## 7. The capability it unlocks

Omega Prime can ask the VPS warehouse its own questions — freshness,
coverage, dead-letter and provenance inspection — instead of only
reading the three fixed shapes. The census caveats (`docsStale: 141`,
`docsProvenanceMissing: 224`, 673 dead-letter rows) become directly
investigable rather than merely visible.

## 8. What stays unchanged if declined

Everything. The Wave 2 `substrate_leverage_warehouse` tool keeps
reading `warehouse_status`, `warehouse_search`, and
`warehouse_coverage`; `fabric_status` keeps probing `databend`; no
Substrate-side surface is added; Omega Prime's local Databend is
untouched either way.
