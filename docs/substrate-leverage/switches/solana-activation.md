# Owner switch — activation of Solana devnet ledgering submission

Kind: build switch. Instance: `substrate-solana-devnet` (Substrate /
VPS; Solana devnet). The switch in this document is the owner-held
devnet keypair (programme item W64). Nothing in this spec asks for,
describes the handling of, or designs a flow in which Muse holds
key material: Muse never receives, transmits, stores, generates, or
handles the keypair, in any form, at any step.

## 1. The decision

Approve activation of Solana devnet ledgering submission, in the
order this spec fixes: first a Substrate-side read/submit surface
must exist, then the owner provides an opaque signer reference to
his own held keypair (item W64) through his own custody, and only
then does the Wave 3 Unit A client's submit path stop returning
`not_configured`.

## 2. What exists today

Census evidence (Wave 1 census, section 1; evidence files
`01-substrate-list-tools.json`, `10-warehouse_status.json`,
`11-fabric_status.json`, `15-warehouse_search.json`,
`08b-repo-baseline-origin-main.txt`):

- Verdict: `not_configured (no existing surface)`. No live read was
  possible and no submission surface exists.
- No roster tool names solana, ledger, or anchor among the 97
  substrate-mcp tools. `warehouse_search` for "solana anchor"
  returned `state: ok` with zero hits. (Re-verified in Wave 4: the
  roster still holds 97 tools with no solana/ledger/anchor surface —
  programme evidence file 34.)
- The only anchor evidence is a warehouse mirror: table
  `wh_anchors` holds 83 rows, newest ingested 2026-12-11 — a stale
  mirror, not a live chain read. Under the architecture contract it
  can only ever be labelled freshness `mirror` / `stale`.
  (Re-verified in Wave 4: still 83 rows, newest still 2026-12-11 —
  programme evidence file 21.)
- `fabric_status` reports the ledger archive plane as
  `state: unknown`, `lastVerifiedPeriod: null`.
- The substrate event ledger (`events_query`, `events_verify`,
  hash/prev chains) is a different ledger and is not a Solana
  surface.
- Host side at census time: no such client method, and zero `solana`
  occurrences in host code (`omega_prime/**/*.py`).
- Wave 3 Unit A is the client half of this programme, and it has
  landed: commit `474a91ce` on branch
  `substrate-leverage/w3-solana`. It built
  `omega_prime/agent/anchor_payload.py` (canonical versioned hash
  serialisation) and `omega_prime/tools/solana_anchor.py`, whose
  construct and verify halves are real local tools and whose submit
  half is a `not_configured` stub naming this owner switch; it takes
  an opaque signer reference only. Its three registered tool names
  are evidenced in the landed code (`SOLANA_ANCHOR_TOOL_NAMES`),
  in the roster, and in the `mcp_server` registration:
  `substrate_solana_anchor_construct`,
  `substrate_solana_anchor_verify`, and
  `substrate_solana_anchor_submit`. Its 16 tests pass, including
  the cannot-send contract for the submit stub. The landed state
  was re-verified in Wave 4. What has **not** changed: no
  Substrate-side anchor surface exists, so activation still waits
  on section 4 and on the owner's W64 signer reference.

## 3. Exactly what the owner approves

Approval of this switch approves, and only approves, all three of:

1. Building (or evidencing, if one is found) the Substrate-side
   surface in section 4 — a prerequisite, not an optional extra.
   Without it there is nothing to activate, whatever else is
   approved.
2. The owner himself, outside Muse, making his held devnet keypair
   (item W64) available to that Substrate-side surface under his own
   custody, and providing Muse with an opaque signer reference —
   an identifier that names the signer, carrying no key material —
   so Omega Prime's client can name which signer a submission is
   for. The keypair itself is never transmitted to Muse, never
   stored by Muse, and never passes through any Muse-side file,
   tool argument, or message.
3. Flipping the Unit A client's submit path from its
   `not_configured` stub to calling the Substrate-side surface, once
   steps 1 and 2 are both evidenced.

