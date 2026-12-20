# Owner switch — direct query surface for Substrate's GreptimeDB

Kind: build switch. Instance: `substrate-greptimedb` (Substrate /
VPS; fabric probe name `greptime`).

## 1. The decision

Approve building a direct, read-only query surface for Substrate's
GreptimeDB, which Omega Prime can today reach only at
`fabric_status` health level and through the fixed shapes of the
event tools.

## 2. What exists today

Census evidence (Wave 1 census, section 4; evidence files
`11-fabric_status.json`, `09-vps-inventory.txt`,
`16-events_query.json`, `08b-repo-baseline-origin-main.txt`):

- Verdict at census time: `reachable-and-answering`, at health-level
  depth. `fabric_status` reports `greptime` `state: ok` (source
  `health().greptime`, loopback). No failure was observed on either
  census read.
- The container `substrate-prod-greptime`
  (`greptime/greptimedb:v1.1.4`) was Up 19 hours at census time, with
  loopback ports 24000/24001 recorded in the VPS inventory. Those
  ports are census evidence about the container; this spec does not
  treat them as an approved access path.
- No dedicated tool exists: the 97-tool substrate-mcp roster
  (evidence `01-substrate-list-tools.json`) has no tool named for
  greptime. Indirect reach is the health bit, plus `events_query` —
  the substrate event ledger Greptime backs, which returned current
  events with hash/prev chains at census time, in the event tools'
  fixed shapes only.
- Wave 2 wired the health level: the
  `substrate_leverage_fabric_status` tool reports GreptimeDB with
  provenance surface `fabric_status`, per the architecture contract.
  Event-shaped reads stayed with the existing event surfaces.
- Host side: no Greptime client exists. The census found the name in
  skills/runner documentation and a probe key list, not in a query
  path.

Not evidenced: any existing direct metrics or event query surface
for GreptimeDB beyond the event tools' fixed shapes.

## 3. Exactly what the owner approves

Approval of this switch approves, and only approves:

1. Specifying and building one direct, read-only query surface for
   `substrate-greptimedb`, able to ask metrics/event questions
   outside the event tools' fixed shapes.
2. The Substrate-side and Muse-side work in section 4.
3. Nothing else: no writes to GreptimeDB, no change to the event
   ledger or the existing event tools, and no change to how the
   fabric probe works.

## 4. The concrete change

- **Substrate side (VPS):** add one read-only query surface for
  GreptimeDB, exposed through substrate-mcp (the service whose
  roster the census read), or evidence and adopt an existing surface
  if the implementing work finds one. Whether the container's
  recorded loopback ports (24000/24001) are the right path, and the
  exact endpoint shape and configuration keys, are **not evidenced**
  as an approved design by the census and must be established and
  recorded by the implementing work. Read-only must hold at the
  surface level, not merely by caller convention.
- **Muse side (this repo):** a new method on the existing substrate
  client (`omega_prime/substrate/client.py`, reusing its
  `_call_tool` round trip and error taxonomy) and a tool in
  `omega_prime/tools/substrate_leverage.py` returning the
  architecture contract envelope with provenance instance
  `substrate-greptimedb` and the real surface named in
  `provenance.surface` — never `fabric_status` for a direct read.
- **Connector side:** reaching the new host tool through the
  `custom.omega-prime` connector is a separate switch
  (`allowlist-admission.md`).

## 5. Risk

- GreptimeDB backs the substrate event ledger; a direct surface must
  not contend with event writes or reads in production. Bounded,
  read-only queries are part of the approved design.
- A direct metrics/event surface exposes operational detail the
  health bit does not; that exposure is the point of the switch, and
  it stays inside the existing connector/client trust path — any
  design that widens network exposure beyond that path exceeds this
  switch and needs its own ruling.

## 6. Rollback

- Muse side: remove the new client method and tool; the Wave 2
  fabric status tool keeps reporting the health bit exactly as
  before, and the event tools are untouched.
- Substrate side: remove or disable the added surface; GreptimeDB
  and the event ledger are untouched by the surface's removal.
- No data migration is involved.

## 7. The capability it unlocks

Omega Prime can ask GreptimeDB its own metrics and event questions —
volumes, rates, and shapes the fixed event tools do not offer —
instead of inferring the store's state from one health bit and the
event ledger's fixed views.

## 8. What stays unchanged if declined

Everything. GreptimeDB leverage stays at the Wave 2 level: a
`fabric_status` health envelope, honestly labelled, plus the
existing event tools' fixed shapes. No direct surface is built.
