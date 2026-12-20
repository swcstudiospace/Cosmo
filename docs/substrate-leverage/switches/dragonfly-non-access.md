# Decision record — deliberate non-access to DragonflyDB raw surfaces

Kind: decision record, not a build switch. Instance:
`substrate-dragonflydb` (Substrate / VPS). Confirming this record
approves no build; it records a deliberate non-access boundary.

## 1. The decision

The decision recorded here is: Omega Prime deliberately does not
access DragonflyDB's raw surfaces — no key-level, queue-level, or
raw cache access — and its leverage of `substrate-dragonflydb` is
the `fabric_status` health bit only.

## 2. What exists today

Census evidence (Wave 1 census, section 5; evidence files
`11-fabric_status.json`, `09-vps-inventory.txt`,
`10-warehouse_status.json`):

- Verdict at census time: `reachable-and-answering`, at health level.
  `fabric_status` reports `dragonfly` `state: ok` (source
  `health().dragonflyReadiness`, loopback).
- The container `substrate-prod-dragonfly` was Up 19 hours (healthy)
  at census time, loopback 127.0.0.1:26379→6379 as recorded in the
  VPS inventory. That mapping is census evidence about the
  container; it is not an access path this programme uses or
  proposes.
- No dedicated tool exists: the 97-tool substrate-mcp roster
  (evidence `01-substrate-list-tools.json`) has no cache read/write
  tool and no tool named for dragonfly. The census's failure-shape
  note applies: no failure was observed, and equally no functional
  read exists that could fail — the surface is a readiness probe.
- The warehouse mirror `wh_cache_snapshot` held 995 rows at census
  time (newest ingested 2026-12-19T23:01Z), so the cache plane is
  actively used. Reading that mirror through the warehouse tool is
  reading warehouse data about the cache plane; it is not Dragonfly
  access, and this record does not change that.
- Host side: no code references a Dragonfly client.
- Wave 2 wired exactly the health level: the
  `substrate_leverage_fabric_status` tool reports the dragonfly
  envelope from `fabric_status`, and the Wave 2 module documents
  Dragonfly as health-bit only, with no key/queue/raw cache access.

## 3. Exactly what the owner approves

Confirming this record approves, and only approves:

1. Non-access as the standing posture: health-bit visibility via
   `fabric_status`, already wired in Wave 2, and warehouse-mirror
   reads of `wh_cache_snapshot` as warehouse data.
2. The deliberate non-builds in section 4 remaining unbuilt.
3. Nothing else. Confirming this record does not approve any direct
   connection to DragonflyDB, any key or queue inspection, or any
   cache read or write, at any depth.

## 4. The concrete change

None — that is the point of a decision record. Concretely:

- **What non-access means:** no client, tool, or connector path from
  Omega Prime (or from this programme's Muse-side work) opens
  DragonflyDB itself. The loopback mapping recorded in the census is
  never used as a route.
- **What stays permitted, because it is not Dragonfly access:**
  the fabric health envelope, and `wh_cache_snapshot` read through
  the warehouse tool, labelled as warehouse data with mirror
  freshness — never presented as a live cache read.
- No VPS-side change, no Muse-side code change, and no connector
  change follows from confirming this record.

## 5. Risk

- The risk this record accepts: total blindness beyond health (the
  census's stated gap). If the cache plane misbehaves in a way the
  readiness probe does not express, Omega Prime sees a green or red
  bit and a warehouse mirror, nothing more.
- The risk this record avoids: a raw cache surface is a write-capable
  class of access in practice (key inspection slides into key
  mutation), against a live production cache plane that other
  Substrate services depend on. Keeping the boundary at "no surface
  exists" is stronger than a surface with a read-only promise.

## 6. Rollback

There is nothing to roll back: no build follows from this record.
Revisiting the posture is a new owner ruling with its own switch
document, not a rollback.

## 7. The capability it unlocks

None directly — it unlocks a citable boundary. Any future proposal
for key, queue, or raw cache access must arrive as a new switch that
names the concrete need the health bit plus the warehouse mirror
demonstrably cannot meet, with the failed attempt recorded; this
record is what that proposal has to argue against.

## 8. What stays unchanged if declined

Declining to confirm this record changes nothing mechanically: no
Dragonfly surface exists, Wave 2's health-bit wiring stays as built,
and `wh_cache_snapshot` remains readable as warehouse data. What is
lost is only the recorded ruling — non-access would rest on the
architecture contract's DECISION row alone rather than an
owner-confirmed record.
