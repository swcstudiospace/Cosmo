# Decision record — Anda Brain awareness-only

Kind: decision record, not a build switch. Instance: `substrate-anda`
(Substrate / VPS). Confirming this record approves no build; it
records a deliberate boundary and what would justify revisiting it.

## 1. The decision

The decision recorded here is: Omega Prime's leverage of Anda Brain
is awareness-only — Omega Prime observes Anda's health and lifecycle
state, and deliberately does not call Anda for inference, decisions,
or recall. Muse remains Omega Prime's provider.

## 2. What exists today

Census evidence (Wave 1 census, section 6; evidence files
`11-fabric_status.json`, `09-vps-inventory.txt`,
`10-warehouse_status.json`):

- Verdict at census time: `reachable-and-answering`, indirectly.
  `fabric_status` probes `anda` `state: ok`: version 0.14.2,
  lifecycle `ready`, latency 300 ms, operations success 131 / empty
  1646 / error 0. No failure was observed; the probe reported zero
  errors across its operation counters.
- `anda-llm-bridge.service` on the VPS was `active` (running 19
  hours) at census time.
- The warehouse carries live Anda state as warehouse data:
  `wh_anda_recall_runs` 3,103 rows (newest 2026-12-19T23:01Z),
  `wh_anda_fsm_transitions` 2,260, `wh_anda_formation_queue` 140,
  `wh_anda_decisions` 6; `wh_anda_relations` and
  `wh_anda_settlements` were empty (0 rows).
- No anda-named tool exists in the 97-tool substrate-mcp roster
  (evidence `01-substrate-list-tools.json`). Reach is the fabric
  probe plus the warehouse `wh_anda_*` tables; Anda's effects also
  surface inside `memory_search` / `memory_brief` behaviour.
- Host side: extensive Anda material exists in prompts and skills
  (1,131 repo-wide hits at census baseline), but there is no Anda
  client method on the substrate client and no anda-named host tool.
- Wave 2 wired exactly the awareness level this record describes: the
  `substrate_leverage_fabric_status` tool reports Anda's health and
  lifecycle state, and Anda rows may appear through the
  `substrate_leverage_warehouse` tool as warehouse data.

## 3. Exactly what the owner approves

Confirming this record approves, and only approves:

1. Awareness as the standing posture: fabric health and lifecycle
   visibility for `substrate-anda`, already wired in Wave 2, plus
   reading the `wh_anda_*` warehouse mirrors as warehouse data
   through the warehouse tool.
2. The deliberate non-builds in section 4 remaining unbuilt.
3. Nothing else. In particular, confirming this record does not
   approve any Anda inference, decision, or recall call from Omega
   Prime, at any depth.

## 4. The concrete change

None — that is the point of a decision record. Concretely, what
awareness means and what is deliberately not built:

- **Awareness means:** the fabric envelope for `substrate-anda`
  (health, version, lifecycle, operation counters as the probe
  reports them), and warehouse-mirror reads of Anda's recorded state
  after the fact. Omega Prime can see that Anda is up, what state it
  reports, and what its mirrors recorded.
- **Deliberately not built:** no tool that asks Anda to infer,
  decide, or recall; no Anda-driven reasoning inside Omega Prime; no
  routing of Omega Prime work through Anda as a provider or advisor.
  Muse remains Omega Prime's provider — the session engine and
  token pool it runs on — and Anda state is observed, never consulted
  as a provider.
- No VPS-side change, no Muse-side code change, and no connector
  change follows from confirming this record.

## 5. Risk

- The risk this record accepts: Omega Prime cannot ask Anda what it
  decided or recalled except by reading warehouse mirrors after the
  fact (the census's stated gap). Decisions recorded only in the
  6-row `wh_anda_decisions` mirror, or not mirrored at all, stay
  outside Omega Prime's direct reach.
- The risk this record avoids: a second reasoning provider inside
  the harness, whose calls would be unaudited by the leverage
  envelope contract and would blur which system is responsible for a
  decision.

## 6. Rollback

There is nothing to roll back: no build follows from this record.
Revisiting the posture is a new owner ruling, not a rollback, and
would need its own switch document stating the new evidence (see
section 7).

## 7. The capability it unlocks

None directly — it unlocks clarity. The boundary is citable: future
work can point at this record instead of re-litigating whether an
Anda call is in scope. Future evidence that would justify revisiting
it, in a new switch, would be:

- a concrete Omega Prime task that fabric awareness plus warehouse
  mirrors demonstrably cannot answer, with the failed attempt
  recorded;
- a Substrate-side Anda read surface existing and evidenced (a named
  tool in the substrate-mcp roster, where today there is none); and
- an audit design showing how an Anda response would be carried in
  the leverage envelope with provenance, so a consulted answer is
  never indistinguishable from an observed state.

## 8. What stays unchanged if declined

Declining to confirm this record changes nothing mechanically: the
Wave 2 awareness wiring stays as built, and no Anda call exists.
What is lost is only the recorded ruling — the posture would rest on
the architecture contract's DECISION row alone, and a future
proposal to build an Anda path could not be answered by pointing at
an owner-confirmed record.
