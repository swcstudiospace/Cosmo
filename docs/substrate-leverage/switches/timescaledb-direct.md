# Owner switch — direct query surface for Substrate's TimescaleDB

Kind: build switch. Instance: `substrate-timescaledb` (Substrate /
VPS; fabric probe name `timescaledb-index`).

## 1. The decision

Approve building a direct, read-only query surface for Substrate's
TimescaleDB, which Omega Prime can today see only as a single
`fabric_status` health bit.

## 2. What exists today

Census evidence (Wave 1 census, section 3; evidence files
`11-fabric_status.json`, `09-vps-inventory.txt`,
`13-migration_health.json`, `08b-repo-baseline-origin-main.txt`):

- Verdict at census time: `reachable-and-answering`, at health-level
  depth only. `fabric_status` reports `timescaledb-index`
  `state: ok` (source `health().index`, loopback).
- The container is `substrate-prod-pg` (image
  `timescale/timescaledb:latest-pg16`). At census time it was Up 11
  hours — notably younger than the 19 hours of every other
  substrate-prod container. The census recorded, as context only,
  that the container restarted or was recreated more recently than
  its peers, during the estate pause, and that `migration_health`
  returned `healthy: true` with zero drift while listing
  `unavailable: ["index: schema_migrations could not be read"]` — the
  index store's migration table could not be read at census time.
  This spec cites that observation as context; it does not diagnose
  a cause, and this switch is not a repair for it.
- No dedicated tool exists: the 97-tool substrate-mcp roster
  (evidence `01-substrate-list-tools.json`) has no tool named for
  timescale. Reach is indirect — the health bit, plus the
  index-backed memory/docs reads (`memory_search`, `docs_search`)
  that ride on the store.
- Wave 2 wired the health level: the
  `substrate_leverage_fabric_status` tool reports TimescaleDB with
  provenance surface `fabric_status`, per the architecture contract.
- Host side: no client exists. The host mentions a timescale index
  store only as a readiness placeholder (`SystemsContext.timescale`
  is `None`, per the census).

Not evidenced: any existing direct query endpoint, table inventory,
or per-table freshness surface for this store.

## 3. Exactly what the owner approves

Approval of this switch approves, and only approves:

1. Specifying and building one direct, read-only query surface for
   `substrate-timescaledb`, sufficient to answer per-table and
   freshness questions the health bit cannot.
2. The Substrate-side and Muse-side work in section 4.
3. Nothing else: no writes to the store, no migration work, no
   restart or repair of `substrate-prod-pg`, and no change to the
   memory/docs tools that ride on the index.

## 4. The concrete change

- **Substrate side (VPS):** add one read-only query surface for the
  store in container `substrate-prod-pg`, exposed through
  substrate-mcp (the service whose roster the census read), or
  evidence and adopt an existing surface if the implementing work
  finds one. The exact endpoint shape, credentials model, and
  configuration keys are **not evidenced** by the census and must be
  established and recorded by the implementing work. Read-only must
  hold at the store level, not merely by caller convention.
- **Muse side (this repo):** a new method on the existing substrate
  client (`omega_prime/substrate/client.py`, reusing its
  `_call_tool` round trip and error taxonomy) and a tool in
  `omega_prime/tools/substrate_leverage.py` returning the
  architecture contract envelope with provenance instance
  `substrate-timescaledb` and the real surface named in
  `provenance.surface` — never `fabric_status` for a direct read.
- **Connector side:** reaching the new host tool through the
  `custom.omega-prime` connector is a separate switch
  (`allowlist-admission.md`).

## 5. Risk

- This store backs the memory/docs index path; a direct surface must
  not contend with or destabilise the production reads that ride on
  it. Bounded, read-only queries are part of the approved design.
- The census context in section 2 (a younger container, an unreadable
  migration table at census time) means the implementing work may
  find the store in a state that needs an owner decision before a
  surface can be built safely. That decision is not pre-approved by
  this switch.

## 6. Rollback

- Muse side: remove the new client method and tool; the Wave 2
  fabric status tool keeps reporting the health bit exactly as
  before.
- Substrate side: remove or disable the added surface; the store,
  its data, and the index-backed tools are untouched by the surface's
  removal.
- No data migration is involved.

## 7. The capability it unlocks

Per-table, freshness, and row-level evidence for the index store
instead of one health bit — including being able to check directly
whether a migration table is readable, rather than learning it from
an `unavailable` note inside another tool's payload.

## 8. What stays unchanged if declined

Everything. TimescaleDB leverage stays at the Wave 2 level: a
`fabric_status` health envelope, honestly labelled with
`fabric_status` as its surface, plus whatever the memory/docs tools
return. No direct surface is built and no store is touched.
