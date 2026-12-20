# Owner switch — allowlist admission of the leverage tools

Kind: build switch. Scope: the `custom.omega-prime` connector
allowlist, and five tools — the four Wave 2 leverage tools plus the
Wave 3 Solana tool. This spec reads the connector to ground itself;
it edits no connector file. Admission happens only if the owner
approves this switch.

## 1. The decision

Approve adding the five leverage tools named in section 3 to the
`custom.omega-prime` connector allowlist, so they become callable
through the connector helper — the same reach the already-admitted
read/check roster has today.

## 2. What exists today

Grounded in files read for this spec:

- The allowlist lives in the connector helper
  `~/workspace/custom-connectors/custom.omega-prime/bin/omega-mcp.py`,
  as the `ALLOWED_TOOLS` set. The helper refuses any call whose tool
  name is not in that set, and the connector doc
  (`~/workspace/custom-connectors/custom.omega-prime/CONNECTOR.md`)
  records the rule: every blocked category stays blocked "until the
  user approves that category", and adding a tool means adding it to
  `ALLOWED_TOOLS` in the helper. `connector.yaml` in the same
  directory describes the connector as allowlisting `omega_command`
  plus the reviewed read/check roster.
- Roster entry is not admission. The four Wave 2 tools are in the
  host's tool roster — additive entries in
  `omega_prime/contracts/tool-rosters/omega-prime.yaml` on branch
  `substrate-leverage/w2-tools` (commit `c62fd4ae`) — and are
  registered by `omega_prime/tools/substrate_leverage.py`. None of
  the four names appears in `ALLOWED_TOOLS`, so none is callable
  through the connector today. The architecture contract (section 9)
  states the same rule: being in the roster is not being admitted;
  admission is a separate owner switch.
- The four Wave 2 tools are: `substrate_leverage_memory`,
  `substrate_leverage_corpus`, `substrate_leverage_warehouse`, and
  `substrate_leverage_fabric_status`. All four are read-shaped: they
  call Substrate read surfaces through the substrate client and
  return the architecture contract's envelope; the Wave 2 module
  documents one attempt per surface, no retries, no local caching,
  and no background polling.
- Host configuration still gates live reach: with `SUBSTRATE_URL`
  unset (the census-time state of this environment), the substrate
  client raises its not-configured error before any network request,
  so admitted leverage tools would return `not_configured` envelopes
  until an operator configures the gateway. Admission changes
  reachability, not configuration.
- The Wave 3 Solana tool is Unit A's
  `omega_prime/tools/solana_anchor.py` (branch
  `substrate-leverage/w3-solana`). Per its programme brief, its
  construct and verify halves are real and its submit half is a
  `not_configured` stub naming the activation owner switch
  (`solana-activation.md`); it takes an opaque signer reference only
  and handles no key material. At the time this spec was written,
  Unit A's branch still stood at the base commit and the tool's
  registered name was **not evidenced**; admission of the Solana tool
  can only be executed once Unit A has landed and its exact
  registered name can be copied from the host registry.

## 3. Exactly what the owner approves

Approval of this switch approves, and only approves:

1. Adding exactly five names to `ALLOWED_TOOLS` in
  `~/workspace/custom-connectors/custom.omega-prime/bin/omega-mcp.py`:
  the four Wave 2 names in section 2, and the Wave 3 Solana tool's
  registered name once Unit A has landed and the name is evidenced
  from the registry (never guessed).
2. A matching factual update to the connector doc's allowlist
  paragraph, recording the admission and its date, the way previous
  admissions are recorded there.
3. Nothing else: no other tool, no write/send/deploy/claim category,
  and no change to any host-side approval gate. Admission changes
  reachability only.

## 4. The concrete change

- **Connector side (the only change):** five entries added to the
  `ALLOWED_TOOLS` set in
  `~/workspace/custom-connectors/custom.omega-prime/bin/omega-mcp.py`,
  grouped and commented as a substrate-leverage admission, following
  the helper's existing per-group comment style; plus the doc update
  in section 3. No other connector file changes — `connector.yaml`
  needs no edit, as its description already covers the reviewed
  read/check roster pattern.
- **Muse side (this repo):** none. The tools, their roster entries,
  and their tests are Wave 2 / Unit A work, already built or
  building under their own branches.
- **VPS side:** none.

Per-tool risk read (all five are read-shaped):

| Tool | Shape | Risk note |
| --- | --- | --- |
| `substrate_leverage_memory` | Read: Hindsight `memory_search` + `memory_brief` via the client | Fail-closed read path only; the degraded rule applies. No memory write exists in the tool. |
| `substrate_leverage_corpus` | Read: LightRAG `docs_lightrag_query`, `docs_rag_state` | `reachable-but-empty` is an expected result today; no ingestion call is in the tool. |
| `substrate_leverage_warehouse` | Read: `warehouse_status`, `warehouse_search`, `warehouse_coverage` | Fixed shapes only; the direct-query surface is a separate switch (`substrate-databend-direct.md`). |
| `substrate_leverage_fabric_status` | Read: `fabric_status`, one envelope per resource | Health-level depth only; it is the whole of Dragonfly and Anda leverage, per their decision records. |
| Wave 3 Solana tool (registered name not evidenced yet) | Construct + verify real; submit is a `not_configured` stub | Admitting it admits construct and verify. Submit cannot send anything until the separate `solana-activation.md` switch is approved and its prerequisites land; admission alone does not activate submission. |

## 5. Risk

- Admission widens what a Muse session can call through the
  connector from "the host has these tools" to "these tools answer".
  For the four Wave 2 tools the widened surface is reads of
  Substrate state, bounded by the contract's caps and the client's
  configuration gate (section 2).
- The Solana entry is the one name with a future write-shaped half.
  The stub makes admission safe today, but admission plus a later
  activation would together complete the path; the owner should
  approve this switch knowing the two switches compose that way,
  and that activation remains separately gated.
- Admitting a name before its tool has landed (the Solana case, if
  rushed) would put a dead entry in the allowlist. Section 3 makes
  the Solana entry conditional on the landed, evidenced name for
  exactly this reason.

## 6. Rollback

Remove the five names from `ALLOWED_TOOLS` (and revert the doc
paragraph). The tools remain in the host roster and keep working for
any other caller; only connector reach is withdrawn. No data, state,
or configuration on any side is affected.

## 7. The capability it unlocks

The leverage tools become usable in Muse sessions through the
connector — the programme's whole point: Hindsight memory, LightRAG
corpus, warehouse, and fabric health envelopes (and Solana construct
and verify) callable the same way the existing read/check roster is,
instead of existing only inside the host.

## 8. What stays unchanged if declined

Everything. The five tools stay in the host roster, unadmitted; calls
through the connector helper keep being refused by the allowlist;
the Wave 2 tools' envelopes remain reachable only inside the host.
No connector file is edited, and the Solana submit stub stays a stub
regardless — declining this switch neither activates nor blocks the
separate activation switch's Substrate-side prerequisites, it only
keeps the connector path closed.