Approval does not extend to: mainnet (this switch is devnet only),
any keypair generation by Muse or by Omega Prime, or any submission
before all three steps land in order.

## 4. The concrete change

- **Substrate side (VPS) — must exist first:** a read/submit surface
  for Solana devnet ledgering in substrate-mcp (the service whose
  roster the census read): at minimum a read that can verify anchor
  state against the chain rather than the stale `wh_anchors` mirror,
  and a submit that accepts an anchor payload plus an opaque signer
  reference and performs signing inside the owner's own custody
  arrangement on that side. The exact tool names, endpoint shape,
  and configuration keys are **not evidenced** by the census — no
  such surface exists today — and must be established and recorded
  by the implementing work. Until this surface exists, activation is
  blocked regardless of any other step.
- **Owner side:** the owner provides the opaque signer reference for
  the W64 keypair he holds. That reference is the only
  signer-related value Muse ever sees. How the owner holds and
  presents his keypair to the Substrate-side surface is his own
  arrangement, outside Muse's design and outside this spec.
- **Muse side (this repo):** the Unit A client
  (`omega_prime/tools/solana_anchor.py` with
  `omega_prime/agent/anchor_payload.py`) has landed at `474a91ce`:
  construct and verify are real, submit is the
  `not_configured` stub. Activation changes the submit half to call
  the Substrate-side surface with the payload and the opaque signer
  reference — nothing else about the client changes, and no
  signer-handling code is added on this side, ever.
- **Connector side:** reaching the Solana tool through the
  `custom.omega-prime` connector additionally requires the
  allowlist-admission switch (`allowlist-admission.md`). This switch
  does not admit anything.

## 5. Risk

- Devnet impermanence: Solana devnet state is not permanent — the
  chain can be reset and devnet assets carry no value. Anchors
  submitted under this switch are proofs of a development-ledger
  workflow, not durable records; anything that needs permanence
  needs a different, separately approved arrangement.
- Stale-mirror confusion: until the Substrate-side read surface
  exists, the only visible anchor state is the `wh_anchors` mirror
  (newest 2026-12-11). Any activation report that presented the
  mirror as live chain state would be false; the contract's
  `mirror` / `stale` labelling is mandatory.
- Custody risk sits entirely with the owner's own arrangement, by
  design: because Muse never holds key material, Muse also cannot
  recover, rotate, or audit the keypair. Loss of the W64 keypair by
  the owner means activation lapses back to `not_configured` in
  practice.
- A submit surface is the first write-shaped surface in this
  programme. Its blast radius is bounded by devnet only and by the
  Substrate-side surface's own design, which this switch requires to
  be evidenced before activation.

## 6. Rollback

- Muse side: return the Unit A submit half to its `not_configured`
  stub. Construct and verify keep working; nothing already
  constructed is affected.
- Substrate side: remove or disable the added surface. Submissions
  already made to devnet remain on devnet (subject to devnet
  impermanence, section 5) — rollback stops new submissions; it does
  not rewrite the ledger.
- Owner side: the owner withdrawing his signer reference, or ceasing
  to make the W64 keypair available to the Substrate-side surface,
  deactivates submission on its own. No Muse-side cleanup of key
  material is needed, because none exists.

## 7. The capability it unlocks

End-to-end devnet ledgering from Omega Prime: construct an anchor
payload, verify it, and — for the first time — submit it and read
back live anchor state, replacing a warehouse mirror that has been
stale since 2026-12-11 as the freshest available evidence.

## 8. What stays unchanged if declined

Everything on the activation path. No Substrate-side surface is
built, the Unit A submit half keeps returning the structural
`not_configured` envelope, the owner's W64 keypair stays entirely
in his hands unused by this programme, and the stale `wh_anchors`
mirror remains the only anchor evidence, labelled `mirror` /
`stale`. What has already landed stays landed either way:
construct and verify are live local tools today, and declining
this switch changes nothing about them — only submission stays
closed.
